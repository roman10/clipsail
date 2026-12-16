import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/queue/queue_page.dart';
import 'package:video_converter/features/queue/queue_reselect_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/queue/queue_record.dart';

import '../support/session_fixture.dart';
import '../support/widget_session_disposal.dart';

Future<void> settleReselectIo(
  WidgetTester tester,
  SessionFixture fixture,
) async {
  for (var i = 0; i < 1000; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (!fixture.session.isBusy &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty &&
        !tester.binding.hasScheduledFrame) {
      return;
    }
  }
  fail('Queue reselection did not become idle');
}

Future<void> clickReselect(
  WidgetTester tester,
  Finder finder, {
  double delta = 180,
}) async {
  await tester.scrollUntilVisible(finder, delta);
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.tap(finder);
}

void main() {
  late SessionFixture fixture;
  late JobRecord original;
  setUp(() async {
    fixture = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
      availableBytes: () async => 1 << 40,
    );
    fixture.input.displayName = 'Original.mov';
    await fixture.session.acquire(InputKind.files);
    final source = fixture.session.source!;
    final job = await fixture.session.jobs.store.create(
      source.input.file,
      const JobRequest.video(
        VideoSettings(
          encoder: VideoEncoder.mediaCodec,
          edits: MediaEdits(
            trimStart: Duration(seconds: 1),
            trimEnd: Duration(seconds: 4),
            mute: true,
          ),
        ),
      ),
    );
    await fixture.session.jobs.initialize();
    await fixture.session.queue.create('reselect-test', [job.id]);
    await source.input.file.delete();
    await fixture.session.startQueue();
    original = fixture.session.jobs.retainedRecords.singleWhere(
      (j) => j.id == job.id,
    );
    expect(
      fixture.session.queue.record!.members.single.state,
      QueueMemberState.failed,
    );
    expect(fixture.engine.videoCount, 0);
  });

  Future<void> mount(WidgetTester tester, {bool queue = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: queue
            ? QueuePage(session: fixture.session)
            : QueueReselectPage(session: fixture.session, jobId: original.id),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'queue offers explicit reselection, preserves saved request and waits for separate Start',
    (tester) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      final oldJson = jsonEncode(original.toJson());
      await mount(tester, queue: true);
      // Reselect original lives in the failed row's long-press menu.
      await tester.longPress(
        find.byKey(ValueKey('queue-member-${original.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reselect original'));
      // The explicit route waits for optional preview IO/native drain. Frames
      // alone do not flush that IO; retain the existing bounded idle helper.
      await settleReselectIo(tester, fixture);
      await tester.pumpAndSettle();
      expect(find.byType(QueueReselectPage), findsOneWidget);
      expect(fixture.input.acquireCount, 1);
      fixture.input.displayName = 'Reselected original.mov';
      await clickReselect(tester, find.text('Choose original from Files'));
      await settleReselectIo(tester, fixture);
      expect(
        find.text('This copy matches the original media for this job.'),
        findsOneWidget,
      );
      expect(fixture.engine.videoCount, 0);
      await clickReselect(tester, find.text('Use this original'));
      await settleReselectIo(tester, fixture);
      expect(find.byType(QueueReselectPage), findsNothing);
      final member = fixture.session.queue.record!.members.single;
      expect(member.jobId, isNot(original.id));
      expect(member.state, QueueMemberState.waiting);
      final replacement = fixture.session.jobs.retainedRecords.singleWhere(
        (j) => j.id == member.jobId,
      );
      expect(replacement.request.toJson(), original.request.toJson());
      expect(replacement.sourceSha256, original.sourceSha256);
      expect(replacement.inputPath, isNot(original.inputPath));
      expect(
        jsonEncode(
          fixture.session.jobs.retainedRecords
              .singleWhere((j) => j.id == original.id)
              .toJson(),
        ),
        oldJson,
      );
      expect(fixture.engine.videoCount, 0);
      await tester.scrollUntilVisible(
        find.textContaining('Start 1 file'),
        -180,
      );
      expect(find.textContaining('Start 1 file'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'verified different bytes are explained and cannot replace the queue member',
    (tester) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      fixture.input.onAcquire = (attempt, kind, _) async {
        await fixture.input.commit(attempt, kind);
        final source = File(
          '${fixture.root.path}/inputs/import-$attempt/source.media',
        );
        await source.writeAsBytes([9, 9, 9, 9]);
        final receipt = File('${source.parent.path}/input.json');
        final json =
            jsonDecode(await receipt.readAsString()) as Map<String, dynamic>;
        json['sha256'] = await fileSha256(source);
        await receipt.writeAsString(jsonEncode(json));
        return true;
      };
      await mount(tester);
      await clickReselect(tester, find.text('Choose original from Files'));
      await settleReselectIo(tester, fixture);
      expect(find.textContaining('This is a different file.'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Use this original'), 180);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Use this original'),
            )
            .onPressed,
        isNull,
      );
      expect(fixture.session.queue.record!.members.single.jobId, original.id);
      expect(fixture.session.jobs.retainedRecords.length, 1);
      expect(fixture.engine.videoCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'busy selection disables replacement and waits for a canceled provider to drain',
    (tester) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      final entered = Completer<void>(), release = Completer<void>();
      fixture.input.onAcquire = (attempt, kind, _) async {
        entered.complete();
        await release.future;
        return false;
      };
      fixture.input.onCancel = () {
        if (!release.isCompleted) release.complete();
      };
      await mount(tester);
      await clickReselect(tester, find.text('Choose original from Files'));
      await tester.runAsync(() => entered.future);
      await tester.pump();
      expect(fixture.session.isAcquiring, isTrue);
      final use = find.widgetWithText(FilledButton, 'Use this original');
      await tester.scrollUntilVisible(use, 180);
      expect(tester.widget<FilledButton>(use).onPressed, isNull);
      await clickReselect(tester, find.text('Cancel selection'), delta: -180);
      await settleReselectIo(tester, fixture);
      expect(fixture.session.queue.record!.members.single.jobId, original.id);
      expect(fixture.session.jobs.retainedRecords.length, 1);
      expect(fixture.engine.videoCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('reselection remains usable at 320x640 and 200% text', (
    tester,
  ) async {
    addTearDown(() => disposeWidgetSession(tester, fixture));
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: QueueReselectPage(session: fixture.session, jobId: original.id),
        ),
      );
      await tester.pumpAndSettle();
      await clickReselect(tester, find.text('Choose original from Photos'));
      await settleReselectIo(tester, fixture);
      await tester.scrollUntilVisible(find.text('Use this original'), 180);
      await tester.ensureVisible(find.text('Use this original'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Use this original'),
            )
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      expect(fixture.engine.videoCount, 0);
      await tester.pumpWidget(const SizedBox());
    } finally {
      semantics.dispose();
    }
  });
}
