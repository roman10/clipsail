import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/batch/batch_review_page.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/features/queue/queue_page.dart';
import 'package:video_converter/features/batch/batch_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/queue/queue_record.dart';

import '../support/session_fixture.dart';
import '../support/widget_session_disposal.dart';
import 'batch_session_test.dart' show TestBatchPlatform;

void main() {
  late SessionFixture f;
  late TestBatchPlatform batch;
  setUp(() async {
    batch = TestBatchPlatform();
    f = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
      batchInputs: batch,
      availableBytes: () async => 1 << 40,
    );
    batch.input = f.input;
  });

  Future<void> settleIO(WidgetTester tester) async {
    for (var i = 0; i < 70; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('batch review discloses output changes for the affected member', (
    tester,
  ) async {
    addTearDown(() => disposeWidgetSession(tester, f));
    batch.count = 2;
    f.engine.onProbe = (path) async => path.contains('nativebatch-1-0')
        ? const MediaInfo(
            format: 'mov',
            duration: Duration(seconds: 10),
            streams: [
              MediaStreamInfo(
                type: 'video',
                codec: 'hevc',
                width: 3840,
                height: 2160,
                frameRate: 60,
                pixelFormat: 'yuv420p10le',
                colorTransfer: 'smpte2084',
              ),
            ],
          )
        : sampleVideo;
    await tester.runAsync(() => f.session.acquireMany(InputKind.files));
    await tester.pumpWidget(
      MaterialApp(
        home: BatchReviewPage(session: f.session, task: ConversionTask.video),
      ),
    );
    await settleIO(tester);
    final notice = find.textContaining('HDR will be converted to SDR');
    await tester.scrollUntilVisible(
      notice,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(notice, findsOneWidget);
    expect(find.textContaining('source preview shows'), findsNothing);
    expect(
      find.text('Resolution reduced from 3840 × 2160 to 1920 × 1080.'),
      findsOneWidget,
    );
    expect(find.text('Frame rate reduced from 60 to 30 fps.'), findsOneWidget);
    expect(f.session.queue.record, isNull);
    expect(f.engine.videoCount, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'canceling a later picker reports retained two-file selection without work',
    (tester) async {
      addTearDown(() => disposeWidgetSession(tester, f));
      batch.count = 2;
      await tester.runAsync(() => f.session.acquireMany(InputKind.files));
      final selected = f.session.sources.toList();
      final before = (await tester.runAsync(
        () async => [
          for (final source in selected)
            [
              await source.input.file.readAsBytes(),
              await File('${source.input.file.parent.path}/input.json')
                  .readAsBytes(),
            ],
        ],
      ))!;
      expect(selected, hasLength(2));
      await tester.pumpWidget(
        MaterialApp(home: SourcePage(loadSession: () async => f.session)),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.textContaining('2 files · '), 200);
      expect(find.textContaining('2 files · '), findsOneWidget);
      final inspected = f.engine.probeCount;
      batch.pickerCanceled = true;
      await tester.runAsync(() => f.session.acquireMany(InputKind.files));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Import canceled. 2 files remain selected.'),
        -200,
      );
      expect(
        find.text('Import canceled. 2 files remain selected.'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(find.textContaining('2 files · '), 200);
      expect(find.textContaining('2 files · '), findsOneWidget);
      expect(find.text('0 files added. 0 files need attention.'), findsNothing);
      expect(f.session.sources, orderedEquals(selected));
      expect(f.session.acquisitionIssues, isEmpty);
      expect(f.engine.probeCount, inspected);
      expect(f.session.jobs.records, isEmpty);
      expect(f.session.queue.record, isNull);
      expect(f.engine.videoCount + f.engine.audioCount, 0);
      final after = await tester.runAsync(
        () async => [
          for (final source in selected)
            [
              await source.input.file.readAsBytes(),
              await File('${source.input.file.parent.path}/input.json')
                  .readAsBytes(),
            ],
        ],
      );
      expect(after, before);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'batch review shows blocked files and queues only the explicit ready subset',
    (tester) async {
      addTearDown(() => disposeWidgetSession(tester, f));
      tester.view.physicalSize = const Size(440, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      f.engine.onProbe = (path) async => path.contains('nativebatch-1-1')
          ? const MediaInfo(
              format: 'mp3',
              duration: Duration(seconds: 10),
              streams: [MediaStreamInfo(type: 'audio', codec: 'mp3')],
            )
          : sampleVideo;
      await tester.runAsync(() => f.session.acquireMany(InputKind.files));
      await tester.pumpWidget(
        MaterialApp(
          home: BatchReviewPage(session: f.session, task: ConversionTask.video),
        ),
      );
      await settleIO(tester);
      expect(find.textContaining('Blocked'), findsWidgets);
      final checkboxes = find.byType(CheckboxListTile);
      expect(checkboxes, findsNWidgets(3));
      await tester.tap(checkboxes.first);
      await tester.pump();
      final add = find.widgetWithText(FilledButton, 'Add 1 to queue');
      await tester.scrollUntilVisible(
        add,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.runAsync(() async {
        await tester.tap(add);
        for (var i = 0; i < 100 && f.session.isBusy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await settleIO(tester);
      if (find.byType(QueuePage).evaluate().isEmpty) {
        throw TestFailure(
          'Queue missing: busy=${f.session.isBusy}, jobs=${f.session.jobs.records.length}, texts=${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList()}',
        );
      }
      expect(find.byType(QueuePage), findsOneWidget);
      expect(f.session.jobs.records.length, 1);
      expect(f.engine.videoCount, 0);
      expect(find.text('Start 1 file'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'queue is explicit, canceling waiting members retains jobs and files',
    (tester) async {
      addTearDown(() => disposeWidgetSession(tester, f));
      await tester.runAsync(() async {
        await f.session.acquireMany(InputKind.files);
        final cap = await f.engine.initialize();
        final plans = f.session.sources
            .map(
              (source) => BatchPlan.resolve(
                source: source,
                task: ConversionTask.video,
                capabilities: cap,
                encoder: VideoEncoder.mediaCodec,
              ),
            )
            .toList();
        await f.session.prepareBatch(plans);
      });
      await tester.pumpWidget(MaterialApp(home: QueuePage(session: f.session)));
      await settleIO(tester);
      expect(find.text('Start 3 files'), findsOneWidget);
      expect(find.text('3 files ready'), findsOneWidget);
      expect(find.text('Cancel queue'), findsNothing);
      expect(f.engine.videoCount, 0);
      await tester.tap(find.byType(PopupMenuButton<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel queue'));
      await tester.pumpAndSettle();
      expect(find.text('Cancel this queue?'), findsOneWidget);
      expect(f.session.queue.record!.count(QueueMemberState.canceled), 0);
      await tester.tap(find.widgetWithText(FilledButton, 'Cancel queue'));
      await settleIO(tester);
      expect(f.session.queue.record!.count(QueueMemberState.canceled), 3);
      expect(f.session.jobs.records.length, 3);
      expect(f.engine.videoCount, 0);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('batch and queue remain scrollable at narrow 200 percent text', (
    tester,
  ) async {
    addTearDown(() => disposeWidgetSession(tester, f));
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => f.session.acquireMany(InputKind.files));
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: BatchReviewPage(session: f.session, task: ConversionTask.video),
      ),
    );
    await settleIO(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
