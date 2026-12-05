import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/library/library_model.dart';
import 'package:video_converter/features/library/library_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

void main() {
  for (final entry in [
    (input: 'Original.wav', audio: AudioTarget.m4a, output: 'Original.m4a'),
    (input: 'Interview.mov', audio: AudioTarget.mp3, output: 'Interview.mp3'),
    (input: 'Holiday.mov', audio: null, output: 'Holiday.mp4'),
  ]) {
    testWidgets('Library names ${entry.input} by its ${entry.output} output', (
      tester,
    ) async {
      late SessionFixture f;
      await tester.runAsync(() async {
        f = await SessionFixture.create();
        f.input.displayName = entry.input;
        if (entry.input.endsWith('.wav')) {
          f.engine.onProbe = (_) async => const MediaInfo(
            format: 'wav',
            duration: Duration(seconds: 102),
            streams: [MediaStreamInfo(type: 'audio', codec: 'pcm_s16le')],
          );
        }
        await f.session.acquire(InputKind.files);
        final capabilities = await f.engine.initialize();
        if (entry.audio case final target?) {
          await f.session.convertAudio(
            AudioConversionPlan.create(
              source: f.session.source!,
              capabilities: capabilities,
              target: target,
            ),
          );
        } else {
          await f.session.convertVideo(
            ConversionPlan.mp4(
              source: f.session.source!,
              capabilities: capabilities,
              encoder: VideoEncoder.mediaCodec,
            ),
          );
        }
      });
      final job = f.session.jobs.records.single;
      final before = job.toJson();
      expect(job.state, JobState.completed);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: LibraryPage(
              session: f.session,
              active: false,
              onReload: () {},
              onOpen: (_) {},
              onSelectTask: (_) {},
              onAddMedia: (_) {},
            ),
          ),
        );
        expect(find.text(entry.output), findsOneWidget);
        expect(find.text(entry.input), findsNothing);
        expect(f.session.jobDisplayName(job), entry.input);
        expect(f.session.jobs.records.single.toJson(), before);

        // A saved, user-chosen alias takes precedence over the default stem.
        await tester.runAsync(() async {
          await f.session.renameResult(
            jobId: job.id,
            resultSha256: job.resultSha256!,
            reviewedName: 'My-chosen-name.${entry.output.split('.').last}',
            extension: entry.output.split('.').last,
            expectedRevision: null,
          );
        });
        final alias = 'My-chosen-name.${entry.output.split('.').last}';
        for (var i = 0; i < 150 && find.text(alias).evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 1)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(find.text(alias), findsOneWidget);
        expect(find.text(entry.output), findsNothing);
        expect(f.session.jobDisplayName(job), entry.input);
        expect(f.session.jobs.records.single.toJson(), before);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(f.dispose);
      }
    });
  }

  test('unfinished rows retain the original name even with an old result path', () {
    final now = DateTime.utc(2026, 10, 20);
    final job = JobRecord(
      id: 'job-name-regression',
      createdAt: now,
      updatedAt: now,
      request: const JobRequest.audio(AudioTarget.m4a),
      inputPath: 'inputs/import-case/source.media',
      sourceBytes: 4,
      sourceSha256: 'a' * 64,
      state: JobState.interrupted,
      resultPath: 'results/job-name-regression/result-abcdef/result.m4a',
    );
    expect(libraryDefaultName(job, 'Original.wav'), 'Original.wav');
    expect(
      libraryDefaultName(job.update(state: JobState.completed), 'Original.wav'),
      'Original.m4a',
    );
    expect(
      libraryDefaultName(
        job.update(state: JobState.completed, clearResultReference: true),
        'Original.wav',
      ),
      'Original.wav',
    );
  });
}
