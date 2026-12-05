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
import 'package:video_converter/features/library/library_model.dart';
import 'package:video_converter/features/library/library_page.dart';
import 'package:video_converter/features/library/library_row.dart';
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

    testWidgets('offers Photos & videos, Browse files and the three tasks in order', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(f.session));
      expect(find.text('Library'), findsOneWidget);
      expect(find.text('Add your first video'), findsOneWidget);
      expect(
        find.text(
          'Pick a video or audio file up to 500 MB and 10 minutes. Then choose what to make.',
        ),
        findsOneWidget,
      );
      expect(find.text('Or start with what you need'), findsOneWidget);
      expect(
        find.text('Processed on this phone. Nothing is uploaded.'),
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
    });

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

    testWidgets('loading and failed states keep the tasks usable', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(null));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('Reload saved jobs'), findsNothing);
      await tester.tap(find.text('Convert to MP4'));
      expect(selected, [ConversionTask.video]);
      await tester.pumpWidget(app(null, failed: true));
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(
        find.text('Saved jobs could not be loaded. Your files were retained.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Reload saved jobs'));
      expect(reloads, 1);
      await tester.tap(find.text('Extract audio'));
      await tester.tap(find.text('Photos & videos'));
      expect(selected, [ConversionTask.video, ConversionTask.audio]);
      expect(added, [InputKind.photos]);
    });

    testWidgets('HomePage without a picker callback hides the media buttons', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: HomePage(onSelectTask: (_) {})),
        ),
      );
      expect(find.text('Add your first video'), findsOneWidget);
      expect(find.text('Photos & videos'), findsNothing);
      expect(find.text('Make smaller'), findsOneWidget);
    });
  });

  group('with saved jobs', () {
    late SessionFixture f;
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
    List<String> order(WidgetTester tester) {
      final shown = [
        for (final name in names)
          if (find.text(name).evaluate().isNotEmpty) name,
      ];
      shown.sort(
        (a, b) => tester
            .getTopLeft(find.text(a))
            .dy
            .compareTo(tester.getTopLeft(find.text(b)).dy),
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

    testWidgets('rows show name, size, status and an opening tap', (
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
      expect(find.text('1 bytes · 75% smaller'), findsOneWidget);
      expect(find.text('400 bytes · converted'), findsOneWidget);
      expect(find.text('20 bytes · audio'), findsOneWidget);
      expect(
        find.textContaining('Needs attention · tap to review'),
        findsOneWidget,
      );
      expect(find.textContaining('MP3 · 01:42 · '), findsOneWidget);
      expect(find.text('4 items · $total bytes in ClipSail'), findsOneWidget);
      expect(
        find.text(
          'Results stay in this app until you delete them. Saving creates a separate external copy.',
        ),
        findsOneWidget,
      );
      for (final name in names) {
        await tester.tap(find.text(name));
      }
      expect(opened, [
        for (final name in names)
          _record(f, name == 'Beach_day.mp4' ? 'Beach_day.mov' : name).id,
      ]);
    });

    testWidgets(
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
        expect(find.text('400 bytes · converted'), findsOneWidget);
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

    testWidgets('grid becomes one readable column at 200 percent text', (
      tester,
    ) async {
      surface(tester, size: const Size(320, 640), text: 2);
      await tester.pumpWidget(app(f.session));
      await search(tester, 'birth');
      await tester.scrollUntilVisible(
        find.byTooltip('Grid view'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byTooltip('Grid view'));
      await tester.pumpAndSettle();
      final row = find.byType(LibraryRow);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      expect(tester.widget<LibraryRow>(row).grid, isTrue);
      expect(tester.getSize(row).width, 288);
      await _stopThumbnails(tester, f.session);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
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
        expect(find.textContaining('missing or changed'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.byKey(ValueKey('manage-${base.id}')),
          180,
        );
        await tester.tap(find.byKey(ValueKey('manage-${base.id}')));
        await tester.pumpAndSettle();
        expect(find.text('Delete app-owned result'), findsOneWidget);
        await tester.pumpWidget(row(base.update(state: JobState.deleted)));
        expect(
          find.textContaining('cannot be opened or restarted'),
          findsOneWidget,
        );
        expect(
          tester.widget<InkWell>(find.byKey(ValueKey('open-${base.id}'))).onTap,
          isNull,
        );
        expect(opens, 0);
        await _stopThumbnails(tester, f.session);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'iOS large title Select reuses verified results and respects operation ownership',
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
        await tester.pump();
        for (var i = 0; i < 1000 && f.session.isBusy; i++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(find.byType(BatchResultsPage), findsOneWidget);
        expect(f.session.isBusy, isFalse);
        semantics.dispose();
      },
    );

    testWidgets('search matches names and job labels without case', (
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

    testWidgets('filter chips are single select and count attention', (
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
      await chip('Needs attention · 1');
      expect(order(tester), ['Ski_run.mov']);
      expect(
        tester
            .widgetList<ChoiceChip>(find.byType(ChoiceChip))
            .where((chip) => chip.selected),
        hasLength(1),
      );
      await chip('Needs attention · 1');
      expect(order(tester), ['Ski_run.mov']);
      await chip('All');
      expect(order(tester), hasLength(4));
      await chip('Video');
      await search(tester, 'zzz');
      await tester.tap(find.text('Clear filters'));
      await tester.pumpAndSettle();
      expect(order(tester), hasLength(4));
    });

    testWidgets('sort menu names the current order and reorders rows', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(f.session));
      Future<void> sort(String label) async {
        await tester.tap(find.byTooltip('Sort by'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(CheckedPopupMenuItem<LibrarySort>, label),
        );
        await tester.pumpAndSettle();
        expect(find.text(label), findsOneWidget);
      }

      expect(find.text('Newest'), findsOneWidget);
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

    testWidgets('Add media opens a chooser and returns the picked source', (
      tester,
    ) async {
      surface(tester);
      await tester.pumpWidget(app(f.session));
      expect(find.byType(FloatingActionButton), findsOneWidget);
      await tester.tap(find.text('Add media'));
      await tester.pumpAndSettle();
      expect(find.text('Photos & videos'), findsOneWidget);
      expect(find.text('Files'), findsOneWidget);
      await tester.tap(find.text('Photos & videos'));
      await tester.pumpAndSettle();
      expect(added, [InputKind.photos]);
      await tester.tap(find.text('Add media'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Files'));
      await tester.pumpAndSettle();
      expect(added, [InputKind.photos, InputKind.files]);
      await tester.tap(find.text('Add media'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(215, 20));
      await tester.pumpAndSettle();
      expect(find.text('Photos & videos'), findsNothing);
      expect(added, hasLength(2));
    });

    testWidgets('the floating button never covers the last row', (
      tester,
    ) async {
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

    testWidgets(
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
        await tester.tap(find.text('Needs attention · 1'));
        await tester.pumpAndSettle();
        expect(order(tester), ['Ski_run.mov']);
        await tester.tap(find.text('Needs attention · 1'));
        await tester.pumpAndSettle();
        expect(order(tester), hasLength(4));
        await tester.tap(find.text('All'));
        await tester.pumpAndSettle();
        // Sort action sheet.
        await tester.tap(find.text('Newest'));
        await tester.pumpAndSettle();
        expect(find.byType(CupertinoActionSheet), findsOneWidget);
        await tester.tap(find.text('Oldest'));
        await tester.pumpAndSettle();
        expect(order(tester).first, 'Beach_day.mp4');
        expect(find.text('Oldest'), findsOneWidget);
        // Add media action sheet.
        await tester.tap(find.byTooltip('Add media'));
        await tester.pumpAndSettle();
        expect(find.text('Photos & videos'), findsOneWidget);
        expect(find.text('Files'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(added, isEmpty);
        await tester.tap(find.byTooltip('Add media'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Files'));
        await tester.pumpAndSettle();
        expect(added, [InputKind.files]);
        await tester.tap(find.byTooltip('Add media'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Photos & videos'));
        await tester.pumpAndSettle();
        expect(added, [InputKind.files, InputKind.photos]);
        // Opening a job.
        await tester.tap(find.text('Ski_run.mov'));
        expect(opened, [_record(f, 'Ski_run.mov').id]);
      },
    );

    testWidgets('iOS confirmation is an adaptive dialog that stays reachable', (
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
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from Library'));
      await tester.pumpAndSettle();
      expect(find.byType(CupertinoAlertDialog), findsOneWidget);
      expect(find.text('Remove entry from Library?'), findsOneWidget);
      // At large text the framework action drops its tap semantics; screen
      // reader users must still be able to choose either action.
      final semantics = tester.ensureSemantics();
      for (final label in ['Keep entry', 'Remove entry']) {
        final data = tester.getSemantics(find.text(label)).getSemanticsData();
        expect(data.flagsCollection.isButton, isTrue, reason: label);
        expect(data.hasAction(SemanticsAction.tap), isTrue, reason: label);
      }
      semantics.dispose();
      await tester.tap(find.text('Keep entry'));
      await tester.pumpAndSettle();
      expect(find.byType(CupertinoAlertDialog), findsNothing);
      expect(f.session.jobs.records, hasLength(4));
      expect(tester.takeException(), isNull);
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
                await tester.pumpAndSettle();
                await audit(
                  'Add media chooser',
                  within: platform == TargetPlatform.android
                      ? find.byType(BottomSheet)
                      : find.byType(CupertinoActionSheet),
                );
              } finally {
                await tester.pumpWidget(const SizedBox());
                handle.dispose();
              }
            },
          );
        }
      }
    }
  });
}
