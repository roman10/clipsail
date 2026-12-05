// Host ownership/request regression proposal. Synthetic engine/player lifecycle;
// this does not establish actual codec, player, cancellation or native coverage.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/compression_sample_lease.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';

import 'support/compression_sample_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('sample drains before one full conversion preserves higher-quality flipped request', () async {
    final fixture = await SampleFixture.create();
    try {
      final source = fixture.session.source!;
      final originalBytes = await source.input.file.readAsBytes();
      final reviewed = ConversionPlan.compress(
        source: source,
        capabilities: await fixture.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
        preset: CompressionPreset.higherQuality,
        edits: const MediaEdits(
          trimStart: Duration(seconds: 4),
          trimEnd: Duration(seconds: 14),
          quarterTurns: 1,
          flipHorizontal: true,
          flipVertical: true,
        ),
      );
      final request = jsonEncode(reviewed.request.toJson());
      var playersDrained = false;
      await fixture.session.withCompressionSample(reviewed, (lease) async {
        lease.bindPlayerDisposal(() async {
          playersDrained = true;
        });
        await lease.generate();
        expect(lease.state, CompressionSampleState.ready);
        expect(lease.plan.duration, const Duration(seconds: 3));
        expect(lease.plan.sourceStart, const Duration(milliseconds: 7500));
        expect(lease.plan.video.videoBitrate, reviewed.video.videoBitrate);
        expect(lease.plan.video.frameRate, reviewed.video.frameRate);
        expect(lease.plan.video.settings.edits.flipHorizontal, isTrue);
        expect(lease.plan.video.settings.edits.flipVertical, isTrue);
        expect(fixture.jobs.records, isEmpty);
        expect(fixture.engine.videoCount, 0);
        expect(fixture.session.isBusy, isTrue);
      });
      expect(playersDrained, isTrue);
      expect(fixture.session.isBusy, isFalse);
      expect(
        await Directory('${fixture.root.path}/compression-samples')
            .list()
            .toList(),
        isEmpty,
      );
      expect(jsonEncode(reviewed.request.toJson()), request);
      await fixture.session.convertVideo(reviewed);
      await fixture.jobs.initialize();
      final job = fixture.jobs.records.single;
      expect(job.state, JobState.completed);
      expect(job.runCount, 1);
      expect(job.encodeAttempts, 1);
      expect(job.compressionPreset, CompressionPreset.higherQuality);
      expect(jsonEncode(job.request.toJson()), request);
      final artifact = await fixture.jobs.readResult(job.id);
      expect(artifact.request, reviewed.request.toJson());
      expect(fixture.engine.sampleCount, 1);
      expect(fixture.engine.videoCount, 1);
      expect(await source.input.file.readAsBytes(), originalBytes);
    } finally {
      await fixture.dispose();
    }
  });
}
