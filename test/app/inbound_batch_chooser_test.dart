import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/batch/batch_plan.dart';
import 'package:video_converter/features/batch/batch_review_page.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/media_labels.dart';

import '../support/session_fixture.dart';
import 'inbound_batch_test.dart' show SharedBatch;

const audioFirst = MediaInfo(
  format: 'mp3',
  duration: Duration(seconds: 90),
  streams: [MediaStreamInfo(type: 'audio', codec: 'mp3')],
);
void main() {
  late SessionFixture f;
  late SharedBatch inbound;
  setUp(() async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(binding.lifecycleState, AppLifecycleState.resumed);
    f = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
      availableBytes: () async => 1 << 40,
    );
    inbound = SharedBatch(f);
  });
  tearDown(() async {
    await inbound.events.close();
    await f.dispose();
  });
  Future<void> imported(WidgetTester tester, {bool allAudio = false}) async {
    f.engine.onProbe = (path) async =>
        allAudio || path.contains('shared-copy-0') ? audioFirst : sampleVideo;
    await tester.runAsync(() async {
      await inbound.copies(2);
      await f.session.acquireInboundMany(inbound.items.single, inbound);
    });
    expect(f.session.sources, hasLength(2));
    expect(f.session.jobs.records, isEmpty);
  }

  Widget host(TargetPlatform platform, TextScaler scale) => MaterialApp(
    theme: ThemeData(platform: platform),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: scale),
      child: child!,
    ),
    home: SourcePage(loadSession: () async => f.session),
  );
  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 70; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
    await tester.pumpAndSettle();
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final large in [false, true]) {
      testWidgets(
        'audio-first shared batch enables eligible MP4 and reviews blocked audio on $platform large=$large',
        (tester) async {
          tester.view.physicalSize = large
              ? const Size(320, 640)
              : const Size(430, 932);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final semantics = tester.ensureSemantics();
          try {
            await imported(tester);
            await tester.pumpWidget(
              host(platform, TextScaler.linear(large ? 2 : 1)),
            );
            await drain(tester);
            final target = find.byKey(const ValueKey(ConversionTask.video));
            await tester.scrollUntilVisible(
              target.hitTestable(),
              120,
              scrollable: find
                  .descendant(
                    of: find.byType(SourcePage),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            await tester.pumpAndSettle();
            expect(
              tester
                  .getSemantics(target)
                  .getSemanticsData()
                  .flagsCollection
                  .isEnabled,
              Tristate.isTrue,
            );
            final cap = await f.engine.initialize();
            final video = BatchPlan.resolve(
              source: f.session.sources[1],
              task: ConversionTask.video,
              capabilities: cap,
              encoder: Platform.isAndroid
                  ? VideoEncoder.mediaCodec
                  : VideoEncoder.videoToolbox,
            );
            expect(
              find.descendant(
                of: target,
                matching: find.text(
                  '1 ready · 1 blocked · from ${mediaSize(video.estimatedBytes)} for ready files',
                ),
              ),
              findsOneWidget,
            );
            expect(f.session.jobs.records, isEmpty);
            await tester.tap(target);
            await drain(tester);
            expect(find.byType(BatchReviewPage), findsOneWidget);
            final blocked = find.textContaining('Blocked ·');
            await tester.scrollUntilVisible(
              blocked.hitTestable(),
              120,
              scrollable: find
                  .descendant(
                    of: find.byType(BatchReviewPage),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            await tester.pumpAndSettle();
            expect(blocked, findsOneWidget);
            expect(f.session.sources, hasLength(2));
            expect(f.session.jobs.records, isEmpty);
            expect(f.engine.videoCount, 0);
            expect(f.engine.audioCount, 0);
            await tester.pumpWidget(const SizedBox());
          } finally {
            semantics.dispose();
          }
        },
      );
    }
    testWidgets(
      'none eligible shared sources keep MP4 disabled with truthful counts on $platform',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await imported(tester, allAudio: true);
          await tester.pumpWidget(host(platform, TextScaler.noScaling));
          await drain(tester);
          final target = find.byKey(const ValueKey(ConversionTask.video));
          await tester.scrollUntilVisible(
            target.hitTestable(),
            100,
            scrollable: find
                .descendant(
                  of: find.byType(SourcePage),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.pumpAndSettle();
          expect(
            tester
                .getSemantics(target)
                .getSemanticsData()
                .flagsCollection
                .isEnabled,
            Tristate.isFalse,
          );
          expect(
            find.descendant(
              of: target,
              matching: find.text(
                '0 ready · 2 blocked. No selected files can use this task',
              ),
            ),
            findsOneWidget,
          );
          await tester.tap(target);
          await tester.pumpAndSettle();
          expect(find.byType(BatchReviewPage), findsNothing);
          final cap = await f.engine.initialize();
          final blocked = f.session.sources
              .map(
                (source) => BatchPlan.resolve(
                  source: source,
                  task: ConversionTask.video,
                  capabilities: cap,
                  encoder: Platform.isAndroid
                      ? VideoEncoder.mediaCodec
                      : VideoEncoder.videoToolbox,
                ),
              )
              .toList();
          expect(blocked.every((plan) => !plan.isReady), isTrue);
          await expectLater(f.session.prepareBatch(blocked), throwsStateError);
          expect(f.session.jobs.records, isEmpty);
          expect(f.engine.videoCount, 0);
          expect(f.engine.audioCount, 0);
          await tester.pumpWidget(const SizedBox());
        } finally {
          semantics.dispose();
        }
      },
    );
  }
}
