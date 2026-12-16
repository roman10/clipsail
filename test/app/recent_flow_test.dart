import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/features/library/library_model.dart';
import 'package:video_converter/features/library/library_page.dart';
import 'package:video_converter/features/library/library_states.dart';
import 'package:video_converter/features/recent/recent_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/l10n/app_language.dart';
import 'package:video_converter/l10n/app_strings.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture f;
  late JobRecord job;
  late File output;
  var ownedByApp = false;
  final opened = <String?>[];
  setUp(() async {
    ownedByApp = false;
    f = await SessionFixture.create();
    await f.session.acquire(InputKind.files);
    await f.session.convertAudio(
      AudioConversionPlan.create(
        source: f.session.source!,
        capabilities: await f.engine.initialize(),
        target: AudioTarget.mp3,
      ),
    );
    job = f.session.currentJob!;
    output = f.session.result!.file;
    opened.clear();
  });
  tearDown(() => f.dispose(disposeSession: !ownedByApp));
  Widget page({TextScaler scaler = TextScaler.noScaling}) => MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: scaler),
      child: child!,
    ),
    home: LibraryPage(
      session: f.session,
      onReload: () {},
      onOpen: opened.add,
      onSelectTask: (_) {},
      onAddMedia: (_) {},
    ),
  );
  Finder openRow(String id) => find.byKey(ValueKey('open-$id'));
  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  Future<void> openRemoved(WidgetTester tester) async {
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Removed entries (1)'));
    await tester.pumpAndSettle();
  }

  Future<void> tapIo(WidgetTester tester, Finder finder) async {
    final finished = Completer<void>();
    var started = f.session.jobs.isRunning;
    void observe() {
      started |= f.session.jobs.isRunning;
      if (started && !f.session.jobs.isRunning && !finished.isCompleted) {
        finished.complete();
      }
    }

    f.session.jobs.addListener(observe);
    try {
      await tester.tap(finder);
      await tester.pump(const Duration(milliseconds: 350));
      // Keep UI callbacks in the widget zone and allow real filesystem events
      // to drain until the owner's final idle notification. A menu that only
      // opens a confirmation has not started a job operation yet.
      final deadline = Stopwatch()..start();
      while (started &&
          !finished.isCompleted &&
          deadline.elapsed < const Duration(seconds: 30)) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        // Yield real I/O without charging every filesystem continuation a
        // 10ms sleep, and advance virtual route/animation time as well.
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        f.session.jobs.isRunning,
        isFalse,
        reason: 'Recent management did not finish before its deadline',
      );
      if (started) expect(finished.isCompleted, isTrue);
      await tester.pumpAndSettle();
    } finally {
      f.session.jobs.removeListener(observe);
    }
  }

  Future<void> menu(WidgetTester tester, String choice) async {
    final manage = find.byKey(ValueKey('manage-${job.id}'));
    await reveal(tester, manage);
    await tester.tap(manage);
    await tester.pumpAndSettle();
    await tapIo(tester, find.text(choice));
  }

  test('a removed result retains its exact job identity for verified open and save', () async {
    await f.session.setHistoryRemoved(job.id, true);
    final controller = ResultController(f.session, job.id);
    try {
      await controller.load();
      expect(controller.job?.id, job.id);
      expect(controller.job?.historyRemoved, isTrue);
      await controller.open();
      await controller.save('Hidden-result.mp3');
      expect(f.platform.openCount, 1);
      expect(f.platform.writeCount, 1);
      expect(controller.job?.exportState, ExportState.saved);
      expect(f.session.jobs.records, isEmpty);
      expect(f.engine.audioCount, 1);
    } finally {
      controller.dispose();
    }
  });

  testWidgets(
    'Removed entries opens the retained result route before restoring its entry',
    (tester) async {
      await tester.runAsync(() => f.session.setHistoryRemoved(job.id, true));
      ownedByApp = true;
      await tester.pumpWidget(ConverterApp(loadSession: () async => f.session));
      await tester.pumpAndSettle();
      await openRemoved(tester);
      await reveal(tester, openRow(job.id));
      await tester.tap(openRow(job.id));
      await tester.pump();
      for (
        var i = 0;
        i < 500 && find.byKey(const Key('result-open')).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(ResultPage), findsOneWidget);
      expect(find.byKey(const Key('result-open')), findsOneWidget);
      expect(f.session.jobs.records, isEmpty);
      expect(f.engine.audioCount, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('management has its own label and tap bounds', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(page());
      final manage = find.byKey(ValueKey('manage-${job.id}'));
      await reveal(tester, manage);
      final label =
          'Manage entry: Audio conversion · MP3 from ${libraryDate(job.createdAt)}';
      final node = tester.getSemantics(find.byTooltip(label));
      expect(
        node.rect.height,
        lessThanOrEqualTo(tester.getSize(manage).height),
      );
      expect(node.rect.height, greaterThanOrEqualTo(48));
      expect(node.getSemanticsData().tooltip, label);
      await tester.pumpWidget(const SizedBox());
    } finally {
      semantics.dispose();
    }
  });
  testWidgets('real empty, loading and failed states are distinct', (
    tester,
  ) async {
    Widget library({ConverterSession? session, bool failed = false}) =>
        MaterialApp(
          home: LibraryPage(
            session: session,
            failed: failed,
            onReload: _nothing,
            onOpen: _ignore,
            onSelectTask: (_) {},
            onAddMedia: (_) {},
          ),
        );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RecentPage(onReload: _nothing, onOpen: _ignore),
        ),
      ),
    );
    expect(find.text('No conversions yet'), findsNothing);
    expect(find.byType(LibraryLoadingView), findsOneWidget);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RecentPage(failed: true, onReload: _nothing, onOpen: _ignore),
        ),
      ),
    );
    expect(find.text('No conversions yet'), findsNothing);
    expect(find.text('Try again'), findsOneWidget);
    // Loading and failure never show first-run onboarding.
    await tester.pumpWidget(library());
    expect(find.text('No conversions yet'), findsNothing);
    expect(find.text('Add your first video'), findsNothing);
    expect(find.byType(LibraryLoadingView), findsOneWidget);
    await tester.pumpWidget(library(failed: true));
    expect(find.text('No conversions yet'), findsNothing);
    expect(find.text('Add your first video'), findsNothing);
    expect(find.text('Couldn’t open your Library'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    await tester.runAsync(() => f.session.setHistoryRemoved(job.id, true));
    await tester.pumpWidget(page());
    expect(find.text('No conversions yet'), findsOneWidget);
    expect(find.byTooltip('More options'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'recent result has actual size, date and explicit open; removal and restore keep bytes',
    (tester) async {
      await tester.pumpWidget(page());
      expect(find.text('Audio conversion · MP3'), findsOneWidget);
      expect(find.text('MP3'), findsOneWidget);
      expect(find.text('4 bytes'), findsOneWidget);
      final semantics = tester.ensureSemantics();
      expect(
        find.bySemanticsLabel(RegExp('${job.createdAt.toLocal().year}-')),
        findsOneWidget,
      );
      semantics.dispose();
      await reveal(tester, openRow(job.id));
      await tester.tap(openRow(job.id));
      expect(opened, [job.id]);
      final before = f.session.jobs.records.single.toJson()
        ..remove('updatedAt')
        ..remove('revision');
      // Removal only hides the entry: no confirmation, Undo instead.
      await menu(tester, 'Remove from Library');
      expect(find.text('Remove entry from Library?'), findsNothing);
      expect(f.session.jobs.records, isEmpty);
      expect(find.text('Removed from Library'), findsOneWidget);
      expect(await tester.runAsync(output.exists), isTrue);
      await tapIo(tester, find.text('Undo'));
      expect(f.session.jobs.records.single.id, job.id);
      // Undo restores the same entry (only its save stamps move): visible, openable, files untouched.
      final after = f.session.jobs.records.single.toJson()
        ..remove('updatedAt')
        ..remove('revision');
      expect(after, before);
      expect(await tester.runAsync(output.exists), isTrue);
      // Undo restores silently: no second snackbar.
      expect(find.text('Restored to Library'), findsNothing);
      await reveal(tester, openRow(job.id));
      await tester.tap(openRow(job.id));
      expect(opened, [job.id, job.id]);
      await menu(tester, 'Remove from Library');
      expect(f.session.jobs.records, isEmpty);
      await openRemoved(tester);
      expect(find.text('Back to Library'), findsOneWidget);
      expect(find.text('Audio conversion · MP3'), findsOneWidget);
      await menu(tester, 'Restore to Library');
      expect(f.session.jobs.records.single.id, job.id);
      expect(find.text('Restored to Library'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'deletion requires review confirmation and retains a deleted history entry',
    (tester) async {
      await tester.pumpWidget(page());
      await menu(tester, 'Delete app-owned result');
      expect(find.text('Delete app-owned result?'), findsOneWidget);
      expect(await tester.runAsync(output.exists), isTrue);
      await tester.tap(find.text('Keep result'));
      await tester.pumpAndSettle();
      expect(await tester.runAsync(output.exists), isTrue);
      await menu(tester, 'Delete app-owned result');
      await tapIo(tester, find.text('Delete app result'));
      expect(find.text('Deleted'), findsOneWidget);
      final semantics = tester.ensureSemantics();
      expect(
        find.bySemanticsLabel(RegExp('Last output: 4 bytes')),
        findsOneWidget,
      );
      semantics.dispose();
      // A deleted result no longer counts toward what the app holds.
      expect(find.textContaining('in ClipSail'), findsNothing);
      expect(tester.widget<InkWell>(openRow(job.id)).onTap, isNull);
      expect(await tester.runAsync(output.exists), isFalse);
      expect(f.session.jobs.records.single.state, JobState.deleted);
      expect(f.engine.audioCount, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'an uncertain save adds a second acknowledgement and declining keeps the result',
    (tester) async {
      await tester.runAsync(() async {
        final directory = await Directory('${f.root.path}/export-journal')
            .create();
        await File('${directory.path}/uncertain.json').writeAsString(
          jsonEncode({
            'source': job.resultPath,
            'attempt': 'uncertain-attempt',
            'phase': 'interrupted',
          }),
        );
      });
      await tester.pumpWidget(page());
      await menu(tester, 'Delete app-owned result');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Delete despite uncertain save?'), findsOneWidget);
      expect(await tester.runAsync(output.exists), isTrue);
      await tester.tap(find.text('Keep result'));
      await tester.pumpAndSettle();
      expect(await tester.runAsync(output.exists), isTrue);
      await menu(tester, 'Delete app-owned result');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tapIo(tester, find.text('Delete app result anyway'));
      expect(f.session.jobs.records.single.state, JobState.deleted);
      expect(f.platform.checkCount + f.platform.writeCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'missing result after recovery is explicit and offers job review instead of a valid open',
    (tester) async {
      await tester.runAsync(() async {
        await output.delete();
        await f.session.jobs.initialize();
      });
      await tester.pumpWidget(page());
      final semantics = tester.ensureSemantics();
      expect(
        find.bySemanticsLabel(RegExp('output is missing or changed')),
        findsOneWidget,
      );
      semantics.dispose();
      expect(find.text('4 bytes'), findsNothing);
      expect(find.text('Can’t verify output'), findsOneWidget);
      // The redesign shows 'Review' twice: the row's own action button and
      // the attention banner's button above the list.
      expect(find.widgetWithText(FilledButton, 'Review'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Review'), findsOneWidget);
      await reveal(tester, openRow(job.id));
      await tester.tap(openRow(job.id));
      expect(opened, [job.id]);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'active work can open progress while management remains disabled',
    (tester) async {
      late Completer<void> entered, release;
      late Future<void> running;
      await tester.runAsync(() async {
        entered = Completer<void>();
        release = Completer<void>();
        f.engine.onAudio = (input, directory, target) async {
          entered.complete();
          await release.future;
          return f.engine.publishAudio(input, directory, target);
        };
        running = f.session.convertAudio(
          AudioConversionPlan.create(
            source: f.session.source!,
            capabilities: await f.engine.initialize(),
            target: AudioTarget.m4a,
          ),
        );
        await entered.future;
      });
      await tester.pumpWidget(page());
      final active = f.session.currentJob!.id;
      // The running banner animates, so the page never settles.
      Future<void> show(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pump(const Duration(milliseconds: 300));
      }

      await show(openRow(active));
      await tester.tap(openRow(active));
      expect(opened.single, active);
      opened.clear();
      await show(find.text('View progress'));
      await tester.tap(find.text('View progress'));
      expect(opened, [null]);
      final manage = find.byKey(ValueKey('manage-${job.id}'));
      await show(manage);
      expect(tester.widget<PopupMenuButton<String>>(manage).enabled, isFalse);
      release.complete();
      await tester.runAsync(() => running);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'small phone and 200 percent text retain reachable management and confirmation',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(page(scaler: TextScaler.linear(2)));
      await menu(tester, 'Delete app-owned result');
      final keep = find.text('Keep result');
      await tester.ensureVisible(keep);
      await tester.pumpAndSettle();
      expect(keep.hitTestable(), findsOneWidget);
      await tester.tap(keep);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('every JobStore warning is translated in every catalog', () {
    final source = File('lib/jobs/job_store.dart').readAsStringSync();
    final warnings = RegExp(r"warnings\.add\(\s*'([^']+)'")
        .allMatches(source)
        .map((m) => m[1]!)
        .toList();
    expect(warnings, hasLength(greaterThanOrEqualTo(5)));
    for (final language in AppLanguage.values) {
      if (language == AppLanguage.english) continue;
      final catalog = jsonDecode(
        File('assets/l10n/${language.locale.toLanguageTag()}.json')
            .readAsStringSync(),
      ) as Map;
      for (final warning in warnings) {
        expect(catalog[warning], isA<String>(), reason: '$language: $warning');
        expect(catalog[warning], isNot(warning), reason: '$language');
      }
    }
  });

  testWidgets('store warnings render translated', (tester) async {
    await tester.runAsync(
      () => AppStrings.delegate.load(AppLanguage.german.locale),
    );
    const warning =
        'A deleted result has no readable deletion authorization. Its remaining files were retained.';
    f.session.jobs.store.warnings.add(warning);
    await tester.pumpWidget(
      MaterialApp(
        locale: AppLanguage.german.locale,
        supportedLocales: AppLanguage.supportedLocales,
        localizationsDelegates: const [
          AppStrings.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: LibraryPage(
          session: f.session,
          onReload: () {},
          onOpen: opened.add,
          onSelectTask: (_) {},
          onAddMedia: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(warning), findsNothing);
    expect(
      find.textContaining('keine lesbare Löschberechtigung'),
      findsOneWidget,
    );
  });
}

void _nothing() {}
void _ignore(String? _) {}
