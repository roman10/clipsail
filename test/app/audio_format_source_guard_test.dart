import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/configure/choice_list.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';
import '../support/widget_thumbnail_drain.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '${platform.name} audio Format rejects retained source and owner callbacks',
      (tester) async {
        tester.view.physicalSize = const Size(800, 8000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final fixture = (await tester.runAsync(SessionFixture.create))!;
        addTearDown(fixture.dispose);
        await tester.runAsync(() => fixture.session.acquire(InputKind.files));
        AudioConversionPlan? started;
        final release = Completer<void>();
        Future<void>? owner;
        try {
          await pumpMediaSetup(
            tester,
            fixture.session,
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: AudioConfigurePage(
                session: fixture.session,
                onStart: (plan) async {
                  started = plan;
                },
              ),
            ),
          );
          final formats = find.byType(ChoiceList<AudioTarget>);
          ChoiceList<AudioTarget> choices() =>
              tester.widget<ChoiceList<AudioTarget>>(formats);
          expect(choices().selected, AudioTarget.mp3);
          const trim = MediaEdits(
            trimStart: Duration(seconds: 1),
            trimEnd: Duration(seconds: 4),
          );
          tester
              .widget<MediaEditControls>(find.byType(MediaEditControls))
              .onChanged!(trim);
          await settleMediaSetup(tester, fixture.session);
          final retained = choices().onChanged!;
          retained(AudioTarget.m4a);
          await settleMediaSetup(tester, fixture.session);
          expect(choices().selected, AudioTarget.m4a);
          expect(
            tester
                .widget<MediaEditControls>(find.byType(MediaEditControls))
                .value,
            trim,
          );

          owner = fixture.session.withAppTools(() => release.future);
          retained(AudioTarget.mp3); // Acquired owner, no intervening frame.
          await tester.pump();
          expect(choices().selected, AudioTarget.m4a);
          expect(choices().onChanged, isNull);
          release.complete();
          await owner;
          await settleMediaSetup(tester, fixture.session);

          final previousSource = fixture.session.source;
          await tester.runAsync(() => fixture.session.acquire(InputKind.files));
          expect(identical(previousSource, fixture.session.source), isFalse);
          retained(AudioTarget.mp3); // Replaced source, no intervening frame.
          await settleMediaSetup(tester, fixture.session);
          expect(choices().selected, AudioTarget.m4a);
          expect(
            tester
                .widget<MediaEditControls>(find.byType(MediaEditControls))
                .value
                .isIdentity,
            isTrue,
          );
          expect(started, isNull);
          expect(fixture.session.jobs.records, isEmpty);
          expect(fixture.engine.audioCount + fixture.engine.videoCount, 0);

          // A fresh choice applies to the new source, preserving its trim.
          tester
              .widget<MediaEditControls>(find.byType(MediaEditControls))
              .onChanged!(trim);
          await settleMediaSetup(tester, fixture.session);
          choices().onChanged!(AudioTarget.mp3);
          await settleMediaSetup(tester, fixture.session);
          tester.widget<SetupBar>(find.byType(SetupBar)).onPressed!();
          await tester.pump();
          expect(started!.source, same(fixture.session.source));
          expect(started!.target, AudioTarget.mp3);
          expect(started!.request.edits, trim);
          expect(fixture.session.jobs.records, isEmpty);
          expect(fixture.engine.audioCount + fixture.engine.videoCount, 0);
        } finally {
          if (!release.isCompleted) release.complete();
          if (owner != null) await owner;
          await tester.pumpWidget(const SizedBox.shrink());
          await drainWidgetThumbnails(tester, fixture.session);
        }
      },
    );
  }
}
