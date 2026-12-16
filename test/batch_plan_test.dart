import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/features/batch/batch_plan.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/inputs/selected_source.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

void main() {
  const capabilities = EngineInfo(
    ffmpegVersion: 'test',
    wrapperVersion: 'test',
    encoders: {'aac', 'libmp3lame', 'h264_mediacodec'},
    externalLibraries: [],
  );
  SelectedSource source({
    bool video = true,
    bool audio = true,
    int seconds = 10,
  }) => SelectedSource(
    StagedInput(
      attempt: 'batch-source',
      kind: InputKind.files,
      file: File('/private/source.media'),
      bytes: 10000000,
      sha256: 'a' * 64,
    ),
    MediaInfo(
      format: 'mov',
      duration: Duration(seconds: seconds),
      streams: [
        if (video)
          const MediaStreamInfo(
            type: 'video',
            codec: 'h264',
            width: 640,
            height: 480,
            frameRate: 30,
            pixelFormat: 'yuv420p',
          ),
        if (audio) const MediaStreamInfo(type: 'audio', codec: 'aac'),
      ],
    ),
  );
  BatchPlan plan(
    SelectedSource source, {
    ConversionTask task = ConversionTask.video,
    MediaEdits edits = const MediaEdits(),
  }) => BatchPlan.resolve(
    source: source,
    task: task,
    capabilities: capabilities,
    encoder: VideoEncoder.mediaCodec,
    edits: edits,
  );
  test('mixed sources retain visible ready and blocked members', () {
    final members = [
      plan(source()),
      plan(source(video: false)),
      plan(source(audio: false), task: ConversionTask.audio),
    ];
    expect(members.first.isReady, isTrue);
    expect(members[1].blockedReason, contains('video'));
    expect(members[2].blockedReason, contains('audio'));
    expect(members.where((m) => m.isReady).length, 1);
  });
  test('each source resolves edits independently and estimates its selected duration', () {
    const edits = MediaEdits(
      trimStart: Duration(seconds: 1),
      trimEnd: Duration(seconds: 4),
      quarterTurns: 1,
      mute: true,
    );
    final valid = plan(source(), edits: edits);
    final invalid = plan(source(seconds: 2), edits: edits);
    expect(valid.isReady, isTrue);
    expect(valid.request!.edits, edits);
    expect(valid.estimatedBytes, lessThan(plan(source()).estimatedBytes));
    expect(invalid.isReady, isFalse);
    expect(invalid.blockedReason, isNotNull);
  });
  test('video estimates carry an upper end; audio keeps its single figure', () {
    final video = plan(source());
    expect(video.estimatedMaxBytes, greaterThan(video.estimatedBytes));
    expect(
      video.estimatedMaxBytes,
      (video.estimatedBytes * videoEstimateUpperFactor).ceil(),
    );
    final audio = plan(source(), task: ConversionTask.audio);
    expect(audio.estimatedMaxBytes, audio.estimatedBytes);
    expect(plan(source(video: false)).estimatedMaxBytes, 0);
  });
}
