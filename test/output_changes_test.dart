import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/output_changes.dart';
import 'package:video_converter/l10n/number_style.dart';
import 'package:video_converter/media/media_engine.dart';

void main() {
  const modern = MediaStreamInfo(
    type: 'video',
    codec: 'hevc',
    width: 3840,
    height: 2160,
    frameRate: 59.94,
    pixelFormat: 'yuv420p10le',
    colorTransfer: 'arib-std-b67',
  );
  VideoPlan plan(MediaStreamInfo source, {int turns = 0}) => VideoPlan.create(
    MediaInfo(
      format: 'mov',
      duration: const Duration(seconds: 10),
      streams: [source],
    ),
    VideoSettings(edits: MediaEdits(quarterTurns: turns)),
    VideoEncoder.mediaCodec,
  );

  test('the reviewed HDR 4K60 plan discloses all three fidelity changes', () {
    final changes = outputChangeLabels(
      modern,
      plan(modern),
      sourcePreview: true,
    );
    expect(changes, hasLength(3));
    expect(changes[0], contains('HDR will be converted to SDR'));
    expect(changes[0], contains('source preview shows the original file'));
    expect(changes[1], 'Resolution reduced from 3840 × 2160 to 1920 × 1080.');
    expect(changes[2], 'Frame rate reduced from 59.94 to 30 fps.');
    expect(
      outputChangeLabels(modern, plan(modern)).first,
      isNot(contains('preview')),
    );
  });

  test('the frame rate uses the language decimal separator', () {
    final german = NumberStyle.forLocale(const Locale('de'));
    expect(
      outputChangeLabels(modern, plan(modern), numbers: german)[2],
      'Frame rate reduced from 59,94 to 30 fps.',
    );
  });

  test('rotation alone does not report a resolution reduction', () {
    const source = MediaStreamInfo(
      type: 'video',
      codec: 'h264',
      width: 1920,
      height: 1080,
      frameRate: 30,
      pixelFormat: 'yuv420p',
    );
    expect(outputChangeLabels(source, plan(source, turns: 1)), isEmpty);
  });

  test(
    'portrait metadata and a quarter-turn use the actual output orientation',
    () {
      const portrait = MediaStreamInfo(
        type: 'video',
        codec: 'hevc',
        width: 3840,
        height: 2160,
        rotation: 90,
        frameRate: 60,
        pixelFormat: 'yuv420p',
      );
      expect(
        outputChangeLabels(portrait, plan(portrait)).first,
        'Resolution reduced from 2160 × 3840 to 1080 × 1920.',
      );
      expect(
        outputChangeLabels(portrait, plan(portrait, turns: 1)).first,
        'Resolution reduced from 3840 × 2160 to 1920 × 1080.',
      );
    },
  );

  testWidgets('disclosures remain readable at 320px and 200% text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: OutputChanges(
                source: modern,
                output: plan(modern),
                sourcePreview: true,
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final hdr = find.textContaining('HDR will be converted to SDR');
    expect(
      tester.getSemantics(hdr).label,
      contains('Highlights and colors may look different'),
    );
    await tester.ensureVisible(find.textContaining('Frame rate reduced'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    semantics.dispose();
  });
}
