import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/library/library_page.dart';
import 'package:video_converter/features/queue/queue_page.dart' as batch;
import 'package:video_converter/features/queue/shell_queue_page.dart' as shell;
import 'package:video_converter/features/results/batch_results_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/queue/queue_record.dart';

import '../support/session_fixture.dart';

Future<void> waitForShell(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 1000; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) return;
  }
  fail('Shell operation did not finish');
}

void main() {
  testWidgets(
    'Library searches receipt-bound aliases and preserves free bulk-result access',
    (tester) async {
      final fixture = (await tester.runAsync(SessionFixture.create))!;
      try {
        await tester.runAsync(() async {
          await fixture.session.acquire(InputKind.files);
          await fixture.session.convertAudio(
            AudioConversionPlan.create(
              source: fixture.session.source!,
              capabilities: await fixture.engine.initialize(),
              target: AudioTarget.mp3,
            ),
          );
          final job = fixture.session.currentJob!;
          await fixture.session.renameResult(
            jobId: job.id,
            resultSha256: job.resultSha256!,
            reviewedName: 'Reviewed-output.mp3',
            extension: 'mp3',
            expectedRevision: null,
          );
        });
        await tester.pumpWidget(
          MaterialApp(
            home: LibraryPage(
              session: fixture.session,
              onReload: () {},
              onOpen: (_) {},
              onSelectTask: (_) {},
              onAddMedia: (_) {},
            ),
          ),
        );
        await waitForShell(
          tester,
          () => find.text('Reviewed-output.mp3').evaluate().isNotEmpty,
        );
        expect(fixture.session.features.allows(AppFeature.batch), isFalse);
        await tester.enterText(find.byType(TextField), 'reviewed-OUTPUT');
        await tester.pumpAndSettle();
        expect(find.text('Reviewed-output.mp3'), findsOneWidget);
        expect(find.text('No matching items'), findsNothing);
        await tester.tap(find.byTooltip('Select results'));
        await tester.pumpAndSettle();
        // Selection stays in the Library list: the searched row is selectable.
        expect(find.byType(BatchResultsPage), findsNothing);
        expect(find.text('0 selected'), findsOneWidget);
        await tester.tap(find.text('Reviewed-output.mp3'));
        await tester.pumpAndSettle();
        expect(find.text('1 selected'), findsOneWidget);
        expect(
          tester
              .widget<TextButton>(
                find.byKey(const ValueKey('library-selection-save')),
              )
              .onPressed,
          isNotNull,
        );
        expect(fixture.platform.chooseCount, 0);
        expect(fixture.session.currentJob!.state, JobState.completed);
        await tester.pumpWidget(const SizedBox());
      } finally {
        await tester.runAsync(fixture.dispose);
      }
    },
  );

  testWidgets(
    'Queue tab retains the durable waiting queue and encodes only on explicit Start',
    (tester) async {
      final fixture = (await tester.runAsync(
        () => SessionFixture.create(
          features: const FeaturePolicy(internalProEnabled: true),
          availableBytes: () async => 1 << 40,
        ),
      ))!;
      try {
        await tester.runAsync(() async {
          await fixture.session.acquire(InputKind.files);
          final job = await fixture.session.jobs.store.create(
            fixture.session.source!.input.file,
            const JobRequest.video(
              VideoSettings(encoder: VideoEncoder.mediaCodec),
            ),
          );
          await fixture.session.jobs.initialize();
          await fixture.session.queue.create('shell-queue', [job.id]);
        });
        await tester.pumpWidget(
          MaterialApp(
            home: shell.QueuePage(
              session: fixture.session,
              onReload: () {},
              onOpen: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(batch.QueuePage), findsOneWidget);
        expect(
          fixture.session.queue.record!.members.single.state,
          QueueMemberState.waiting,
        );
        expect(fixture.engine.videoCount, 0);
        await tester.ensureVisible(find.text('Start 1 file'));
        await tester.tap(find.text('Start 1 file'));
        await waitForShell(
          tester,
          () =>
              !fixture.session.isBusy &&
              fixture.session.queue.record!.members.single.state ==
                  QueueMemberState.completed,
        );
        expect(fixture.engine.videoCount, 1);
        expect(fixture.session.jobs.records.single.state, JobState.completed);
        expect(
          await tester.runAsync(
            () => fixture.session.source!.input.file.exists(),
          ),
          isTrue,
        );
        await tester.pumpWidget(const SizedBox());
      } finally {
        await tester.runAsync(fixture.dispose);
      }
    },
  );
}
