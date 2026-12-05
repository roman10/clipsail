import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/results/batch_results_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/platform/file_types.dart';

import '../support/session_fixture.dart';

Future<void> settleBatchIo(WidgetTester tester, SessionFixture fixture) async {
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
  fail(
    'Batch result review did not become idle: busy=${fixture.session.isBusy}, saves=${fixture.platform.chooseCount}/${fixture.platform.writeCount}, dialogs=${find.byType(AlertDialog).evaluate().length}',
  );
}

Future<void> scrollResults(WidgetTester tester, Finder finder, double delta) =>
    tester.scrollUntilVisible(
      finder,
      delta,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 50,
    );

Future<void> press(
  WidgetTester tester,
  Finder finder, {
  double delta = 180,
}) async {
  await scrollResults(tester, finder, delta);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
}

Finder resultRow(String name) => find.widgetWithText(CheckboxListTile, name);
Finder saveButton() =>
    find.widgetWithText(FilledButton, 'Save selected copies');
Finder shareButton() =>
    find.widgetWithText(OutlinedButton, 'Share selected results');

void main() {
  late SessionFixture fixture;
  late List<JobRecord> jobs;
  setUp(() async {
    fixture = await SessionFixture.create(features: const FeaturePolicy());
    await fixture.session.acquire(InputKind.files);
    jobs = [];
    for (var i = 1; i <= 3; i++) {
      await fixture.session.convertAudio(
        AudioConversionPlan.create(
          source: fixture.session.source!,
          capabilities: await fixture.engine.initialize(),
          target: AudioTarget.mp3,
        ),
      );
      final job = fixture.session.currentJob!;
      jobs.add(job);
      await fixture.session.resultNames.rename(
        jobId: job.id,
        resultSha256: job.resultSha256!,
        reviewedName: 'Clip-$i.mp3',
        extension: 'mp3',
        expectedRevision: null,
      );
    }
  });
  tearDown(() => fixture.dispose());

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(home: BatchResultsPage(session: fixture.session)),
    );
    await settleBatchIo(tester, fixture);
  }

  for (final action in ['save', 'share', 'delete']) {
    testWidgets('covered selection cannot admit a captured $action callback', (
      tester,
    ) async {
      await mount(tester);
      await press(tester, resultRow('Clip-1.mp3'));
      await tester.pumpAndSettle();
      final button = switch (action) {
        'save' => saveButton(),
        'share' => shareButton(),
        _ => find.widgetWithText(OutlinedButton, 'Delete selected app results'),
      };
      await scrollResults(tester, button, 180);
      final callback = action == 'save'
          ? tester.widget<FilledButton>(button).onPressed!
          : tester.widget<OutlinedButton>(button).onPressed!;
      final navigator = Navigator.of(tester.element(button));
      final closed = navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('Another current page')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Another current page'), findsOneWidget);
      Map<String, List<int>> privateBytes() => {
        for (final file
            in fixture.root
                .listSync(recursive: true, followLinks: false)
                .whereType<File>())
          file.path.substring(fixture.root.path.length + 1): file
              .readAsBytesSync(),
      };
      final before = privateBytes();
      var deletionReviewAppeared = false;
      try {
        callback(); // Captured before the route changed, without rebuilding it.
        // Drain any faulty admission too, so a red regression does not leave a
        // pending confirmation/tool owner in teardown. Never authorize deletion.
        for (var i = 0; i < 1000; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          final keep = find.text('Keep results');
          if (keep.evaluate().isNotEmpty) {
            deletionReviewAppeared = true;
            await tester.tap(keep);
            await tester.pumpAndSettle();
          }
          if (!fixture.session.isBusy && !tester.binding.hasScheduledFrame) {
            break;
          }
        }
        expect(fixture.session.isBusy, isFalse);
        expect(deletionReviewAppeared, isFalse);
        expect(find.text('Another current page'), findsOneWidget);
        expect(fixture.platform.chooseCount, 0);
        expect(fixture.platform.writeCount, 0);
        expect(fixture.platform.shareCount, 0);
        expect(privateBytes(), before);
        expect(
          fixture.session.jobs.records,
          everyElement(
            predicate<JobRecord>((job) => job.state == JobState.completed),
          ),
        );
      } finally {
        navigator.pop();
        await tester.pumpAndSettle();
        await closed;
        await tester.pumpWidget(const SizedBox());
      }
    });
  }

  testWidgets(
    'opening result selection beneath a session listener defers acquisition until after route build',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ListenableBuilder(
            listenable: fixture.session,
            builder: (context, _) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => BatchResultsPage(session: fixture.session),
                  ),
                ),
                child: const Text('Open result selection'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open result selection'));
      await settleBatchIo(tester, fixture);
      expect(tester.takeException(), isNull);
      expect(find.text('Save or share completed results'), findsOneWidget);
      expect(fixture.platform.chooseCount, 0);
      expect(fixture.platform.shareCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'free users review completed results and export only after explicit selection and Save',
    (tester) async {
      expect(fixture.session.features.allows(AppFeature.batch), isFalse);
      await mount(tester);
      await scrollResults(tester, saveButton(), 180);
      expect(tester.widget<FilledButton>(saveButton()).onPressed, isNull);
      expect(fixture.platform.chooseCount, 0);
      expect(fixture.platform.shareCount, 0);
      await press(tester, resultRow('Clip-1.mp3'), delta: -180);
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(resultRow('Clip-1.mp3')).value,
        isTrue,
      );
      expect(fixture.platform.chooseCount, 0);
      await press(tester, saveButton());
      await settleBatchIo(tester, fixture);
      expect(fixture.platform.chooseCount, 1);
      expect(fixture.platform.chosenName, 'Clip-1.mp3');
      expect(fixture.platform.writeCount, 1);
      expect(fixture.platform.shareCount, 0);
      expect(fixture.engine.audioCount, 3);
      await scrollResults(tester, resultRow('Clip-1.mp3'), -180);
      expect(
        tester.widget<CheckboxListTile>(resultRow('Clip-1.mp3')).value,
        isFalse,
      );
      await scrollResults(tester, saveButton(), 180);
      expect(tester.widget<FilledButton>(saveButton()).onPressed, isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'partial Save deselects successful members and retry only exports the remaining failure',
    (tester) async {
      final attempted = <String>[];
      fixture.platform.onChoose = () async {
        attempted.add(fixture.platform.chosenName!);
        fixture.platform.writeError = fixture.platform.chooseCount == 2
            ? FileActionError.permissionDenied
            : null;
      };
      await mount(tester);
      await press(tester, find.text('Select or clear all available results'));
      await tester.pumpAndSettle();
      expect(fixture.platform.chooseCount, 0);
      await press(tester, saveButton());
      await settleBatchIo(tester, fixture);
      expect(fixture.platform.chooseCount, 3);
      expect(fixture.platform.writeCount, 3);
      final failed = attempted[1];
      for (final name in ['Clip-1.mp3', 'Clip-2.mp3', 'Clip-3.mp3']) {
        await scrollResults(tester, resultRow(name), -180);
        expect(
          tester.widget<CheckboxListTile>(resultRow(name)).value,
          name == failed,
        );
      }
      await scrollResults(
        tester,
        find.textContaining('2 saved · 0 shared · 1 failed'),
        180,
      );
      expect(
        find.textContaining('2 saved · 0 shared · 1 failed'),
        findsOneWidget,
      );
      // Retry is another deliberate action; successful copies are no longer selected.
      await press(tester, saveButton(), delta: -180);
      await settleBatchIo(tester, fixture);
      expect(fixture.platform.chooseCount, 4);
      expect(fixture.platform.writeCount, 4);
      expect(attempted.last, failed);
      expect(attempted.where((name) => name != failed).length, 2);
      await scrollResults(tester, saveButton(), -180);
      expect(tester.widget<FilledButton>(saveButton()).onPressed, isNull);
      expect(
        fixture.session.jobs.records,
        everyElement(
          predicate<JobRecord>((job) => job.state == JobState.completed),
        ),
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Share is an explicit free action and completed handoffs are deselected',
    (tester) async {
      await mount(tester);
      await press(tester, resultRow('Clip-3.mp3'));
      await tester.pumpAndSettle();
      expect(fixture.platform.shareCount, 0);
      await press(tester, shareButton());
      await settleBatchIo(tester, fixture);
      expect(fixture.platform.shareCount, 1);
      expect(fixture.platform.chooseCount, 0);
      await scrollResults(tester, shareButton(), 180);
      expect(tester.widget<OutlinedButton>(shareButton()).onPressed, isNull);
      await scrollResults(
        tester,
        find.text('Share sheet closed.'),
        180,
      );
      expect(
        find.text('Share sheet closed.'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'unreadable alias retains selectable verified result and exports the reviewed default name',
    (tester) async {
      final job = jobs.first;
      final alias = File('${fixture.root.path}/result-names/${job.id}.json');
      await tester.runAsync(() => alias.writeAsString('{unreadable'));
      final fallback = 'Converted-${job.id}.mp3';
      await mount(tester);
      await scrollResults(tester, resultRow(fallback), 180);
      expect(
        find.text(
          'Saved name unavailable. Review the default name before exporting.',
        ),
        findsOneWidget,
      );
      expect(
        tester.widget<CheckboxListTile>(resultRow(fallback)).onChanged,
        isNotNull,
      );
      await press(tester, resultRow(fallback));
      await tester.pumpAndSettle();
      await press(tester, saveButton());
      await settleBatchIo(tester, fixture);
      expect(fixture.platform.chosenName, fallback);
      expect(fixture.platform.writeCount, 1);
      expect(await tester.runAsync(alias.readAsString), '{unreadable');
      expect(
        fixture.session.jobs.retainedRecords
            .singleWhere((j) => j.id == job.id)
            .state,
        JobState.completed,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'unverified result cannot be selected while other completed results stay available',
    (tester) async {
      final artifact = await tester.runAsync(
        () => fixture.session.jobs.readResult(jobs.first.id),
      );
      await tester.runAsync(
        () => artifact!.result.file.writeAsBytes([5, 5, 5]),
      );
      await mount(tester);
      await scrollResults(tester, find.text('Unavailable result'), 180);
      expect(
        tester
            .widget<CheckboxListTile>(resultRow('Unavailable result'))
            .onChanged,
        isNull,
      );
      await press(
        tester,
        find.text('Select or clear all available results'),
        delta: -180,
      );
      await tester.pumpAndSettle();
      await press(tester, saveButton());
      await settleBatchIo(tester, fixture);
      expect(fixture.platform.chooseCount, 2);
      expect(fixture.platform.writeCount, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'name search preserves reviewed selections and reports hidden selections',
    (tester) async {
      await mount(tester);
      await press(tester, resultRow('Clip-2.mp3'));
      await tester.pumpAndSettle();
      await scrollResults(tester, find.byKey(const Key('result-search')), -180);
      await tester.enterText(find.byKey(const Key('result-search')), 'CLIP-1');
      await tester.pumpAndSettle();
      expect(resultRow('Clip-2.mp3'), findsNothing);
      expect(
        find.textContaining('1 selected results are hidden'),
        findsOneWidget,
      );
      await press(tester, resultRow('Clip-1.mp3'));
      await tester.pumpAndSettle();
      await scrollResults(tester, find.byKey(const Key('result-search')), -180);
      await tester.enterText(
        find.byKey(const Key('result-search')),
        'no matching result',
      );
      await tester.pumpAndSettle();
      expect(find.text('No results match this name.'), findsOneWidget);
      expect(fixture.platform.chooseCount, 0);
      await tester.enterText(find.byKey(const Key('result-search')), '');
      await tester.pumpAndSettle();
      await press(tester, saveButton());
      await settleBatchIo(tester, fixture);
      expect(fixture.platform.chooseCount, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('results sort by date, reviewed name and verified output size', (
    tester,
  ) async {
    await tester.runAsync(() async {
      fixture.engine.onAudio = (input, directory, target) async {
        await directory.create(recursive: true);
        final pending = await directory.createTemp('pending-');
        final output = await File('${pending.path}/result.mp3')
            .writeAsBytes(List.filled(16, 7));
        return ResultArtifact.publish(
          pending: pending,
          file: output,
          source: input,
          request: JobRequest.audio(target).toJson(),
          media: const MediaInfo(
            format: 'mp3',
            duration: Duration(seconds: 3),
            streams: [MediaStreamInfo(type: 'audio', codec: 'mp3')],
          ),
          bytes: 16,
          attempts: 1,
          encoder: target.encoder,
          elapsed: const Duration(seconds: 1),
          checkCanceled: () {},
        );
      };
      await fixture.session.convertAudio(
        AudioConversionPlan.create(
          source: fixture.session.source!,
          capabilities: await fixture.engine.initialize(),
          target: AudioTarget.mp3,
        ),
      );
      final job = fixture.session.currentJob!;
      await fixture.session.resultNames.rename(
        jobId: job.id,
        resultSha256: job.resultSha256!,
        reviewedName: 'Large.mp3',
        extension: 'mp3',
        expectedRevision: null,
      );
    });
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(tester);
    List<String> displayedNames() => tester
        .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
        .map((row) => (row.title! as Text).data!)
        .toList();
    expect(displayedNames(), [
      'Large.mp3',
      'Clip-3.mp3',
      'Clip-2.mp3',
      'Clip-1.mp3',
    ]);
    await tester.tap(find.byKey(const Key('result-sort')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Name A–Z').last);
    await tester.pumpAndSettle();
    expect(displayedNames(), [
      'Clip-1.mp3',
      'Clip-2.mp3',
      'Clip-3.mp3',
      'Large.mp3',
    ]);
    await tester.tap(find.byKey(const Key('result-sort')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Largest first').last);
    await tester.pumpAndSettle();
    expect(displayedNames().first, 'Large.mp3');
    expect(fixture.platform.chooseCount, 0);
    await tester.pumpWidget(const SizedBox());
  });

  Future<void> waitForDeletionDialog(
    WidgetTester tester, {
    String title = 'Delete selected app results?',
  }) async {
    for (var i = 0; i < 1000; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (find.text(title).evaluate().isNotEmpty) return;
    }
    fail('Deletion confirmation did not open');
  }

  testWidgets(
    'free deletion requires exact reviewed confirmation and cancel keeps selection',
    (tester) async {
      await mount(tester);
      await press(tester, resultRow('Clip-1.mp3'));
      await tester.pumpAndSettle();
      final remove = find.widgetWithText(
        OutlinedButton,
        'Delete selected app results',
      );
      await press(tester, remove);
      await waitForDeletionDialog(tester);
      expect(find.text('Delete selected app results?'), findsOneWidget);
      expect(
        find.textContaining(
          'Staged inputs, originals, external copies and save journals stay retained.',
        ),
        findsOneWidget,
      );
      expect(fixture.session.isBusy, isTrue);
      expect(
        fixture.session.jobs.records.every(
          (job) => job.state == JobState.completed,
        ),
        isTrue,
      );
      await tester.tap(find.text('Keep results'));
      await settleBatchIo(tester, fixture);
      expect(
        tester.widget<CheckboxListTile>(resultRow('Clip-1.mp3')).value,
        isTrue,
      );
      expect(
        find.text('0 deleted · 0 cleanup pending · 0 failed · 1 kept'),
        findsOneWidget,
      );
      expect(fixture.platform.chooseCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'confirmed deletion removes only selected app results and leaves other exports available',
    (tester) async {
      await mount(tester);
      await press(tester, resultRow('Clip-1.mp3'));
      await tester.pumpAndSettle();
      await press(
        tester,
        find.widgetWithText(OutlinedButton, 'Delete selected app results'),
      );
      await waitForDeletionDialog(tester);
      await tester.tap(find.text('Delete app results'));
      await settleBatchIo(tester, fixture);
      expect(resultRow('Clip-1.mp3'), findsNothing);
      expect(resultRow('Clip-2.mp3'), findsOneWidget);
      expect(
        find.text('1 deleted · 0 cleanup pending · 0 failed · 0 kept'),
        findsOneWidget,
      );
      expect(
        fixture.session.jobs.retainedRecords
            .firstWhere((job) => job.id == jobs.first.id)
            .state,
        JobState.deleted,
      );
      expect(
        await tester.runAsync(
          () => fixture.session.source!.input.file.exists(),
        ),
        isTrue,
      );
      expect(fixture.platform.chooseCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'uncertain deletion asks again at 200% and skipping preserves that result',
    (tester) async {
      await tester.runAsync(() async {
        await fixture.session.jobs.store.save(
          jobs.first.update(
            exportState: ExportState.interrupted,
            exportKind: ExportKind.save,
            exportAttemptId: 'uncertain-save',
          ),
        );
        await fixture.session.jobs.initialize();
      });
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
            home: BatchResultsPage(session: fixture.session),
          ),
        );
        await settleBatchIo(tester, fixture);
        await press(tester, resultRow('Clip-1.mp3'));
        await tester.pumpAndSettle();
        await press(
          tester,
          find.widgetWithText(OutlinedButton, 'Delete selected app results'),
        );
        await waitForDeletionDialog(tester);
        await tester.ensureVisible(find.text('Delete app results'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Delete app results'));
        await waitForDeletionDialog(
          tester,
          title: 'Delete despite uncertain saves?',
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await tester.ensureVisible(find.text('Skip uncertain results'));
        await tester.tap(find.text('Skip uncertain results'));
        await settleBatchIo(tester, fixture);
        expect(
          fixture.session.jobs.retainedRecords
              .firstWhere((job) => job.id == jobs.first.id)
              .state,
          JobState.completed,
        );
        expect(
          tester.widget<CheckboxListTile>(resultRow('Clip-1.mp3')).value,
          isTrue,
        );
        expect(fixture.platform.chooseCount, 0);
        await tester.pumpWidget(const SizedBox());
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    '320x640 at 200% keeps selection, review and explicit export accessible',
    (tester) async {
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
            home: BatchResultsPage(session: fixture.session),
          ),
        );
        await settleBatchIo(tester, fixture);
        for (final label in ['Clip-3.mp3', 'Clip-2.mp3', 'Clip-1.mp3']) {
          await press(tester, resultRow(label));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        }
        expect(fixture.platform.chooseCount, 0);
        await press(tester, saveButton());
        await settleBatchIo(tester, fixture);
        expect(fixture.platform.writeCount, 3);
        await scrollResults(
          tester,
          find.textContaining('3 saved · 0 shared'),
          180,
        );
        expect(find.textContaining('3 saved · 0 shared'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      } finally {
        semantics.dispose();
      }
    },
  );
}
