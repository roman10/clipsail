import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/library/library_page.dart';
import 'package:video_converter/features/results/batch_results_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';
import 'batch_results_test.dart' show settleBatchIo;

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

  Finder bar(String key) => find.byKey(ValueKey('library-selection-$key'));

  testWidgets('selected results save from the Library selection bar', (
    tester,
  ) async {
    await mountActive(tester, fixture);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    await tester.tap(find.byTooltip('Select results'));
    await tester.pumpAndSettle();
    expect(find.byType(BatchResultsPage), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.text('0 selected'), findsOneWidget);
    expect(tester.widget<TextButton>(bar('save')).onPressed, isNull);

    await tester.tap(find.text('Clip-1.mp3'));
    await tester.tap(find.text('Clip-3.mp3'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    expect(fixture.platform.writeCount, 0);

    await tester.tap(bar('save'));
    await settleBatchIo(tester, fixture);
    await tester.pumpAndSettle();
    expect(fixture.platform.writeCount, 2);
    expect(find.textContaining('2 saved'), findsOneWidget);
    // Saved results leave the selection; the mode stays until Cancel.
    expect(find.text('0 selected'), findsOneWidget);

    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    expect(bar('save'), findsNothing);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('selection bar spans the full Library width', (tester) async {
    await mountActive(tester, fixture);
    await tester.tap(find.byTooltip('Select results'));
    await tester.pumpAndSettle();
    final selectionBar = find.byKey(const ValueKey('library-selection-bar'));
    expect(selectionBar, findsOneWidget);
    expect(tester.getSize(selectionBar).width, 800);
    expect(tester.getTopLeft(selectionBar).dx, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Select all then Delete removes only confirmed app results', (
    tester,
  ) async {
    await mountActive(tester, fixture);
    await tester.tap(find.byTooltip('Select results'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Select all'));
    await tester.pumpAndSettle();
    expect(find.text('3 selected'), findsOneWidget);
    await tester.tap(find.text('Clip-2.mp3'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(bar('delete'));
    for (
      var i = 0;
      i < 1000 && find.text('Delete selected app results?').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('Delete selected app results?'), findsOneWidget);
    await tester.tap(find.text('Delete app results'));
    await settleBatchIo(tester, fixture);
    await tester.pumpAndSettle();

    final states = {
      for (final job in fixture.session.jobs.records) job.id: job.state,
    };
    expect(states[jobs[0].id], JobState.deleted);
    expect(states[jobs[1].id], JobState.completed);
    expect(states[jobs[2].id], JobState.deleted);
    expect(find.textContaining('2 deleted'), findsOneWidget);
    expect(fixture.platform.writeCount, 0);
    await tester.pumpWidget(const SizedBox());
  });
}

Future<void> mountActive(WidgetTester tester, SessionFixture fixture) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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
  await settleBatchIo(tester, fixture);
  // Saved names are read from disk after the first frame.
  for (var i = 0; i < 200 && find.text('Clip-3.mp3').evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(find.text('Clip-3.mp3'), findsOneWidget);
}
