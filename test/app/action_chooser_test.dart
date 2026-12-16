import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/app_theme.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/choice_list.dart';
import 'package:video_converter/features/configure/source_summary_card.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/import/action_chooser.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/features/configure/setup_section.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';
import '../support/accessibility_guidelines.dart';
import '../support/media_setup_fixture.dart';

const _audioOnly = MediaInfo(
  format: 'mp3',
  duration: Duration(seconds: 90),
  streams: [MediaStreamInfo(type: 'audio', codec: 'mp3')],
);

const _silentVideo = MediaInfo(
  format: 'mov',
  duration: Duration(seconds: 3),
  streams: [
    MediaStreamInfo(
      type: 'video',
      codec: 'h264',
      width: 1920,
      height: 1080,
      frameRate: 30,
      pixelFormat: 'yuv420p',
    ),
  ],
);

/// A row estimate: video rows show a lower bound ("From 1.7 MB"), audio "≈".
final _estimateText = RegExp(r'^(≈|From) ');

void main() {
  late SessionFixture f;
  setUp(() async {
    f = await SessionFixture.create();
    f.input.displayName = 'Beach_day.mov';
  });
  tearDown(() => f.dispose());

  Future<void> verify(WidgetTester tester, [MediaInfo? media]) async {
    if (media != null) f.engine.onProbe = (_) async => media;
    await tester.runAsync(() => f.session.acquire(InputKind.files));
  }

  Widget mediaFirst({InputKind? startWith}) => MaterialApp(
    home: SourcePage(loadSession: () async => f.session, startWith: startWith),
  );

  Finder option(ConversionTask task) => find.byKey(ValueKey(task));

  Future<void> tapOption(WidgetTester tester, ConversionTask task) async {
    final row = option(task);
    // Default top alignment can leave a previously scrolled row under AppBar.
    await Scrollable.ensureVisible(tester.element(row), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(row.hitTestable(), findsOneWidget);
    await tester.tap(row);
  }

  group('action chooser', () {
    testWidgets(
      'a verified video offers three outcomes and a free edit shortcut',
      (tester) async {
        await verify(tester);
        await tester.pumpWidget(mediaFirst());
        await tester.pumpAndSettle();
        expect(find.text('Choose an action'), findsOneWidget);
        expect(find.text(breakableName('Beach_day.mov')), findsOneWidget);
        expect(find.textContaining('1:42 · Video · 1080p'), findsOneWidget);
        expect(find.text('Original untouched'), findsOneWidget);
        expect(find.text('What do you want to make?'), findsOneWidget);
        var previous = -1.0;
        for (final task in ConversionTask.values) {
          expect(option(task), findsOneWidget);
          expect(
            find.descendant(of: option(task), matching: find.text(task.label)),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: option(task),
              matching: find.text(task.description),
            ),
            findsOneWidget,
          );
          // Estimates reuse the setup plans, so every option that opens has one.
          expect(
            find.descendant(
              of: option(task),
              matching: find.textContaining(_estimateText),
            ),
            findsOneWidget,
          );
          final top = tester.getTopLeft(option(task)).dy;
          expect(top, greaterThan(previous));
          previous = top;
        }
        expect(find.text('Needs a video file'), findsNothing);
        expect(find.text('This file has no sound'), findsNothing);
        expect(find.text('Trim, rotate or mute'), findsOneWidget);
        expect(
          find.textContaining('standard quality settings'),
          findsOneWidget,
        );
        // Task-first confirmation and deferred paid shortcuts stay absent.
        expect(find.text('Continue'), findsNothing);
        for (final hidden in [
          'Use a saved preset',
          'Add more files',
          'Choose your file.',
        ]) {
          expect(find.text(hidden), findsNothing);
        }
        // The repeated picker stack is gone; Replace offers the pickers.
        expect(find.text('Choose a different file'), findsNothing);
        expect(find.text('Photos & videos'), findsNothing);
        expect(find.text('Files'), findsNothing);
        await tester.tap(find.text('Replace'));
        await tester.pumpAndSettle();
        expect(find.text('Photos & videos'), findsOneWidget);
        expect(find.text('Files'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('edit shortcut opens standard MP4 Setup without starting work', (
      tester,
    ) async {
      await verify(tester);
      final reviewed = f.session.source;
      await tester.pumpWidget(mediaFirst());
      await tester.pumpAndSettle();
      final edit = find.byKey(const ValueKey('review-video-edits'));
      await tester.ensureVisible(edit);
      await tester.pumpAndSettle();
      await tester.tap(edit);
      await tester.pumpAndSettle();
      await settleMediaSetup(tester, f.session);
      final page = tester.widget<ConfigurePage>(find.byType(ConfigurePage));
      expect(page.compression, isFalse);
      expect(find.text('Quality'), findsNothing);
      expect(find.byType(OutputSummaryRow), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Convert to MP4'),
        findsOneWidget,
      );
      expect(f.session.source, same(reviewed));
      expect(f.session.jobs.records, isEmpty);
      expect(f.engine.videoCount + f.engine.audioCount, 0);
      // Leaving review retains the exact original selection and creates no job.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Trim, rotate or mute'), findsOneWidget);
      expect(f.session.source, same(reviewed));
      expect(f.session.jobs.records, isEmpty);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
    });

    testWidgets(
      'edit shortcut submits reviewed MP4 edits only after explicit Start',
      (tester) async {
        await verify(tester);
        final reviewed = f.session.source!;
        ConversionPlan? started;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => ActionChooser(
                session: f.session,
                source: reviewed,
                onChoose: (task) {
                  expect(task, ConversionTask.video);
                  Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => ConfigurePage(
                        session: f.session,
                        onStart: (plan) async {
                          started = plan;
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final edit = find.byKey(const ValueKey('review-video-edits'));
        await tester.ensureVisible(edit);
        await tester.pump();
        await tester.tap(edit);
        await tester.pumpAndSettle();
        await settleMediaSetup(tester, f.session);
        for (final label in ['Rotate', 'No sound']) {
          await tester.ensureVisible(find.text(label));
          await settleMediaSetup(tester, f.session);
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }
        expect(started, isNull);
        expect(f.session.jobs.records, isEmpty);
        expect(f.engine.videoCount + f.engine.audioCount, 0);
        final start = find.widgetWithText(FilledButton, 'Convert to MP4');
        await tester.ensureVisible(start);
        await settleMediaSetup(tester, f.session);
        expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
        await tester.tap(start);
        await tester.pumpAndSettle();
        expect(started, isNotNull);
        expect(started!.source, same(reviewed));
        expect(started!.compressionPreset, isNull);
        expect(started!.request.edits.quarterTurns, 1);
        expect(started!.request.edits.mute, isTrue);
        // The shortcut uses the same standard MP4 request and applies no preset.
        final standard = ConversionPlan.mp4(
          source: reviewed,
          capabilities: await f.engine.initialize(),
          encoder: started!.video.settings.encoder!,
          edits: started!.request.edits,
        );
        expect(started!.request.toJson(), standard.request.toJson());
        await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
      },
    );

    testWidgets(
      'edit shortcut cannot start a stale reviewed source or busy owner',
      (tester) async {
        await verify(tester);
        await tester.pumpWidget(mediaFirst());
        await tester.pumpAndSettle();
        final shortcut = tester
            .widget<InkWell>(
              find.descendant(
                of: find.byKey(const ValueKey<String>('review-video-edits')),
                matching: find.byType(InkWell),
              ),
            )
            .onTap!;
        final release = Completer<void>();
        final owner = f.session.withAppTools(() => release.future);
        shortcut();
        await tester.pump();
        expect(find.byType(ConfigurePage), findsNothing);
        release.complete();
        await owner;
        // Replace the session source without building the old chooser's frame.
        await tester.runAsync(() => f.session.acquire(InputKind.files));
        shortcut();
        await tester.pump();
        expect(find.byType(ConfigurePage), findsNothing);
        expect(f.session.jobs.records, isEmpty);
        expect(f.engine.videoCount + f.engine.audioCount, 0);
        await tester.pumpWidget(const SizedBox());
      },
    );

    for (final task in ConversionTask.values) {
      testWidgets('${task.label} opens its own setup', (tester) async {
        await verify(tester);
        await tester.pumpWidget(mediaFirst());
        await tester.pumpAndSettle();
        await tester.ensureVisible(option(task));
        await tester.pump();
        await tester.tap(option(task));
        await tester.pumpAndSettle();
        switch (task) {
          case ConversionTask.audio:
            expect(find.byType(AudioConfigurePage), findsOneWidget);
            await revealMediaSetup(tester, find.text('Format'));
            expect(find.text('Format'), findsOneWidget);
          case ConversionTask.compress || ConversionTask.video:
            final page = tester.widget<ConfigurePage>(
              find.byType(ConfigurePage),
            );
            expect(page.compression, task == ConversionTask.compress);
            if (task == ConversionTask.compress) {
              await revealMediaSetup(
                tester,
                find.descendant(
                  of: find.byType(ConfigurePage),
                  matching: find.text('Quality'),
                ),
              );
            }
            expect(
              find.text('Quality'),
              task == ConversionTask.compress ? findsOneWidget : findsNothing,
            );
        }
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text(task.label),
          ),
          findsOneWidget,
        );
        expect(find.widgetWithText(FilledButton, task.label), findsOneWidget);
        expect(f.engine.videoCount + f.engine.audioCount, 0);
        // Back to the chooser, still holding the same verified file.
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('What do you want to make?'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('an audio-only file disables the video actions with a reason', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await verify(tester, _audioOnly);
        await tester.pumpWidget(mediaFirst());
        await tester.pumpAndSettle();
        expect(find.textContaining('· Audio'), findsOneWidget);
        expect(find.text('Needs a video file'), findsNWidgets(3));
        expect(find.text('This file has no sound'), findsNothing);
        final edit = find.byKey(const ValueKey('review-video-edits'));
        await tester.ensureVisible(edit);
        await tester.pumpAndSettle();
        expect(
          tester
              .getSemantics(edit)
              .getSemanticsData()
              .flagsCollection
              .isEnabled,
          Tristate.isFalse,
        );
        await tester.tap(edit);
        await tester.pumpAndSettle();
        expect(find.byType(ConfigurePage), findsNothing);
        for (final task in [ConversionTask.compress, ConversionTask.video]) {
          expect(
            find.descendant(
              of: option(task),
              matching: find.text('Needs a video file'),
            ),
            findsOneWidget,
          );
          // The reason replaces the description rather than adding to it.
          expect(
            find.descendant(
              of: option(task),
              matching: find.text(task.description),
            ),
            findsNothing,
          );
          expect(
            tester
                .getSemantics(option(task))
                .getSemanticsData()
                .flagsCollection
                .isEnabled,
            Tristate.isFalse,
          );
          await tapOption(tester, task);
          await tester.pumpAndSettle();
          expect(find.byType(ConfigurePage), findsNothing);
        }
        expect(
          tester
              .getSemantics(option(ConversionTask.audio))
              .getSemanticsData()
              .flagsCollection
              .isEnabled,
          Tristate.isTrue,
        );
        await tapOption(tester, ConversionTask.audio);
        await tester.pumpAndSettle();
        expect(find.byType(AudioConfigurePage), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('a video with no sound disables Extract audio only', (
      tester,
    ) async {
      await verify(tester, _silentVideo);
      await tester.pumpWidget(mediaFirst());
      await tester.pumpAndSettle();
      expect(find.text('This file has no sound'), findsOneWidget);
      expect(find.text('Needs a video file'), findsNothing);
      await tapOption(tester, ConversionTask.audio);
      await tester.pumpAndSettle();
      expect(find.byType(AudioConfigurePage), findsNothing);
      await tapOption(tester, ConversionTask.video);
      await tester.pumpAndSettle();
      expect(find.byType(ConfigurePage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a limit the setup page explains does not hide the action', (
      tester,
    ) async {
      // Only a missing track disables a row. A missing encoder is left to the
      // setup page, which already explains it.
      f.engine.encoders = {'aac', 'h264_videotoolbox'};
      await verify(tester);
      await tester.pumpWidget(mediaFirst());
      await tester.pumpAndSettle();
      expect(find.textContaining(_estimateText), findsNWidgets(2));
      expect(
        find.descendant(
          of: option(ConversionTask.audio),
          matching: find.textContaining(_estimateText),
        ),
        findsNothing,
      );
      await tester.ensureVisible(option(ConversionTask.audio));
      await tester.pump();
      await tester.tap(option(ConversionTask.audio));
      await tester.pumpAndSettle();
      expect(find.byType(AudioConfigurePage), findsOneWidget);
      expect(
        find.text('The required encoder is missing from this build.'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an import in progress replaces the chooser until canceled', (
      tester,
    ) async {
      await verify(tester);
      final pending = Completer<bool>();
      f.input.onAcquire = (_, _, _) => pending.future;
      f.input.onCancel = () => pending.complete(false);
      await tester.pumpWidget(mediaFirst());
      await tester.pumpAndSettle();
      expect(option(ConversionTask.video), findsOneWidget);
      unawaited(f.session.acquire(InputKind.photos));
      await tester.pump();
      expect(option(ConversionTask.video), findsNothing);
      expect(find.text('Cancel import'), findsOneWidget);
      await tester.ensureVisible(find.text('Cancel import'));
      await tester.pump();
      await tester.tap(find.text('Cancel import'));
      await tester.pumpAndSettle();
      // The larger file card can push the chooser below this short viewport.
      expect(
        find.byKey(ValueKey(ConversionTask.video), skipOffstage: false),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'the cloud download note shows only while waiting on a provider',
      (tester) async {
        final pending = Completer<bool>();
        void Function(InputProgress)? report;
        f.input.onAcquire = (_, _, onProgress) {
          report = onProgress;
          return pending.future;
        };
        f.input.onCancel = () => pending.complete(false);
        const note =
            'A file from iCloud Drive or Google Drive may need to download first. This is separate from conversion.';
        await tester.pumpWidget(mediaFirst());
        await tester.pumpAndSettle();
        expect(find.textContaining('iCloud Drive'), findsNothing);
        unawaited(f.session.acquire(InputKind.files));
        await tester.pump();
        report!(const InputProgress(InputPhase.choosing, 0, null));
        await tester.pump();
        expect(find.text('Cancel import'), findsOneWidget);
        expect(find.text(note), findsNothing);
        report!(const InputProgress(InputPhase.waiting, 0, null));
        await tester.pump();
        expect(find.text(note), findsOneWidget);
        report!(const InputProgress(InputPhase.copying, 10, 100));
        await tester.pump();
        expect(find.text(note), findsNothing);
        expect(find.textContaining('copied of'), findsOneWidget);
        await tester.tap(find.text('Cancel import'));
        await tester.pumpAndSettle();
        expect(find.text(note), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('options are disabled while another tool owns the session', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await verify(tester);
        await tester.pumpWidget(mediaFirst());
        await tester.pumpAndSettle();
        final release = Completer<void>();
        unawaited(f.session.withAppTools(() => release.future));
        await tester.pump();
        expect(f.session.isBusy, isTrue);
        for (final task in ConversionTask.values) {
          expect(
            tester
                .getSemantics(option(task))
                .getSemanticsData()
                .flagsCollection
                .isEnabled,
            Tristate.isFalse,
          );
          await tester.ensureVisible(option(task));
          await tester.pump();
          await tester.tap(option(task));
          await tester.pump();
        }
        expect(find.byType(ConfigurePage), findsNothing);
        expect(find.byType(AudioConfigurePage), findsNothing);
        release.complete();
        await tester.pumpAndSettle();
        expect(
          tester
              .getSemantics(option(ConversionTask.video))
              .getSemanticsData()
              .flagsCollection
              .isEnabled,
          Tristate.isTrue,
        );
        await tester.pumpWidget(const SizedBox());
      } finally {
        semantics.dispose();
      }
    });
  });

  group('startWith', () {
    testWidgets('opens the requested picker once and cancel leaves both', (
      tester,
    ) async {
      final kinds = <InputKind>[];
      final pending = Completer<bool>();
      f.input.onAcquire = (_, kind, _) {
        kinds.add(kind);
        return pending.future;
      };
      await tester.pumpWidget(mediaFirst(startWith: InputKind.photos));
      await tester.pump();
      await tester.pump();
      expect(kinds, [InputKind.photos]);
      expect(find.text('Choose a file in the system picker'), findsOneWidget);
      // More frames and rebuilds never ask for a second picker.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(kinds, [InputKind.photos]);
      pending.complete(false);
      await tester.pumpAndSettle();
      expect(f.input.acquireCount, 1);
      expect(find.textContaining('Import canceled.'), findsOneWidget);
      expect(find.text('Add media'), findsOneWidget);
      for (final label in ['Photos & videos', 'Files']) {
        final tile = find.ancestor(
          of: find.text(label),
          matching: find.byType(InkWell),
        );
        expect(tester.widget<InkWell>(tile.first).onTap, isNotNull);
      }
      // The user can pick again by hand.
      f.input.onAcquire = (_, kind, _) async {
        kinds.add(kind);
        return false;
      };
      await tester.tap(find.text('Files'));
      await tester.pumpAndSettle();
      expect(kinds, [InputKind.photos, InputKind.files]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('waits for a busy session instead of dropping the request', (
      tester,
    ) async {
      final kinds = <InputKind>[];
      final earlier = Completer<bool>();
      f.input.onAcquire = (_, kind, _) {
        kinds.add(kind);
        return earlier.future;
      };
      // Another owner holds the session when the page opens.
      final holding = f.session.acquire(InputKind.photos);
      await tester.pumpWidget(mediaFirst(startWith: InputKind.files));
      await tester.pump();
      await tester.pump();
      expect(f.session.isBusy, isTrue);
      expect(kinds, [InputKind.photos]);
      f.input.onAcquire = (_, kind, _) async {
        kinds.add(kind);
        return false;
      };
      earlier.complete(false);
      await tester.runAsync(() => holding);
      await tester.pumpAndSettle();
      expect(kinds, [InputKind.photos, InputKind.files]);
      await tester.pump(const Duration(seconds: 1));
      expect(kinds, [InputKind.photos, InputKind.files]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('files opens the Files picker', (tester) async {
      final kinds = <InputKind>[];
      f.input.onAcquire = (_, kind, _) async {
        kinds.add(kind);
        return false;
      };
      await tester.pumpWidget(mediaFirst(startWith: InputKind.files));
      await tester.pumpAndSettle();
      expect(kinds, [InputKind.files]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('no picker opens unless the caller asked for one', (
      tester,
    ) async {
      await tester.pumpWidget(mediaFirst());
      await tester.pumpAndSettle();
      expect(f.input.acquireCount, 0);
      expect(find.text('Choose your file.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'a busy session is never started over; the picker opens once it is free',
      (tester) async {
        final kinds = <InputKind>[];
        final pending = Completer<bool>();
        f.input.onAcquire = (_, kind, _) {
          kinds.add(kind);
          return pending.future;
        };
        f.input.onCancel = () => pending.complete(false);
        unawaited(f.session.acquire(InputKind.files));
        await tester.pumpWidget(mediaFirst(startWith: InputKind.photos));
        await tester.pump();
        await tester.pump();
        expect(kinds, [InputKind.files]);
        f.input.onAcquire = (_, kind, _) async {
          kinds.add(kind);
          return false;
        };
        await tester.runAsync(f.session.cancelAcquisition);
        await tester.pumpAndSettle();
        expect(kinds, [InputKind.files, InputKind.photos]);
        await tester.pump(const Duration(seconds: 1));
        expect(f.input.acquireCount, 2);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('a picked file leads to the chooser', (tester) async {
      final pending = Completer<void>();
      f.input.onAcquire = (attempt, kind, _) async {
        await pending.future;
        await f.input.commit(attempt, kind);
        return true;
      };
      await tester.pumpWidget(mediaFirst(startWith: InputKind.photos));
      await tester.pump();
      await tester.pump();
      expect(find.text('What do you want to make?'), findsNothing);
      pending.complete();
      final deadline = Stopwatch()..start();
      while (find.text('What do you want to make?').evaluate().isEmpty &&
          deadline.elapsed < const Duration(seconds: 30)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.text('What do you want to make?'), findsOneWidget);
      expect(f.input.acquireCount, 1);
      expect(f.engine.probeCount, 1);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('platform idiom', () {
    Widget app(TargetPlatform platform, Widget page) => MaterialApp(
      theme: AppTheme.forBrightness(Brightness.light)
          .copyWith(platform: platform),
      home: page,
    );

    testWidgets('iOS uses inset actions and quality rows with real estimates', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await verify(tester);
      await tester.pumpWidget(
        app(TargetPlatform.iOS, SourcePage(loadSession: () async => f.session)),
      );
      await tester.pumpAndSettle();
      // Actions share one grouped container on every platform.
      for (final task in ConversionTask.values) {
        expect(tester.getSize(option(task)).height, greaterThan(44));
      }
      await tester.tap(option(ConversionTask.compress));
      await tester.pumpAndSettle();
      await revealMediaSetup(
        tester,
        find.descendant(
          of: find.byType(ConfigurePage),
          matching: find.text('Higher quality'),
        ),
      );
      // Sheets retain the import route underneath. Assert exactly the current
      // Setup rows, independently of the retained chooser rows.
      final setup = find.byType(ConfigurePage);
      expect(setup, findsOneWidget);
      final qualities = find.descendant(
        of: setup,
        matching: find.byType(ChoiceList<CompressionPreset>),
      );
      expect(qualities, findsOneWidget);
      expect(
        tester.widget<ChoiceList<CompressionPreset>>(qualities).items,
        hasLength(3),
      );
      CompressionPreset? selected() =>
          tester.widget<ChoiceList<CompressionPreset>>(qualities).selected;
      expect(selected(), CompressionPreset.balanced);
      await revealMediaSetup(
        tester,
        find.descendant(of: setup, matching: find.text('Smaller')),
        delta: -180,
      );
      await settleMediaSetup(tester, f.session);
      expect(f.session.isBusy, isFalse);
      final smaller = find.descendant(
        of: setup,
        matching: find.text('Smaller'),
      );
      expect(smaller.hitTestable(), findsOneWidget);
      await tester.tap(smaller);
      await tester.pumpAndSettle();
      expect(selected(), CompressionPreset.smaller);
      // Each level shows its own estimate beside the description.
      expect(
        find.descendant(
          of: qualities,
          matching: find.textContaining(_estimateText),
        ),
        findsNWidgets(3),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Android lists actions and qualities as radio-style cards', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await verify(tester);
      await tester.pumpWidget(
        app(
          TargetPlatform.android,
          SourcePage(loadSession: () async => f.session),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CupertinoListTile), findsNothing);
      await tester.tap(option(ConversionTask.compress));
      await tester.pumpAndSettle();
      await revealMediaSetup(tester, find.text('Higher quality'));
      Finder radio(CompressionPreset preset, IconData icon) => find.descendant(
        of: find.byKey(ValueKey(preset)),
        matching: find.byIcon(icon),
      );
      expect(
        radio(CompressionPreset.balanced, Icons.radio_button_checked),
        findsOneWidget,
      );
      await settleMediaSetup(tester, f.session);
      expect(f.session.isBusy, isFalse);
      await tester.tap(find.text('Higher quality'));
      await tester.pumpAndSettle();
      expect(
        radio(CompressionPreset.higherQuality, Icons.radio_button_checked),
        findsOneWidget,
      );
      expect(
        radio(CompressionPreset.balanced, Icons.radio_button_unchecked),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(ChoiceList<CompressionPreset>),
          matching: find.textContaining(_estimateText),
        ),
        findsNWidgets(3),
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('estimate summary', () {
    test('states the saving only when the estimate is clearly smaller', () {
      expect(
        estimateSummary(estimated: 41000000, original: 214000000),
        '≈ 41.0 MB · about 81% smaller · estimate',
      );
      expect(
        estimateSummary(estimated: 214000000, original: 214000000),
        'Estimated size: 214.0 MB',
      );
      expect(
        estimateSummary(estimated: 300000000, original: 214000000),
        'Estimated size: 300.0 MB',
      );
      expect(
        estimateSummary(estimated: 213900000, original: 214000000),
        'Estimated size: 213.9 MB',
      );
      expect(
        estimateSummary(estimated: 10, original: 0),
        'Estimated size: 10 bytes',
      );
    });
  });

  group('accessibility', () {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      for (final brightness in Brightness.values) {
        for (final small in [true, false]) {
          testWidgets('chooser and setup pages: $platform $brightness '
              '${small ? '320x640 at 200%' : '430x932'}', (tester) async {
            tester.view.physicalSize = small
                ? const Size(320, 640)
                : const Size(430, 932);
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue = small ? 2 : 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            final handle = tester.ensureSemantics();
            try {
              final theme = AppTheme.forBrightness(brightness)
                  .copyWith(platform: platform);

              Future<void> settle() async {
                for (var i = 0; i < 100; i++) {
                  await tester.runAsync(
                    () => Future<void>.delayed(const Duration(milliseconds: 5)),
                  );
                  await tester.pump(const Duration(milliseconds: 20));
                  if (!tester.binding.hasScheduledFrame) return;
                }
                fail('The page did not become idle');
              }

              Future<void> mount(Widget page) async {
                await tester.pumpWidget(
                  MaterialApp(key: UniqueKey(), theme: theme, home: page),
                );
                await settle();
              }

              // Every guideline runs on every viewport of the scrolled page.
              // `expected` texts must show up somewhere along the way.
              Future<void> audit(
                String page, {
                List<String> expected = const [],
              }) async {
                final seen = <String>{};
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
                    meetsGuideline(enabledTextContrastGuideline),
                    reason: page,
                  );
                  seen.addAll([
                    for (final text in expected)
                      if (find.text(text).evaluate().isNotEmpty) text,
                  ]);
                  final scroll = find.byWidgetPredicate(
                    (widget) =>
                        widget is Scrollable &&
                        axisDirectionToAxis(widget.axisDirection) ==
                            Axis.vertical,
                  );
                  final position = scroll.evaluate().isEmpty
                      ? null
                      : tester.state<ScrollableState>(scroll.first).position;
                  if (position == null || position.extentAfter < 1) {
                    expect(seen, containsAll(expected), reason: page);
                    return;
                  }
                  // Drag the page gutter; the preview's scrubber and filmstrip
                  // intentionally consume gestures in the center of the page.
                  final rect = tester.getRect(scroll.first);
                  await tester.dragFrom(
                    Offset(rect.right - 4, rect.center.dy),
                    Offset(0, -position.viewportDimension * .7),
                  );
                  await settle();
                }
                fail('Could not traverse all of $page');
              }

              await mount(
                SourcePage(
                  task: ConversionTask.audio,
                  loadSession: () async => f.session,
                ),
              );
              await audit(
                'Task-first import before a file',
                expected: ['Choose your file.', 'Files · video or audio'],
              );
              await verify(tester);
              await mount(
                SourcePage(
                  task: ConversionTask.video,
                  loadSession: () async => f.session,
                ),
              );
              await audit(
                'Task-first import with a verified file',
                expected: [breakableName('Beach_day.mov'), 'Continue'],
              );
              await mount(SourcePage(loadSession: () async => f.session));
              await audit(
                'Action chooser',
                expected: [
                  'What do you want to make?',
                  for (final task in ConversionTask.values) task.label,
                  'Trim, rotate or mute',
                ],
              );
              await mount(
                ConfigurePage(session: f.session, onStart: (_) async {}),
              );
              await audit(
                'Convert to MP4 setup',
                expected: ['Output', 'Convert to MP4'],
              );
              await mount(
                ConfigurePage(
                  session: f.session,
                  compression: true,
                  onStart: (_) async {},
                ),
              );
              await audit(
                'Make smaller setup',
                expected: ['Quality', 'Smaller', 'Balanced', 'Higher quality'],
              );
              await tester.scrollUntilVisible(find.text('Balanced'), -200);
              final balanced = tester
                  .getSemantics(find.text('Balanced'))
                  .getSemanticsData();
              expect(balanced.flagsCollection.isSelected, Tristate.isTrue);
              expect(
                balanced.flagsCollection.isInMutuallyExclusiveGroup,
                isTrue,
              );
              await mount(
                AudioConfigurePage(session: f.session, onStart: (_) async {}),
              );
              await audit(
                'Extract audio setup',
                expected: ['Format', 'MP3', 'Extract audio'],
              );
              await verify(tester, _audioOnly);
              await mount(SourcePage(loadSession: () async => f.session));
              await audit(
                'Action chooser with unavailable actions',
                expected: ['Needs a video file'],
              );
              await mount(
                ConfigurePage(
                  session: f.session,
                  compression: true,
                  onStart: (_) async {},
                ),
              );
              await audit(
                'Setup error',
                expected: [
                  'This file needs another choice.',
                  'This file has no video track.',
                  'Choose another file',
                ],
              );
              await tester.pumpWidget(const SizedBox());
            } finally {
              await tester.pumpWidget(const SizedBox());
              handle.dispose();
            }
          });
        }
      }
    }
  });
}
