import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/app_theme.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/home/home_page.dart';
import 'package:video_converter/features/import/inbound_media_listener.dart';
import 'package:video_converter/features/library/library_controls.dart';
import 'package:video_converter/features/library/library_model.dart';
import 'package:video_converter/features/library/library_page.dart';
import 'package:video_converter/features/library/library_row.dart';
import 'package:video_converter/features/library/library_states.dart';
import 'package:video_converter/features/results/batch_results_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';

import '../support/session_fixture.dart';

/// Publishes a result of an exact size so sorting by size is observable.
Future<ConversionResult> _sized(
  File input,
  Directory directory,
  JobRequest request,
  MediaInfo media,
  String extension,
  int bytes,
) async {
  await directory.create(recursive: true);
  final pending = await directory.createTemp('pending-');
  final output = await File('${pending.path}/result.$extension')
      .writeAsBytes(List.filled(bytes, 7));
  return ResultArtifact.publish(
    pending: pending,
    file: output,
    source: input,
    request: request.toJson(),
    media: media,
    bytes: bytes,
    attempts: 1,
    encoder: 'test',
    elapsed: const Duration(seconds: 1),
    checkCanceled: () {},
  );
}

MediaInfo _audioMedia(AudioTarget target) => MediaInfo(
  format: target.muxer,
  duration: sampleVideo.duration,
  streams: [MediaStreamInfo(type: 'audio', codec: target.codec)],
);

JobRecord _record(SessionFixture f, String name) => f.session.jobs.records
    .firstWhere((job) => f.session.inputDisplayName(job) == name);

Future<void> _stopThumbnails(
  WidgetTester tester,
  ConverterSession session,
) async {
  session.stopLibraryThumbnail().ignore();
  for (var i = 0; i < 1000 && session.isBusy; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
    await tester.pump(const Duration(milliseconds: 1));
  }
  await tester.pump();
  expect(session.isBusy, isFalse);
}

/// Like pumpAndSettle, but yields to real IO so list thumbnail work and the
/// drain that Add media and row menus wait for can finish. With [until], waits
/// for that finder to appear.
Future<void> _settle(WidgetTester tester, [Finder? until]) async {
  for (var i = 0; i < 600; i++) {
    if (until != null && until.evaluate().isNotEmpty) break;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (until == null && i >= 20) break;
  }
  await tester.pumpAndSettle();
}

void main() {
  late List<InputKind?> added;
  late List<ConversionTask> selected;
  late List<String?> opened;
  var reloads = 0, helps = 0;

  setUp(() {
    added = [];
    selected = [];
    opened = [];
    reloads = helps = 0;
  });

  void surface(WidgetTester tester, {Size? size, double text = 1}) {
    tester.view.physicalSize = size ?? const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Widget app(
    ConverterSession? session, {
    bool failed = false,
    bool help = true,
    TargetPlatform platform = TargetPlatform.android,
    Brightness brightness = Brightness.light,
  }) => MaterialApp(
    theme: AppTheme.forBrightness(brightness).copyWith(platform: platform),
    home: LibraryPage(
      session: session,
      failed: failed,
      onReload: () => reloads++,
      onOpen: opened.add,
      onSelectTask: selected.add,
      onAddMedia: added.add,
      onHelp: help ? () => helps++ : null,
    ),
  );

  group('first run', () {
    late SessionFixture f;
    setUp(() async => f = await SessionFixture.create());
    tearDown(() => f.dispose());

    testWidgets(
      'offers Photos & videos, Browse files and the three tasks in order',
      (tester) async {
        surface(tester);
        await tester.pumpWidget(app(f.session));
        expect(find.text('Library'), findsOneWidget);
        expect(find.text('What do you want to make?'), findsOneWidget);
        expect(find.text('Add your first video'), findsNothing);
        expect(
          find.text(
            'Pick one, then choose a file. Up to 500 MB and 10 minutes.',
          ),
          findsOneWidget,
        );
        expect(find.text('Or add media first'), findsOneWidget);
        // All three outcomes are visible without scrolling on a phone.
        final screen = tester.view.physicalSize;
        for (final task in ConversionTask.values) {
          final rect = tester.getRect(find.text(task.label));
          expect(rect.bottom, lessThan(screen.height), reason: task.label);
        }
        expect(
          find.text('Processed on this device. Nothing is uploaded.'),
          findsOneWidget,
        );
        expect(find.text('Get Pro'), findsNothing);
        expect(find.textContaining('share'), findsNothing);
        expect(find.byType(FloatingActionButton), findsNothing);

        await tester.tap(find.text('Photos & videos'));
        await tester.tap(find.text('Browse files'));
        expect(added, [InputKind.photos, InputKind.files]);

        final tops = [
          for (final task in ConversionTask.values)
            tester.getTopLeft(find.text(task.label)).dy,
        ];
        expect(tops, [...tops]..sort());
        for (final task in ConversionTask.values) {
          expect(find.text(task.description), findsOneWidget);
          await tester.tap(find.text(task.label));
        }
        expect(selected, ConversionTask.values);
        expect(opened, isEmpty);
      },
    );

    testWidgets('Help is an icon button with a tooltip only when provided', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(f.session));
      await tester.tap(find.byTooltip('Help'));
      expect(helps, 1);
      await tester.pumpWidget(app(f.session, help: false));
      expect(find.byTooltip('Help'), findsNothing);
    });

    testWidgets(
      'loading shows a skeleton and failure an error, never onboarding',
      (tester) async {
        surface(tester);
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(app(null));
        expect(find.byType(LibraryLoadingView), findsOneWidget);
        expect(find.bySemanticsLabel('Loading saved jobs'), findsOneWidget);
        expect(find.text('Add your first video'), findsNothing);
        expect(find.text('Convert to MP4'), findsNothing);
        await tester.pumpWidget(app(null, failed: true));
        expect(find.byType(LibraryLoadingView), findsNothing);
        expect(find.text('Add your first video'), findsNothing);
        expect(find.text('Couldn’t open your Library'), findsOneWidget);
        expect(
          find.text(
            'Your results and originals are still on this device. Nothing was deleted.',
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Try again'));
        expect(reloads, 1);
        await tester.tap(find.text('Convert something new'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Photos & videos'));
        expect(added, [InputKind.photos]);
        semantics.dispose();
      },
    );

    testWidgets(
      'the loading skeleton does not animate when animations are off',
      (tester) async {
        surface(tester);
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: app(null),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(LibraryLoadingView), findsOneWidget);
      },
    );

    testWidgets('HomePage without a picker callback hides the media buttons', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: HomePage(onSelectTask: (_) {})),
        ),
      );
      expect(find.text('What do you want to make?'), findsOneWidget);
      expect(find.text('Photos & videos'), findsNothing);
      expect(find.text('Or add media first'), findsNothing);
      expect(find.text('Make smaller'), findsOneWidget);
    });
  });

  group('with saved jobs', () {
    late SessionFixture f;
    // List rows now request thumbnails, so every test releases that work
    // before the next one shares this session.
    void savedTest(String name, Future<void> Function(WidgetTester) body) =>
        testWidgets(name, (tester) async {
          try {
            await body(tester);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            await _stopThumbnails(tester, f.session);
          }
        });
    late int total;

    setUpAll(() async {
      f = await SessionFixture.create();
      final capabilities = await f.engine.initialize();
      Future<void> add(String name, Future<void> Function() convert) async {
        f.input.displayName = name;
        await f.session.acquire(InputKind.files);
        await convert();
      }

      await add('Beach_day.mov', () async {
        f.engine.onVideo = (input, directory, settings) => _sized(
          input,
          directory,
          JobRequest.video(settings),
          sampleVideo,
          'mp4',
          1,
        );
        await f.session.convertVideo(
          ConversionPlan.compress(
            source: f.session.source!,
            capabilities: capabilities,
            encoder: VideoEncoder.mediaCodec,
            preset: CompressionPreset.balanced,
          ),
        );
      });
      await add('Birthday.mp4', () async {
        f.engine.onVideo = (input, directory, settings) => _sized(
          input,
          directory,
          JobRequest.video(settings),
          sampleVideo,
          'mp4',
          400,
        );
        await f.session.convertVideo(
          ConversionPlan.mp4(
            source: f.session.source!,
            capabilities: capabilities,
            encoder: VideoEncoder.mediaCodec,
          ),
        );
      });
      await add('Lecture_03.mp3', () async {
        f.engine.onAudio = (input, directory, target) => _sized(
          input,
          directory,
          JobRequest.audio(target),
          _audioMedia(target),
          target.extension,
          20,
        );
        await f.session.convertAudio(
          AudioConversionPlan.create(
            source: f.session.source!,
            capabilities: capabilities,
            target: AudioTarget.mp3,
          ),
        );
      });
      await add('Ski_run.mov', () async {
        f.engine.onAudio = (_, _, _) async => throw StateError('stopped');
        await f.session.convertAudio(
          AudioConversionPlan.create(
            source: f.session.source!,
            capabilities: capabilities,
            target: AudioTarget.m4a,
          ),
        );
      });
      total = f.session.jobs.records.fold(
        0,
        (sum, job) => sum + (job.resultBytes ?? 0),
      );
    });
    tearDownAll(() => f.dispose());

    const names = [
      'Beach_day.mp4',
      'Birthday.mp4',
      'Lecture_03.mp3',
      'Ski_run.mov',
    ];

    /// Top-to-bottom order of the visible rows.
    /// Completed results whose default name would equal the original get a
    /// task suffix (see `defaultResultName`), so a row may show either form.
    Finder shownName(String name) {
      final dot = name.lastIndexOf('.');
      final stem = name.substring(0, dot), ext = name.substring(dot);
      return find.byWidgetPredicate(
        (w) =>
            w is Text &&
            (w.data == name ||
                RegExp(
                  '^${RegExp.escape(stem)}-(smaller|compressed|converted)'
                  '${RegExp.escape(ext)}\$',
                ).hasMatch(w.data ?? '')),
      );
    }

    List<String> order(WidgetTester tester) {
      final shown = [
        for (final name in names)
          if (shownName(name).evaluate().isNotEmpty) name,
      ];
      shown.sort(
        (a, b) => tester
            .getTopLeft(shownName(a).first)
            .dy
            .compareTo(tester.getTopLeft(shownName(b).first).dy),
      );
      return shown;
    }

    Future<void> search(WidgetTester tester, String text) async {
      await tester.enterText(
        find.descendant(
          of: find.byType(LibraryPage),
          matching: find.byType(EditableText),
        ),
        text,
      );
      await tester.pumpAndSettle();
    }

    savedTest(
      'the inbound banner does not leave a second status-bar gap above the header',
      (tester) async {
        surface(tester);
        Widget padded() => MediaQuery(
          data: const MediaQueryData(
            size: Size(430, 932),
            padding: EdgeInsets.only(top: 48),
          ),
          child: app(f.session),
        );
        addTearDown(() => inboundBannerVisible.value = false);
        await tester.pumpWidget(padded());
        final before = tester.getTopLeft(find.text('Library')).dy;
        inboundBannerVisible.value = true;
        await tester.pump();
        final during = tester.getTopLeft(find.text('Library')).dy;
        expect(before - during, 48);
        inboundBannerVisible.value = false;
        await tester.pump();
        expect(tester.getTopLeft(find.text('Library')).dy, before);
      },
    );

    savedTest('rows show name, size, status and an opening tap', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(f.session));
      expect(find.text('Library'), findsOneWidget);
      expect(find.text('Add your first video'), findsNothing);
      expect(order(tester), [
        'Ski_run.mov',
        'Lecture_03.mp3',
        'Birthday.mp4',
        'Beach_day.mp4',
      ]);
      expect(find.text('\u221275%'), findsOneWidget);
      expect(find.text('400 bytes'), findsOneWidget);
      expect(find.text('20 bytes'), findsOneWidget);
      expect(find.text('Failed'), findsOneWidget);
      // The redesign shows 'Review' twice: the row's own action button and
      // the attention banner's button above the list.
      expect(find.widgetWithText(FilledButton, 'Review'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Review'), findsOneWidget);
      expect(find.text('MP3'), findsOneWidget);
      expect(find.text('1:42'), findsWidgets);
      expect(find.text('4 items · $total bytes in ClipSail'), findsOneWidget);
      expect(
        find.text(
          'Results stay in this app until you delete them. Saving creates a separate external copy.',
        ),
        findsOneWidget,
      );
      for (final name in names) {
        await tester.tap(shownName(name).first);
      }
      expect(opened, [
        for (final name in names)
          _record(f, name == 'Beach_day.mp4' ? 'Beach_day.mov' : name).id,
      ]);
    });

    savedTest(
      'grid preserves filtering, opening and type placeholders without media work',
      (tester) async {
        surface(tester);
        final probes = f.engine.probeCount;
        final encodes = f.engine.videoCount + f.engine.audioCount;
        await tester.pumpWidget(app(f.session));
        await search(tester, 'birth');
        await tester.tap(find.byTooltip('Grid view'));
        await tester.pumpAndSettle();
        expect(tester.widget<LibraryRow>(find.byType(LibraryRow)).grid, isTrue);
        expect(find.byType(Image), findsNothing);
        expect(find.text('400 bytes'), findsOneWidget);
        await tester.tap(
          find.byKey(ValueKey('open-${_record(f, 'Birthday.mp4').id}')),
        );
        await _stopThumbnails(tester, f.session);
        await tester.pumpAndSettle();
        expect(opened, [_record(f, 'Birthday.mp4').id]);
        await tester.tap(find.byTooltip('List view'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<LibraryRow>(find.byType(LibraryRow)).grid,
          isFalse,
        );
        expect(order(tester), ['Birthday.mp4']);
        await _stopThumbnails(tester, f.session);
        expect(f.engine.probeCount, probes);
        expect(f.engine.videoCount + f.engine.audioCount, encodes);
      },
    );

    savedTest('grid becomes one readable column at 200 percent text', (
      tester,
    ) async {
      surface(tester, size: const Size(320, 640), text: 2);
      await tester.pumpWidget(app(f.session));
      await search(tester, 'birth');
      await tester.tap(find.byTooltip('Grid view'));
      await tester.pumpAndSettle();
      final row = find.byType(LibraryRow);
      await tester.scrollUntilVisible(
        row,
        100,
        scrollable: find
            .byWidgetPredicate(
              (widget) => widget is Scrollable && widget.axis == Axis.vertical,
            )
            .first,
      );
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      expect(tester.widget<LibraryRow>(row).grid, isTrue);
      expect(tester.getSize(row).width, 288);
      await _stopThumbnails(tester, f.session);
      expect(tester.takeException(), isNull);
    });

    savedTest(
      'grid keeps missing/deleted states and protected management actions',
      (tester) async {
        surface(tester, size: const Size(320, 640), text: 2);
        var opens = 0;
        final base = _record(f, 'Birthday.mp4');
        Widget row(JobRecord job) => MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: LibraryRow(
                job: job,
                name: 'A long result name',
                grid: true,
                disabled: false,
                onOpen: () => opens++,
                onAction: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpWidget(
          row(
            base.update(
              state: JobState.failed,
              error: MediaError.validationFailed,
            ),
          ),
        );
        final semantics = tester.ensureSemantics();
        expect(
          find.bySemanticsLabel(RegExp('missing or changed')),
          findsOneWidget,
        );
        semantics.dispose();
        await tester.scrollUntilVisible(
          find.byKey(ValueKey('manage-${base.id}')),
          180,
        );
        await tester.tap(find.byKey(ValueKey('manage-${base.id}')));
        await tester.pumpAndSettle();
        expect(find.text('Delete app-owned result'), findsOneWidget);
        await tester.pumpWidget(row(base.update(state: JobState.deleted)));
        final deletedSemantics = tester.ensureSemantics();
        expect(
          find.bySemanticsLabel(RegExp('cannot be opened or restarted')),
          findsOneWidget,
        );
        deletedSemantics.dispose();
        expect(
          tester.widget<InkWell>(find.byKey(ValueKey('open-${base.id}'))).onTap,
          isNull,
        );
        expect(opens, 0);
        await _stopThumbnails(tester, f.session);
        expect(tester.takeException(), isNull);
      },
    );

    savedTest(
      'iOS large title Select enters in-place selection and respects operation ownership',
      (tester) async {
        surface(tester);
        await tester.pumpWidget(app(f.session, platform: TargetPlatform.iOS));
        expect(find.byType(CupertinoSliverNavigationBar), findsOneWidget);
        final semantics = tester.ensureSemantics();
        final select = find.byKey(const ValueKey('library-select-results'));
        expect(
          tester
              .getSemantics(select)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isTrue,
        );
        final release = Completer<void>();
        final busy = f.session.withAppTools(() => release.future);
        await tester.pump();
        expect(
          tester
              .widget<CupertinoButton>(
                find.widgetWithText(CupertinoButton, 'Select'),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .getSemantics(select)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isFalse,
        );
        release.complete();
        await tester.runAsync(() => busy);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Select'));
        await tester.pumpAndSettle();
        // Selection happens in the Library list itself, with no new page.
        expect(find.byType(BatchResultsPage), findsNothing);
        // The large title and its collapsed copy both show the count.
        expect(find.text('0 selected'), findsWidgets);
        expect(find.text('Select all'), findsOneWidget);
        final save = find.byKey(const ValueKey('library-selection-save'));
        expect(tester.widget<TextButton>(save).onPressed, isNull);
        await tester.tap(find.text('Select all'));
        await tester.pumpAndSettle();
        expect(find.text('Deselect all'), findsOneWidget);
        expect(find.text('0 selected'), findsNothing);
        expect(tester.widget<TextButton>(save).onPressed, isNotNull);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(save, findsNothing);
        expect(find.text('Select'), findsOneWidget);
        await _stopThumbnails(tester, f.session);
        expect(f.session.isBusy, isFalse);
        semantics.dispose();
      },
    );

    savedTest('search matches names and job labels without case', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(f.session));
      await search(tester, 'LEC');
      expect(order(tester), ['Lecture_03.mp3']);
      expect(find.text('1 of 4 items · 20 bytes'), findsOneWidget);
      await search(tester, 'audio conversion');
      expect(order(tester), ['Ski_run.mov', 'Lecture_03.mp3']);
      await search(tester, 'nothing like this');
      expect(find.text('No matching items'), findsOneWidget);
      expect(order(tester), isEmpty);
      await tester.tap(find.text('Clear filters'));
      await tester.pumpAndSettle();
      expect(order(tester), hasLength(4));
      expect(find.text('No matching items'), findsNothing);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).first)
            .controller
            .text,
        isEmpty,
      );
    });

    savedTest('search also matches the original file name and the format', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(f.session));
      // Beach_day.mov is shown as Beach_day.mp4; Ski_run.mov is a failed job.
      await search(tester, '.mov');
      expect(order(tester), ['Ski_run.mov', 'Beach_day.mp4']);
      await search(tester, '  M4A ');
      expect(order(tester), ['Ski_run.mov']);
      await search(tester, 'mp3');
      expect(order(tester), ['Lecture_03.mp3']);
      await search(tester, 'wav');
      expect(order(tester), isEmpty);
      expect(find.text('No matching items'), findsOneWidget);
      expect(find.text('Search all types'), findsNothing);
    });

    savedTest('a type filter that hides matches offers Search all types', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(f.session));
      await tester.tap(find.widgetWithText(ChoiceChip, 'Video'));
      await tester.pumpAndSettle();
      await search(tester, 'mp3');
      expect(order(tester), isEmpty);
      expect(find.text('No matches in Video'), findsOneWidget);
      expect(find.text('Other types have results for “mp3”.'), findsOneWidget);
      expect(find.text('Clear filters'), findsNothing);
      await tester.tap(find.text('Search all types'));
      await tester.pumpAndSettle();
      expect(order(tester), ['Lecture_03.mp3']);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).first)
            .controller
            .text,
        'mp3',
      );
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'All'))
            .selected,
        isTrue,
      );
      // No match anywhere keeps the plain state, even under a filter.
      await tester.tap(find.widgetWithText(ChoiceChip, 'Audio'));
      await tester.pumpAndSettle();
      await search(tester, 'zzz');
      expect(find.text('No matching items'), findsOneWidget);
      expect(find.text('Clear filters'), findsOneWidget);
      await tester.tap(find.text('Clear filters'));
      await tester.pumpAndSettle();
    });

    savedTest('filter chips are single select and count attention', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(f.session));
      Future<void> chip(String label) async {
        await tester.tap(find.widgetWithText(ChoiceChip, label));
        await tester.pumpAndSettle();
      }

      await chip('Audio');
      expect(order(tester), ['Ski_run.mov', 'Lecture_03.mp3']);
      await chip('Video');
      expect(order(tester), ['Birthday.mp4', 'Beach_day.mp4']);
      expect(find.widgetWithText(ChoiceChip, 'Needs attention'), findsNothing);
      expect(find.text('1 need your attention'), findsOneWidget);
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      expect(order(tester), ['Ski_run.mov']);
      expect(find.text('Showing items that need attention'), findsOneWidget);
      expect(
        tester
            .widgetList<ChoiceChip>(find.byType(ChoiceChip))
            .where((chip) => chip.selected),
        isEmpty,
      );
      await tester.tap(find.text('Show all'));
      await tester.pumpAndSettle();
      expect(order(tester), hasLength(4));
      await chip('Video');
      await chip('All');
      expect(order(tester), hasLength(4));
      await chip('Video');
      await search(tester, 'zzz');
      await tester.tap(find.text('Clear filters'));
      await tester.pumpAndSettle();
      expect(order(tester), hasLength(4));
    });

    savedTest('sort menu names the current order and reorders rows', (
      tester,
    ) async {
      surface(tester);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(app(f.session));
      String sortValue() => tester
          .getSemantics(find.byTooltip('Sort by'))
          .getSemanticsData()
          .value;
      Future<void> sort(String label) async {
        await tester.tap(find.byTooltip('Sort by'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(CheckedPopupMenuItem<LibrarySort>, label),
        );
        await tester.pumpAndSettle();
        expect(sortValue(), label);
      }

      expect(sortValue(), 'Newest');
      expect(find.text('Newest'), findsNothing);
      await sort('Oldest');
      expect(order(tester), [
        'Beach_day.mp4',
        'Birthday.mp4',
        'Lecture_03.mp3',
        'Ski_run.mov',
      ]);
      await sort('Largest');
      expect(order(tester), [
        'Birthday.mp4',
        'Lecture_03.mp3',
        'Beach_day.mp4',
        'Ski_run.mov',
      ]);
      await sort('Smallest');
      expect(order(tester), [
        'Beach_day.mp4',
        'Lecture_03.mp3',
        'Birthday.mp4',
        'Ski_run.mov',
      ]);
      await sort('Name');
      expect(order(tester), names);
      await sort('Newest');
      expect(order(tester), [
        'Ski_run.mov',
        'Lecture_03.mp3',
        'Birthday.mp4',
        'Beach_day.mp4',
      ]);
      semantics.dispose();
    });

    savedTest('day headers group Newest and Oldest only', (tester) async {
      surface(tester);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(app(f.session));
      Future<void> sort(String label) async {
        await tester.tap(find.byTooltip('Sort by'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(CheckedPopupMenuItem<LibrarySort>, label),
        );
        await tester.pumpAndSettle();
      }

      expect(find.text('Today'), findsOneWidget);
      expect(
        tester.getSemantics(find.text('Today')).flagsCollection.isHeader,
        isTrue,
      );
      await sort('Oldest');
      expect(find.text('Today'), findsOneWidget);
      await sort('Name');
      expect(find.text('Today'), findsNothing);
      await sort('Largest');
      expect(find.text('Today'), findsNothing);
      expect(order(tester), hasLength(4));
      await sort('Newest');
      expect(find.text('Today'), findsOneWidget);
      semantics.dispose();
    });

    test('ordering puts jobs without a size last in both directions', () {
      final records = f.session.jobs.records.toList();
      String name(JobRecord job) => f.session.inputDisplayName(job)!;
      for (final sort in [LibrarySort.largest, LibrarySort.smallest]) {
        final sorted = [...records]..sort(comparatorFor(sort, name));
        expect(name(sorted.last), 'Ski_run.mov');
      }
      expect(needsAttention(_record(f, 'Ski_run.mov')), isTrue);
      expect(needsAttention(_record(f, 'Birthday.mp4')), isFalse);
    });

    savedTest('Add media opens a chooser and returns the picked source', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(f.session));
      expect(find.byType(FloatingActionButton), findsOneWidget);
      await tester.tap(find.text('Add media'));
      await _settle(tester, find.text('Files'));
      expect(find.text('Photos & videos'), findsOneWidget);
      expect(find.text('Files'), findsOneWidget);
      await tester.tap(find.text('Photos & videos'));
      await tester.pumpAndSettle();
      expect(added, [InputKind.photos]);
      await tester.tap(find.text('Add media'));
      await _settle(tester, find.text('Files'));
      await tester.tap(find.text('Files'));
      await tester.pumpAndSettle();
      expect(added, [InputKind.photos, InputKind.files]);
      await tester.tap(find.text('Add media'));
      await _settle(tester, find.text('Files'));
      await tester.tapAt(const Offset(215, 20));
      await tester.pumpAndSettle();
      expect(find.text('Photos & videos'), findsNothing);
      expect(added, hasLength(2));
    });

    savedTest('the floating button never covers the last row', (tester) async {
      surface(tester, size: const Size(320, 640), text: 2);
      await tester.pumpWidget(app(f.session));
      final note = find.text(
        'Results stay in this app until you delete them. Saving creates a separate external copy.',
      );
      await tester.scrollUntilVisible(
        note,
        300,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(note).bottom,
        lessThanOrEqualTo(
          tester.getRect(find.byType(FloatingActionButton)).top,
        ),
      );
    });

    savedTest(
      'iOS uses a search field, segments, sheets and an app bar action',
      (tester) async {
        surface(tester);
        await tester.pumpWidget(app(f.session, platform: TargetPlatform.iOS));
        expect(find.byType(FloatingActionButton), findsNothing);
        expect(find.byType(TextField), findsNothing);
        expect(find.byType(CupertinoTextField), findsOneWidget);
        expect(
          find.byType(CupertinoSlidingSegmentedControl<LibraryFilter>),
          findsOneWidget,
        );
        // Search.
        await tester.enterText(find.byType(CupertinoTextField), 'birth');
        await tester.pumpAndSettle();
        expect(order(tester), ['Birthday.mp4']);
        await tester.enterText(find.byType(CupertinoTextField), '');
        await tester.pumpAndSettle();
        // Segments.
        await tester.tap(find.text('Audio'));
        await tester.pumpAndSettle();
        expect(order(tester), ['Ski_run.mov', 'Lecture_03.mp3']);
        await tester.tap(find.text('Video'));
        await tester.pumpAndSettle();
        expect(order(tester), ['Birthday.mp4', 'Beach_day.mp4']);
        await tester.tap(find.text('Review'));
        await tester.pumpAndSettle();
        expect(order(tester), ['Ski_run.mov']);
        await tester.tap(find.text('Show all'));
        await tester.pumpAndSettle();
        expect(order(tester), hasLength(4));
        await tester.tap(find.text('All'));
        await tester.pumpAndSettle();
        // Sort action sheet.
        await tester.tap(find.byTooltip('Sort by'));
        await tester.pumpAndSettle();
        expect(find.byType(CupertinoActionSheet), findsOneWidget);
        await tester.tap(find.text('Oldest'));
        await tester.pumpAndSettle();
        expect(order(tester).first, 'Beach_day.mp4');
        // Add media action sheet.
        await tester.tap(find.byTooltip('Add media'));
        await _settle(tester, find.text('Files'));
        expect(find.text('Photos & videos'), findsOneWidget);
        expect(find.text('Files'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(added, isEmpty);
        await tester.tap(find.byTooltip('Add media'));
        await _settle(tester, find.text('Files'));
        await tester.tap(find.text('Files'));
        await tester.pumpAndSettle();
        expect(added, [InputKind.files]);
        await tester.tap(find.byTooltip('Add media'));
        await _settle(tester, find.text('Files'));
        await tester.tap(find.text('Photos & videos'));
        await tester.pumpAndSettle();
        expect(added, [InputKind.files, InputKind.photos]);
        // Opening a job.
        await tester.tap(find.text('Ski_run.mov'));
        await _settle(tester);
        expect(opened, [_record(f, 'Ski_run.mov').id]);
      },
    );

    savedTest('iOS confirmation is an adaptive dialog that stays reachable', (
      tester,
    ) async {
      surface(tester, size: const Size(320, 640), text: 2);
      await tester.pumpWidget(app(f.session, platform: TargetPlatform.iOS));
      final id = _record(f, 'Birthday.mp4').id;
      final manage = find.byKey(ValueKey('manage-$id'));
      await tester.scrollUntilVisible(
        manage,
        200,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(manage);
      await _settle(tester, find.text('Delete app-owned result'));
      await tester.tap(find.text('Delete app-owned result'));
      for (
        var i = 0;
        i < 300 && find.byType(CupertinoAlertDialog).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(find.byType(CupertinoAlertDialog), findsOneWidget);
      expect(find.text('Delete app-owned result?'), findsOneWidget);
      // At large text the framework action drops its tap semantics; screen
      // reader users must still be able to choose either action.
      final semantics = tester.ensureSemantics();
      await tester.pumpAndSettle();
      for (final label in ['Keep result', 'Delete app result']) {
        final data = tester.getSemantics(find.text(label)).getSemanticsData();
        expect(data.flagsCollection.isButton, isTrue, reason: label);
        expect(data.hasAction(SemanticsAction.tap), isTrue, reason: label);
      }
      semantics.dispose();
      await tester.tap(find.text('Keep result'));
      await tester.pumpAndSettle();
      expect(find.byType(CupertinoAlertDialog), findsNothing);
      expect(f.session.jobs.records, hasLength(4));
      expect(tester.takeException(), isNull);
    });

    // Last: sharing writes an export journal on the shared fixture. Later
    // delete reviews then list that folder, and a dart:io directory stream
    // does not finish under the widget tester's fake clock, so a delete
    // test after this one would leave the session busy.
    savedTest('Share in the row menu uses the result share path', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(f.session));
      final before = f.platform.shareCount;
      final birthday = _record(f, 'Birthday.mp4');
      // A failed job has no result to share.
      final failed = _record(f, 'Ski_run.mov');
      await tester.tap(find.byKey(ValueKey('manage-${failed.id}')));
      await tester.pumpAndSettle();
      expect(find.text('Share'), findsNothing);
      await tester.tapAt(const Offset(1, 1));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('manage-${birthday.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Share'));
      await _settle(tester, find.text('Share sheet closed.'));
      expect(f.platform.shareCount, before + 1);
      expect(find.text('Share sheet closed.'), findsOneWidget);
    });
  });

  group('running conversion', () {
    late SessionFixture f;
    late EngineInfo capabilities;
    setUp(() async {
      f = await SessionFixture.create();
      f.input.displayName = 'Clip.mov';
      await f.session.acquire(InputKind.files);
      capabilities = await f.engine.initialize();
    });
    tearDown(() => f.dispose());

    // Completers must be created inside runAsync: one made in the fake-async
    // test zone queues its listeners on the fake microtask queue.
    testWidgets('the banner names the work and reopens the current job', (
      tester,
    ) async {
      surface(tester);
      late Completer<void> entered, release;
      late Future<void> running;
      await tester.runAsync(() async {
        entered = Completer<void>();
        release = Completer<void>();
        f.engine.onAudio = (input, directory, target) async {
          entered.complete();
          await release.future;
          return _sized(
            input,
            directory,
            JobRequest.audio(target),
            _audioMedia(target),
            target.extension,
            4,
          );
        };
        running = f.session.convertAudio(
          AudioConversionPlan.create(
            source: f.session.source!,
            capabilities: capabilities,
            target: AudioTarget.mp3,
          ),
        );
        await entered.future;
      });
      await tester.pumpWidget(app(f.session));
      await tester.pump();
      expect(find.text('Extracting audio from Clip.mov'), findsOneWidget);
      expect(find.text('View progress'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('active-job')));
      expect(opened, [null]);
      release.complete();
      await tester.runAsync(() => running);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('video work is named by what it does', (tester) async {
      surface(tester);
      late Completer<void> entered, release;
      late Future<void> running;
      await tester.runAsync(() async {
        entered = Completer<void>();
        release = Completer<void>();
        f.engine.onVideo = (input, directory, settings) async {
          entered.complete();
          await release.future;
          return _sized(
            input,
            directory,
            JobRequest.video(settings),
            sampleVideo,
            'mp4',
            4,
          );
        };
        running = f.session.convertVideo(
          ConversionPlan.compress(
            source: f.session.source!,
            capabilities: capabilities,
            encoder: VideoEncoder.mediaCodec,
            preset: CompressionPreset.smaller,
          ),
        );
        await entered.future;
      });
      await tester.pumpWidget(app(f.session));
      await tester.pump();
      expect(find.text('Making Clip.mov smaller'), findsOneWidget);
      expect(find.textContaining('% · View progress'), findsOneWidget);
      release.complete();
      await tester.runAsync(() => running);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('filter controls', () {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      for (final width in [320.0, 360.0]) {
        for (final text in [1.15, 1.3]) {
          testWidgets('fit without clipping: $platform ${width}dp x$text', (
            tester,
          ) async {
            surface(tester, size: Size(width, 640), text: text);
            await tester.pumpWidget(
              MaterialApp(
                theme: AppTheme.forBrightness(Brightness.light)
                    .copyWith(platform: platform),
                home: Scaffold(
                  body: Padding(
                    padding: const EdgeInsets.all(16),
                    child: LibraryFilters(
                      filter: LibraryFilter.audio,
                      onChanged: (_) {},
                      trailing: [
                        LibrarySortMenu(
                          sort: LibrarySort.values.first,
                          onChanged: (_) {},
                        ),
                        LibraryLayoutToggle(
                          layout: LibraryLayout.list,
                          onChanged: (_) {},
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
            expect(tester.takeException(), isNull);
            final screen = Offset.zero & Size(width, 640);
            for (final label in ['All', 'Video', 'Audio']) {
              final rect = tester.getRect(find.text(label));
              expect(screen.contains(rect.topLeft), isTrue, reason: label);
              expect(screen.contains(rect.bottomRight), isTrue, reason: label);
            }
            final audio = tester.getRect(find.text('Audio'));
            for (final tip in ['Sort by', 'Grid view']) {
              final button = tester.getRect(find.byTooltip(tip));
              expect(
                button.overlaps(audio),
                isFalse,
                reason: '$tip overlaps Audio',
              );
              expect(button.right, lessThanOrEqualTo(width));
            }
          });
        }
      }
    }

    testWidgets('iOS selected label has at least 7:1 contrast', (tester) async {
      for (final brightness in Brightness.values) {
        final scheme = AppTheme.forBrightness(brightness).colorScheme;
        double lum(Color c) => c.computeLuminance();
        final hi = lum(scheme.onPrimary), lo = lum(scheme.primary);
        final ratio =
            (hi > lo ? hi + .05 : lo + .05) / (hi > lo ? lo + .05 : hi + .05);
        expect(ratio, greaterThanOrEqualTo(7), reason: '$brightness');
      }
    });
  });

  group('accessibility', () {
    late SessionFixture empty, saved;

    setUpAll(() async {
      empty = await SessionFixture.create();
      saved = await SessionFixture.create();
      final capabilities = await saved.engine.initialize();
      saved.input.displayName = 'A_rather_long_holiday_clip_name_2026.mov';
      await saved.session.acquire(InputKind.files);
      await saved.session.convertVideo(
        ConversionPlan.mp4(
          source: saved.session.source!,
          capabilities: capabilities,
          encoder: VideoEncoder.mediaCodec,
        ),
      );
      saved.engine.onAudio = (_, _, _) async => throw StateError('stopped');
      saved.input.displayName = 'Interview.m4a';
      await saved.session.acquire(InputKind.files);
      await saved.session.convertAudio(
        AudioConversionPlan.create(
          source: saved.session.source!,
          capabilities: capabilities,
          target: AudioTarget.m4a,
        ),
      );
    });
    tearDownAll(() async {
      await empty.dispose();
      await saved.dispose();
    });

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      for (final brightness in Brightness.values) {
        for (final small in [true, false]) {
          testWidgets(
            'first run and Library: $platform $brightness ${small ? '320x640 at 200%' : '430x932'}',
            (tester) async {
              surface(
                tester,
                size: small ? const Size(320, 640) : const Size(430, 932),
                text: small ? 2 : 1,
              );
              final handle = tester.ensureSemantics();
              try {
                Future<void> audit(String page, {Finder? within}) async {
                  for (var viewport = 0; viewport < 60; viewport++) {
                    expect(tester.takeException(), isNull, reason: page);
                    await expectLater(
                      tester,
                      meetsGuideline(labeledTapTargetGuideline),
                      reason: page,
                    );
                    await expectLater(
                      tester,
                      meetsGuideline(
                        platform == TargetPlatform.android
                            ? androidTapTargetGuideline
                            : iOSTapTargetGuideline,
                      ),
                      reason: page,
                    );
                    await expectLater(
                      tester,
                      meetsGuideline(textContrastGuideline),
                      reason: page,
                    );
                    // A modal sheet blocks the page behind it, so scroll only
                    // inside the sheet while one is open.
                    final scroll = within == null
                        ? find.byType(Scrollable)
                        : find.descendant(
                            of: within,
                            matching: find.byType(Scrollable),
                          );
                    if (scroll.evaluate().isEmpty) return;
                    final position = tester
                        .state<ScrollableState>(scroll.first)
                        .position;
                    if (position.extentAfter < 1) return;
                    await tester.drag(
                      scroll.first,
                      Offset(0, -position.viewportDimension * .7),
                    );
                    await tester.pumpAndSettle();
                  }
                  fail('Could not traverse all of $page');
                }

                Future<void> mount(
                  ConverterSession? session, {
                  bool failed = false,
                }) async {
                  await tester.pumpWidget(
                    KeyedSubtree(
                      key: UniqueKey(),
                      child: app(
                        session,
                        failed: failed,
                        platform: platform,
                        brightness: brightness,
                      ),
                    ),
                  );
                  await tester.pumpAndSettle();
                }

                await mount(empty.session);
                await audit('First run');
                await mount(null, failed: true);
                await audit('First run, saved jobs failed to load');
                await mount(saved.session);
                await audit('Library');
                // A search with no match and the chooser sheet. The audit left
                // the list at its end, so return to the search field first.
                Future<void> toTop() async {
                  tester
                      .state<ScrollableState>(find.byType(Scrollable).first)
                      .position
                      .jumpTo(0);
                  await tester.pumpAndSettle();
                }

                await toTop();
                final field = platform == TargetPlatform.android
                    ? find.byType(EditableText)
                    : find.byType(CupertinoTextField);
                await tester.enterText(field.first, 'zzz');
                await tester.pumpAndSettle();
                await audit('Library with no matching items');
                await toTop();
                await tester.enterText(field.first, '');
                await tester.pumpAndSettle();
                await toTop();
                await tester.tap(
                  platform == TargetPlatform.android
                      ? find.text('Add media')
                      : find.byTooltip('Add media'),
                );
                await _settle(tester, find.text('Files'));
                await audit(
                  'Add media chooser',
                  within: platform == TargetPlatform.android
                      ? find.byType(BottomSheet)
                      : find.byType(CupertinoActionSheet),
                );
              } finally {
                await tester.pumpWidget(const SizedBox());
                await _stopThumbnails(tester, saved.session);
                handle.dispose();
              }
            },
          );
        }
      }
    }
  });
}
