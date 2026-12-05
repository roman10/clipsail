import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';
import '../support/media_setup_fixture.dart';

void main() {
  late SessionFixture f;
  setUp(() async {
    f = await SessionFixture.create();
    f.input.displayName = 'Soundtrack.mov';
    await f.session.acquire(InputKind.files);
  });
  tearDown(() => f.dispose());
  Finder getStart() => find.widgetWithText(FilledButton, 'Extract audio');
  testWidgets(
    'audio source review continues into real format choices without login',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: SourcePage(
            task: ConversionTask.audio,
            loadSession: () async => f.session,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Continue'), 200);
      await tester.ensureVisible(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.byType(AudioConfigurePage), findsOneWidget);
      await tester.scrollUntilVisible(find.text('MP3 · widely supported'), 200);
      expect(find.text('MP3 · widely supported'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'same-frame choice and repeated Start cannot submit a stale format',
    (tester) async {
      final release = Completer<void>();
      final starts = <AudioTarget>[];
      await pumpMediaSetup(
        tester,
        f.session,
        MaterialApp(
          home: AudioConfigurePage(
            session: f.session,
            onStart: (plan) {
              starts.add(plan.target);
              return release.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(getStart(), 200);
      await tester.ensureVisible(getStart());
      await revealMediaSetup(tester, find.text('M4A · AAC audio'));
      await settleMediaSetup(tester, f.session);
      // Invoke retained rendered callbacks within the same frame.
      final oldStart = tester.widget<FilledButton>(getStart()).onPressed!;
      final change = tester
          .widget<InkWell>(
            find.descendant(
              of: find.byKey(const ValueKey(AudioTarget.m4a)),
              matching: find.byType(InkWell),
            ),
          )
          .onTap!;
      change();
      oldStart();
      expect(starts, isEmpty);
      await tester.pump();
      await tester.ensureVisible(getStart());
      await tester.tap(getStart());
      await tester.tap(getStart());
      expect(starts, [AudioTarget.m4a]);
      release.complete();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('missing audio gives an explanation and no Start', (
    tester,
  ) async {
    f.engine.onProbe = (_) async => const MediaInfo(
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
    await tester.runAsync(() => f.session.acquire(InputKind.files));
    await pumpMediaSetup(
      tester,
      f.session,
      MaterialApp(
        home: AudioConfigurePage(
          session: f.session,
          onStart: (_) async => fail('Missing audio started'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('This file has no audio track.'),
      150,
    );
    expect(getStart(), findsNothing);
    expect(f.engine.audioCount, 0);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('missing MP3 encoder keeps choice explicit and permits M4A', (
    tester,
  ) async {
    f.engine.encoders = {'aac'};
    final starts = <AudioTarget>[];
    await pumpMediaSetup(
      tester,
      f.session,
      MaterialApp(
        home: AudioConfigurePage(
          session: f.session,
          onStart: (plan) async => starts.add(plan.target),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(getStart(), findsNothing);
    await tester.scrollUntilVisible(
      find.text('The required encoder is missing from this build.'),
      150,
    );
    final m4a = find.text('M4A · AAC audio');
    await revealMediaSetup(tester, m4a);
    await settleMediaSetup(tester, f.session);
    expect(f.session.isBusy, isFalse);
    await tester.tap(m4a);
    await tester.pump();
    await tester.scrollUntilVisible(getStart(), 150);
    await tester.ensureVisible(getStart());
    await settleMediaSetup(tester, f.session);
    expect(tester.widget<FilledButton>(getStart()).onPressed, isNotNull);
    await tester.tap(getStart());
    await tester.pumpAndSettle();
    expect(starts, [AudioTarget.m4a]);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'audio result offers listening and Files-only save with the correct extension',
    (tester) async {
      await tester.runAsync(() async {
        await f.session.convertAudio(
          AudioConversionPlan.create(
            source: f.session.source!,
            capabilities: await f.engine.initialize(),
            target: AudioTarget.mp3,
          ),
        );
      });
      final controller = ResultController(f.session, f.session.currentJob!.id);
      await tester.runAsync(controller.load);
      await tester.pumpWidget(
        MaterialApp(home: ResultView(controller: controller)),
      );
      expect(find.text('Your audio is ready.'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Listen to audio'), 150);
      await tester.ensureVisible(find.text('Listen to audio'));
      await tester.runAsync(() async {
        await tester.tap(find.text('Listen to audio'));
        await f.session.jobs.whenIdle();
      });
      await tester.pumpAndSettle();
      expect(f.platform.openedMime, 'audio/mpeg');
      await tester.scrollUntilVisible(find.text('Save to Files'), 150);
      await tester.ensureVisible(find.text('Save to Files'));
      await tester.tap(find.text('Save to Files'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Will save as:'), findsOneWidget);
      expect(
        tester.widget<Text>(find.textContaining('Will save as:')).data,
        endsWith('.mp3'),
      );
      expect(find.byType(DropdownButtonFormField<dynamic>), findsNothing);
      expect(find.text('Photos'), findsNothing);
      expect(find.text('Gallery'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
  testWidgets('audio choices and Start remain reachable at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpMediaSetup(
      tester,
      f.session,
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: AudioConfigurePage(session: f.session, onStart: (_) async {}),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('M4A · AAC audio'), 150);
    await tester.ensureVisible(find.text('M4A · AAC audio'));
    await tester.pumpAndSettle();
    expect(find.text('M4A · AAC audio').hitTestable(), findsOneWidget);
    await tester.tap(find.text('M4A · AAC audio'));
    await tester.pump();
    await tester.scrollUntilVisible(getStart(), 200);
    await tester.ensureVisible(getStart());
    expect(getStart().hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
