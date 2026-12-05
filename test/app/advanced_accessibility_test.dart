import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/app_theme.dart';
import 'package:video_converter/features/configure/advanced_video_controls.dart';
import 'package:video_converter/features/configure/advanced_audio_controls.dart';
import 'package:video_converter/media/media_engine.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final brightness in Brightness.values) {
      testWidgets('advanced dialogs at 200% $platform $brightness', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final semantics = tester.ensureSemantics();
        try {
          VideoSettings? video;
          AudioSettings? audio;
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.forBrightness(brightness)
                  .copyWith(platform: platform),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: Scaffold(
                body: Builder(
                  builder: (context) => ListView(
                    children: [
                      TextButton(
                        onPressed: () async {
                          video = await showAdvancedVideoSettings(
                            context,
                            value: const VideoSettings(),
                          );
                        },
                        child: const Text('Video'),
                      ),
                      TextButton(
                        onPressed: () async {
                          audio = await showAdvancedAudioSettings(
                            context,
                            value: const AudioSettings(target: AudioTarget.mp3),
                          );
                        },
                        child: const Text('Audio'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          for (final label in ['Video', 'Audio']) {
            await tester.tap(find.text(label));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            final apply = find.text(
              label == 'Video'
                  ? 'Apply video settings'
                  : 'Apply audio settings',
            );
            await tester.ensureVisible(apply);
            await tester.pumpAndSettle();
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
            await expectLater(
              tester,
              meetsGuideline(
                platform == TargetPlatform.android
                    ? androidTapTargetGuideline
                    : iOSTapTargetGuideline,
              ),
            );
            await expectLater(tester, meetsGuideline(textContrastGuideline));
            await tester.tap(apply);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
          expect(video!.advancedControls, isTrue);
          expect(audio!.target, AudioTarget.mp3);
          await tester.pumpWidget(const SizedBox());
        } finally {
          semantics.dispose();
        }
      });
    }
  }
}
