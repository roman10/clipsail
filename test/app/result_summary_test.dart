import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/results/result_savings.dart';
import 'package:video_converter/media/media_info.dart';
import 'package:video_converter/shared/media_labels.dart';

String _tr(String source, [List<Object?> values = const []]) =>
    source.replaceAllMapped(
      RegExp(r'\{(\d+)\}'),
      (m) => '${values[int.parse(m[1]!)]}',
    );

void main() {
  test('video metadata line joins only the known parts', () {
    const media = MediaInfo(
      format: 'mov,mp4,m4a,3gp,3g2,mj2',
      duration: Duration(seconds: 8),
      streams: [
        MediaStreamInfo(
          type: 'video',
          codec: 'h264',
          width: 1920,
          height: 1080,
          frameRate: 30,
        ),
      ],
    );
    expect(
      mediaMetaLine(media, 'mp4', _tr),
      'MP4 · H.264 · 1920 × 1080 · 30 fps',
    );
    expect(mediaResolutionLabel(media.video), '1080p');
    const bare = MediaInfo(
      format: 'x',
      duration: Duration(seconds: 1),
      streams: [MediaStreamInfo(type: 'video', codec: 'unknown')],
    );
    expect(mediaMetaLine(bare, 'mp4', _tr), 'MP4');
  });

  test('audio metadata line shows sample rate and channels', () {
    const media = MediaInfo(
      format: 'x',
      duration: Duration(seconds: 192),
      streams: [
        MediaStreamInfo(
          type: 'audio',
          codec: 'aac',
          sampleRate: 44100,
          channels: 2,
        ),
      ],
    );
    expect(mediaMetaLine(media, 'm4a', _tr), 'M4A · AAC · 44.1 kHz · stereo');
  });

  test('metadata line does not repeat the container as the codec', () {
    const audio = MediaInfo(
      format: 'mp3',
      duration: Duration(seconds: 5),
      streams: [
        MediaStreamInfo(
          type: 'audio',
          codec: 'mp3',
          sampleRate: 48000,
          channels: 1,
        ),
      ],
    );
    expect(mediaMetaLine(audio, 'mp3', _tr), 'MP3 · 48 kHz · mono');
    const video = MediaInfo(
      format: 'x',
      duration: Duration(seconds: 5),
      streams: [
        MediaStreamInfo(type: 'video', codec: 'av1', width: 640, height: 360),
      ],
    );
    expect(mediaMetaLine(video, 'AV1', _tr), 'AV1 · 640 × 360');
  });

  testWidgets('savings panel leads with the rounded percentage', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ResultSavings(before: 9900000, after: 2100000)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('79%'), findsOneWidget);
    expect(find.text('smaller'), findsOneWidget);
    expect(find.text('Saved 7.8 MB'), findsOneWidget);
    expect(find.text('Original'), findsOneWidget);
    expect(find.text('Result'), findsOneWidget);
    expect(find.byKey(const Key('result-before')), findsOneWidget);
    expect(find.byKey(const Key('result-after')), findsOneWidget);
  });

  testWidgets('a larger result never reads as savings', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ResultSavings(before: 1000, after: 1500)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('50%'), findsOneWidget);
    expect(find.text('larger'), findsOneWidget);
    expect(find.textContaining('Saved'), findsNothing);
  });

  testWidgets('an over-limit result marks the limit on both bars', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ResultSavings(
            before: 9900000,
            after: 9400000,
            limitBytes: 8000000,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('│ 8.0 MB limit'), findsOneWidget);
  });

  testWidgets('reduced motion shows the final values immediately', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: ResultSavings(before: 9900000, after: 2100000)),
        ),
      ),
    );
    expect(find.text('79%'), findsOneWidget);
  });

  testWidgets('the percentage counts up with a finite animation', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ResultSavings(before: 9900000, after: 2100000)),
      ),
    );
    expect(find.text('0%'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('79%'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('79%'), findsOneWidget);
  });

  testWidgets('audio extracted from a video is not framed as compression', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ResultSavings(
            before: 10400000,
            after: 256900,
            extractedFromVideo: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('256.9 KB'), findsOneWidget);
    expect(find.text('audio file'), findsOneWidget);
    expect(find.text('From a 10.4 MB video'), findsOneWidget);
    expect(find.textContaining('smaller'), findsNothing);
    expect(find.textContaining('Saved'), findsNothing);
    expect(find.byKey(const Key('result-before')), findsNothing);
    expect(
      find.bySemanticsLabel(
        '256.9 KB audio file. Extracted from a 10.4 MB video.',
      ),
      findsOneWidget,
    );
  });
}
