import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/advanced_video_controls.dart';
import 'package:video_converter/features/configure/advanced_audio_controls.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';
import '../support/media_setup_fixture.dart';

Future<void> applyVisible(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'advanced bounds reject 4K and preserve edits while applying qualified settings',
    (tester) async {
      VideoSettings? applied;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  applied = await showAdvancedVideoSettings(
                    context,
                    value: const VideoSettings(
                      encoder: VideoEncoder.mediaCodec,
                      edits: MediaEdits(mute: true),
                    ),
                  );
                },
                child: const Text('Open video settings'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open video settings'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('video-long-edge')),
        '3840',
      );
      await tester.enterText(
        find.byKey(const ValueKey('video-short-edge')),
        '2160',
      );
      await applyVisible(tester, 'Apply video settings');
      expect(applied, isNull);
      expect(find.text('Use an even number from 2 to 1920.'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('video-long-edge')),
        '1280',
      );
      await tester.enterText(
        find.byKey(const ValueKey('video-short-edge')),
        '720',
      );
      await tester.enterText(
        find.byKey(const ValueKey('video-bitrate')),
        '900',
      );
      await applyVisible(tester, 'Apply video settings');
      expect(applied!.maxLongEdge, 1280);
      expect(applied!.maxShortEdge, 720);
      expect(applied!.videoBitrate, 900000);
      expect(applied!.advancedControls, isTrue);
      expect(applied!.edits.mute, isTrue);
      expect(applied!.encoder, VideoEncoder.mediaCodec);
    },
  );

  testWidgets(
    'custom dimensions require explicit stretching and both dimensions',
    (tester) async {
      VideoSettings? applied;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  applied = await showAdvancedVideoSettings(
                    context,
                    value: const VideoSettings(),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use custom dimensions'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('video-target-width')),
        '640',
      );
      await tester.ensureVisible(find.text('Preserve aspect ratio'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preserve aspect ratio'));
      await tester.pumpAndSettle();
      expect(find.textContaining('will stretch'), findsOneWidget);
      await applyVisible(tester, 'Apply video settings');
      expect(applied, isNull);
      expect(
        find.text('Both dimensions are required for stretching.'),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('video-target-height')),
        '360',
      );
      await applyVisible(tester, 'Apply video settings');
      expect(applied!.targetWidth, 640);
      expect(applied!.targetHeight, 360);
      expect(applied!.preserveAspectRatio, isFalse);
      expect(applied!.maxLongEdge, 1920);
    },
  );

  testWidgets('MP3 rate switch visibly clears an incompatible bitrate', (
    tester,
  ) async {
    AudioSettings? applied;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                applied = await showAdvancedAudioSettings(
                  context,
                  value: const AudioSettings(
                    target: AudioTarget.mp3,
                    bitrate: 320000,
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('audio-sample-rate')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('16.0 kHz').last);
    await tester.pumpAndSettle();
    expect(
      find.text('Bitrate reset to 128 kb/s for this MP3 sample rate.'),
      findsOneWidget,
    );
    await applyVisible(tester, 'Apply audio settings');
    expect(applied!.sampleRate, 16000);
    expect(applied!.bitrate, 128000);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'WAV has meaningful sample/channel controls and no lossy bitrate selector',
    (tester) async {
      AudioSettings? applied;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  applied = await showAdvancedAudioSettings(
                    context,
                    value: const AudioSettings(target: AudioTarget.wav),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Audio bitrate'), findsNothing);
      expect(find.textContaining('without lossy compression'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('audio-channels')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mono').last);
      await tester.pumpAndSettle();
      await applyVisible(tester, 'Apply audio settings');
      expect(applied!.bitrate, isNull);
      expect(applied!.channels, 1);
      expect(applied!.outputSampleRate, 48000);
    },
  );

  testWidgets('AAC choices adapt to known sample rate and mono bitrate limit', (
    tester,
  ) async {
    AudioSettings? applied;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                applied = await showAdvancedAudioSettings(
                  context,
                  value: const AudioSettings(
                    target: AudioTarget.m4a,
                    bitrate: 320000,
                    sampleRate: 16000,
                    channels: 1,
                  ),
                  source: const MediaInfo(
                    format: 'm4a',
                    duration: Duration(seconds: 1),
                    streams: [
                      MediaStreamInfo(
                        type: 'audio',
                        codec: 'aac',
                        sampleRate: 16000,
                        channels: 1,
                      ),
                    ],
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('AAC settings reset to 96 kb/s'),
      findsOneWidget,
    );
    await applyVisible(tester, 'Apply audio settings');
    expect(applied!.bitrate, 96000);
    expect(applied!.sampleRate, 16000);
    expect(applied!.channels, 1);
    expect(tester.takeException(), isNull);
  });

  group('audio configuration', () {
    late SessionFixture fixture;
    setUp(() async {
      fixture = await SessionFixture.create(
        features: const FeaturePolicy(internalProEnabled: true),
      );
      fixture.engine.encoders.add('pcm_s16le');
      await fixture.session.acquire(InputKind.files);
    });
    tearDown(() => fixture.dispose());
    testWidgets(
      'WAV switch clears bitrate and reviewed Start carries PCM request',
      (tester) async {
        AudioConversionPlan? applied;
        await pumpMediaSetup(
          tester,
          fixture.session,
          MaterialApp(
            home: AudioConfigurePage(
              session: fixture.session,
              onStart: (plan) async {
                applied = plan;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.widgetWithText(FilledButton, 'Extract audio'),
          180,
        );
        final oldStart = tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Extract audio'),
            )
            .onPressed!;
        await tester.scrollUntilVisible(
          find.text('WAV'),
          180,
          scrollable: mediaSetupScrollable(),
        );
        await tester.ensureVisible(find.text('WAV'));
        await tester.pumpAndSettle();
        await settleMediaSetup(tester, fixture.session);
        expect(fixture.session.isBusy, isFalse);
        await tester.tap(find.text('WAV'));
        oldStart();
        expect(applied, isNull);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Bitrate does not apply and was cleared'),
          findsOneWidget,
        );
        await tester.scrollUntilVisible(
          find.widgetWithText(FilledButton, 'Extract audio'),
          180,
        );
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'Extract audio'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Extract audio'));
        await tester.pumpAndSettle();
        expect(applied!.target, AudioTarget.wav);
        expect(applied!.settings!.bitrate, isNull);
        expect(applied!.settings!.outputChannels, 2);
        expect(applied!.estimatedBytes, greaterThan(1000000));
        await tester.pumpWidget(const SizedBox());
      },
    );
    testWidgets(
      'WAV to AAC keeps rate and mono while visibly resetting incompatible bitrate',
      (tester) async {
        AudioConversionPlan? applied;
        await pumpMediaSetup(
          tester,
          fixture.session,
          MaterialApp(
            home: AudioConfigurePage(
              session: fixture.session,
              onStart: (plan) async {
                applied = plan;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('WAV'), 180);
        await tester.ensureVisible(find.text('WAV'));
        await tester.pumpAndSettle();
        await settleMediaSetup(tester, fixture.session);
        expect(fixture.session.isBusy, isFalse);
        await tester.tap(find.text('WAV'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Advanced audio'), 180);
        await tester.ensureVisible(find.text('Advanced audio'));
        await tester.pumpAndSettle();
        await settleMediaSetup(tester, fixture.session);
        expect(fixture.session.isBusy, isFalse);
        await tester.tap(find.text('Advanced audio'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('audio-sample-rate')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('16.0 kHz').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('audio-channels')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Mono').last);
        await tester.pumpAndSettle();
        await applyVisible(tester, 'Apply audio settings');
        // Apply revalidates capabilities asynchronously before publishing the
        // reviewed settings. Drain it before scrolling can recreate a preview.
        await settleMediaSetup(tester, fixture.session);
        await revealMediaSetup(
          tester,
          find.textContaining('16000 Hz · mono'),
          delta: -180,
        );
        expect(find.textContaining('16000 Hz · mono'), findsOneWidget);
        // The reviewed output is named in the Start bar, not a separate
        // Output section.
        expect(
          tester.widget<SetupBar>(find.byType(SetupBar)).summary,
          matches(RegExp(r'^≈ .+ · WAV · 16-bit PCM · 16000 Hz · mono · ')),
        );
        await tester.scrollUntilVisible(find.text('M4A'), -180);
        await tester.ensureVisible(find.text('M4A'));
        await tester.pumpAndSettle();
        await settleMediaSetup(tester, fixture.session);
        await tester.tap(find.text('M4A'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('AAC bitrate reset to 96 kb/s'),
          findsOneWidget,
        );
        final start = find.widgetWithText(FilledButton, 'Extract audio');
        await tester.scrollUntilVisible(start, 180);
        await tester.ensureVisible(start);
        await tester.pumpAndSettle();
        await tester.tap(start);
        await tester.pumpAndSettle();
        expect(applied!.target, AudioTarget.m4a);
        expect(applied!.settings!.bitrate, 96000);
        expect(applied!.settings!.sampleRate, 16000);
        expect(applied!.settings!.channels, 1);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
