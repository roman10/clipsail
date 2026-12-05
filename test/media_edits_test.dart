import 'dart:io';
import 'dart:convert';

import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/ffmpeg_media_engine.dart';
import 'package:video_converter/media/ffmpeg_runtime.dart';
import 'package:video_converter/media/result_artifact.dart';

import 'video_plan_test.dart' show FakeRuntime;

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/jobs/job_record.dart';

MediaInfo media({
  Duration duration = const Duration(seconds: 10),
  int width = 640,
  int height = 480,
  bool audio = true,
  int rotation = 0,
}) => MediaInfo(
  format: 'mp4',
  duration: duration,
  streams: [
    MediaStreamInfo(
      type: 'video',
      codec: 'h264',
      width: width,
      height: height,
      rotation: rotation,
      frameRate: 30,
      pixelFormat: 'yuv420p',
    ),
    if (audio) const MediaStreamInfo(type: 'audio', codec: 'aac'),
  ],
);

void main() {
  test(
    'edited engine receipt recovers with its immutable v2 job request',
    () async {
      final root = await Directory('.build/edit-engine-tests')
          .create(recursive: true);
      final directory = await root.createTemp('case-');
      addTearDown(() => directory.delete(recursive: true));
      final input = await File('${directory.path}/inputs/source.mp4')
          .create(recursive: true);
      await input.writeAsBytes([1, 2, 3]);
      final store = JobStore(directory.absolute);
      const edits = MediaEdits(
        trimStart: Duration(seconds: 1),
        trimEnd: Duration(seconds: 3),
        quarterTurns: 1,
        mute: true,
      );
      const request = JobRequest.video(VideoSettings(edits: edits));
      var job = await store.create(input.absolute, request);
      job = job.update(state: JobState.validating);
      await store.save(job);
      final runtime = EditedRuntime();
      final result = await FfmpegMediaEngine(runtime: runtime).convertVideo(
        input: input.absolute,
        outputDirectory: store.outputDirectory(job.id),
        settings: request.videoSettings!,
      );
      expect(runtime.duration, const Duration(seconds: 2));
      final receipt = await ResultArtifact.read(result.file.parent);
      expect(jsonEncode(receipt.request), jsonEncode(request.toJson()));
      final recovered = (await store.recover()).single;
      expect(recovered.state, JobState.completed);
      expect(recovered.request.edits, edits);
      expect(recovered.toJson()['schemaVersion'], 2);
      final json = recovered.toJson();
      expect(JobRecord.fromJson(json).toJson(), json);
      expect(
        () => JobRecord.fromJson({...json, 'schemaVersion': 1}),
        throwsFormatException,
      );
      expect(
        () => JobRecord.fromJson({...json, 'future': true}),
        throwsFormatException,
      );
      expect(await input.readAsBytes(), [1, 2, 3]);
    },
  );

  test('edits round trip exactly and reject malformed or future fields', () {
    const edits = MediaEdits(
      trimStart: Duration(microseconds: 125001),
      trimEnd: Duration(seconds: 9),
      quarterTurns: 3,
      flipHorizontal: true,
      flipVertical: true,
      mute: true,
    );
    expect(MediaEdits.fromJson(edits.toJson()), edits);
    for (final bad in [
      {...edits.toJson(), 'future': true},
      {...edits.toJson(), 'version': 2},
      {...edits.toJson(), 'trimStartUs': -1},
      {...edits.toJson(), 'trimEndUs': 0},
      {...edits.toJson(), 'quarterTurns': 4},
      {...edits.toJson(), 'mute': 'true'},
    ]) {
      expect(() => MediaEdits.fromJson(bad), throwsFormatException);
    }
  });
  test(
    'trim bounds are source aware including final frame and tiny ranges',
    () {
      const duration = Duration(seconds: 10);
      expect(
        const MediaEdits(trimEnd: duration).outputDuration(duration),
        duration,
      );
      expect(
        const MediaEdits(trimStart: Duration(seconds: 9))
            .outputDuration(duration),
        const Duration(seconds: 1),
      );
      expect(
        const MediaEdits(trimStart: Duration(microseconds: 9999999))
            .outputDuration(duration),
        const Duration(microseconds: 1),
      );
      for (final edits in [
        const MediaEdits(trimStart: Duration(seconds: 10)),
        const MediaEdits(trimEnd: Duration(seconds: 11)),
        const MediaEdits(
          trimStart: Duration(seconds: 5),
          trimEnd: Duration(seconds: 5),
        ),
        const MediaEdits(trimStart: Duration(microseconds: -1)),
      ]) {
        expect(
          () => edits.outputDuration(duration),
          throwsA(isA<MediaFailure>()),
        );
      }
    },
  );
  test(
    'each clockwise rotation uses displayed dimensions and ordered flips',
    () {
      for (var turns = 0; turns < 4; turns++) {
        final plan = VideoPlan.create(
          media(),
          VideoSettings(
            edits: MediaEdits(quarterTurns: turns, flipHorizontal: true),
          ),
          VideoEncoder.mediaCodec,
        );
        expect(plan.width, turns.isOdd ? 480 : 640);
        expect(plan.height, turns.isOdd ? 640 : 480);
        final args = videoArguments('source', 'output', plan);
        final filter = args[args.indexOf('-vf') + 1];
        if (turns == 1) expect(filter, startsWith('transpose=clock,hflip,'));
        if (turns == 3) expect(filter, startsWith('transpose=cclock,hflip,'));
      }
      final portrait = VideoPlan.create(
        media(rotation: 90),
        const VideoSettings(edits: MediaEdits(quarterTurns: 1)),
        VideoEncoder.mediaCodec,
      );
      expect(portrait.width, 640);
      expect(portrait.height, 480);
    },
  );
  test('combined edits seek after input, reencode, mute, validate trimmed duration', () {
    const edits = MediaEdits(
      trimStart: Duration(milliseconds: 1250),
      trimEnd: Duration(milliseconds: 3750),
      quarterTurns: 1,
      mute: true,
    );
    final source = media();
    final plan = VideoPlan.create(
      source,
      const VideoSettings(edits: edits),
      VideoEncoder.mediaCodec,
    );
    expect(plan.duration, const Duration(milliseconds: 2500));
    expect(plan.audioBitrate, 0);
    final args = videoArguments('source', 'output', plan);
    expect(args.indexOf('-ss'), greaterThan(args.indexOf('-i')));
    expect(args[args.indexOf('-ss') + 1], '1.250000');
    expect(args[args.indexOf('-t') + 1], '2.500000');
    expect(args, contains('-an'));
    expect(args, isNot(contains('copy')));
    validateVideoInfo(
      source,
      media(duration: plan.duration, width: 480, height: 640, audio: false),
      plan,
    );
    expect(
      () => validateVideoInfo(
        source,
        media(duration: plan.duration, width: 480, height: 640),
        plan,
      ),
      throwsA(isA<MediaFailure>()),
    );
    expect(
      () => validateVideoInfo(
        source,
        media(width: 480, height: 640, audio: false),
        plan,
      ),
      throwsA(isA<MediaFailure>()),
    );
  });
  test('short audio extraction trims accurately and rejects mute', () {
    const edits = MediaEdits(
      trimStart: Duration(milliseconds: 100),
      trimEnd: Duration(milliseconds: 200),
    );
    final source = MediaInfo(
      format: 'wav',
      duration: const Duration(milliseconds: 300),
      streams: const [MediaStreamInfo(type: 'audio', codec: 'pcm_s16le')],
    );
    final output = MediaInfo(
      format: 'mp3',
      duration: const Duration(milliseconds: 100),
      streams: const [MediaStreamInfo(type: 'audio', codec: 'mp3')],
    );
    validateAudioInfo(source, output, AudioTarget.mp3, edits: edits);
    final args = audioArguments(
      'source',
      'output',
      AudioTarget.mp3,
      edits: edits,
    );
    expect(args[args.indexOf('-t') + 1], '0.100000');
    expect(
      () => const MediaEdits(mute: true).validateFor(source, audioOnly: true),
      throwsA(isA<MediaFailure>()),
    );
  });
  test(
    'job requests preserve legacy snapshots and edited request identity',
    () {
      final legacy = JobRequest.video(const VideoSettings()).toJson();
      expect((legacy['videoSettings'] as Map).containsKey('edits'), isFalse);
      expect(JobRequest.fromJson(legacy).toJson(), legacy);
      for (final request in [
        const JobRequest.video(VideoSettings(edits: MediaEdits(mute: true))),
        const JobRequest.audio(
          AudioTarget.mp3,
          edits: MediaEdits(trimStart: Duration(seconds: 1)),
        ),
      ]) {
        expect(JobRequest.fromJson(request.toJson()).edits, request.edits);
        expect(
          JobRequest.fromJson(request.toJson()).toJson(),
          request.toJson(),
        );
      }
      expect(
        () => JobRequest.fromJson({...legacy, 'operation': 'future'}),
        throwsFormatException,
      );
      expect(
        () => JobRequest.fromJson({...legacy, 'future': true}),
        throwsFormatException,
      );
    },
  );
}

class EditedRuntime extends FakeRuntime {
  EditedRuntime() : super([10000]);
  Duration? duration;
  @override
  Future<MediaInfo> probe(String path) async => path.contains('result.')
      ? media(
          duration: const Duration(seconds: 2),
          width: 480,
          height: 640,
          audio: false,
        )
      : media();
  @override
  Future<NativeCommandResult> execute(
    List<String> args, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    if (args.last.endsWith('.mp4')) this.duration = duration;
    return super.execute(args, duration: duration, onProgress: onProgress);
  }
}
