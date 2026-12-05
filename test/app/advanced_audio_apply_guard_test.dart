import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/configure/choice_list.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/features/configure/setup_section.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';
import '../support/widget_thumbnail_drain.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final changeFormat in [false, true]) {
      testWidgets(
        '${platform.name} Advanced audio rejects queued ${changeFormat ? 'format' : 'trim'} changes after dialog returns',
        (tester) async {
          tester.view.physicalSize = const Size(800, 8000);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final fixture = (await tester.runAsync(
            () => SessionFixture.create(
              features: const FeaturePolicy(internalProEnabled: true),
            ),
          ))!;
          addTearDown(fixture.dispose);
          await tester.runAsync(() => fixture.session.acquire(InputKind.files));
          AudioConversionPlan? started;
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
            final editsFinder = find.byType(MediaEditControls);
            final change = tester
                .widget<MediaEditControls>(editsFinder)
                .onChanged!;
            const before = MediaEdits(
              trimStart: Duration(seconds: 1),
              trimEnd: Duration(seconds: 4),
            );
            const after = MediaEdits(
              trimStart: Duration(seconds: 2),
              trimEnd: Duration(seconds: 6),
            );
            change(before);
            await settleMediaSetup(tester, fixture.session);
            final advanced = find.byWidgetPredicate(
              (widget) =>
                  widget is SetupActionRow && widget.label == 'Advanced audio',
            );
            tester.widget<SetupActionRow>(advanced).onPressed!();
            await tester.pumpAndSettle();
            expect(find.byType(AlertDialog), findsOneWidget);

            // Completing the dialog schedules _advanced's continuation. The edit
            // queued next runs while that continuation yields to capabilities.
            // This uses the real dialog result and existing rendered callback.
            tester
                .widget<TextButton>(
                  find.widgetWithText(TextButton, 'Apply audio settings'),
                )
                .onPressed!();
            final formats = find.byType(ChoiceList<AudioTarget>);
            final changeTarget = tester
                .widget<ChoiceList<AudioTarget>>(formats)
                .onChanged!;
            var edited = false;
            scheduleMicrotask(() {
              if (changeFormat) {
                changeTarget(AudioTarget.m4a);
              } else {
                change(after);
              }
              edited = true;
            });
            await settleMediaSetup(tester, fixture.session);
            expect(edited, isTrue);
            expect(find.byType(AlertDialog), findsNothing);
            final expectedEdits = changeFormat ? before : after;
            final expectedTarget = changeFormat
                ? AudioTarget.m4a
                : AudioTarget.mp3;
            expect(
              tester.widget<MediaEditControls>(editsFinder).value,
              expectedEdits,
            );
            expect(
              tester.widget<ChoiceList<AudioTarget>>(formats).selected,
              expectedTarget,
            );
            expect(
              find.text(
                'These choices are incompatible. Choose a lower bitrate, a higher sample rate, or stereo.',
              ),
              findsNothing,
            );
            expect(
              find.text(
                'ClipSail cannot convert this file\u2019s format or settings. Choose a different file or setting.',
              ),
              findsNothing,
            );
            expect(started, isNull);
            expect(fixture.session.jobs.records, isEmpty);
            expect(fixture.engine.audioCount + fixture.engine.videoCount, 0);

            tester.widget<SetupBar>(find.byType(SetupBar)).onPressed!();
            await tester.pump();
            expect(started, isNotNull);
            expect(started!.source, same(fixture.session.source));
            expect(started!.request.edits, expectedEdits);
            expect(started!.target, expectedTarget);
            expect(
              started!.settings,
              isNull,
            ); // Superseded dialog was discarded.

            // A fresh, unchanged review still applies Advanced settings and retains
            // the current immutable trim when explicitly started.
            started = null;
            tester.widget<SetupActionRow>(advanced).onPressed!();
            await tester.pumpAndSettle();
            tester
                .widget<TextButton>(
                  find.widgetWithText(TextButton, 'Apply audio settings'),
                )
                .onPressed!();
            await settleMediaSetup(tester, fixture.session);
            tester.widget<SetupBar>(find.byType(SetupBar)).onPressed!();
            await tester.pump();
            expect(started!.settings, isNotNull);
            expect(started!.settings!.edits, expectedEdits);
            expect(started!.request.edits, expectedEdits);
            expect(started!.target, expectedTarget);
            expect(fixture.session.jobs.records, isEmpty);
            expect(fixture.engine.audioCount + fixture.engine.videoCount, 0);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            await drainWidgetThumbnails(tester, fixture.session);
          }
        },
      );
    }
  }
}
