import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/library/library_model.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_types.dart';
import 'package:video_converter/media/video_plan.dart';
import 'package:video_converter/platform/export_name.dart';

JobRecord _job({CompressionPreset? preset, bool audio = false}) {
  final now = DateTime.utc(2026, 12, 8);
  return JobRecord(
    id: 'job-name',
    createdAt: now,
    updatedAt: now,
    request: audio
        ? const JobRequest.audio(AudioTarget.m4a)
        : const JobRequest.video(VideoSettings()),
    inputPath: 'inputs/import-case/source.media',
    sourceBytes: 4,
    sourceSha256: 'a' * 64,
    state: JobState.completed,
    compressionPreset: preset,
  );
}

void main() {
  const input = 'clipsail-addmedia-synthetic-20261206.mp4';

  test('Make smaller adds -smaller when the name would equal the original', () {
    final name = defaultResultName(
      _job(preset: CompressionPreset.smaller),
      input,
      'mp4',
    );
    expect(name, 'clipsail-addmedia-synthetic-20261206-smaller.mp4');
    expect(name, isNot(input));
  });

  test('other compression levels add -compressed', () {
    expect(
      defaultResultName(
        _job(preset: CompressionPreset.balanced),
        'a.mp4',
        'mp4',
      ),
      'a-compressed.mp4',
    );
  });

  test('Convert to MP4 of an mp4 adds -converted, case-insensitively', () {
    expect(defaultResultName(_job(), 'Clip.MP4', 'mp4'), 'Clip-converted.mp4');
  });

  test('a changed extension needs no suffix', () {
    expect(defaultResultName(_job(), 'Holiday.mov', 'mp4'), 'Holiday.mp4');
    expect(
      defaultResultName(_job(audio: true), 'Interview.mp4', 'm4a'),
      'Interview.m4a',
    );
  });

  test('audio kept in the same format is suffixed', () {
    expect(
      defaultResultName(_job(audio: true), 'Song.m4a', 'm4a'),
      'Song-converted.m4a',
    );
  });

  test('the suffixed default survives export-name normalization', () {
    final name = defaultResultName(
      _job(preset: CompressionPreset.smaller),
      input,
      'mp4',
    );
    expect(ExportName.normalize(name, 'mp4'), name);
  });

  test('libraryDefaultName applies it only to completed results', () {
    final done = _job(preset: CompressionPreset.smaller)
        .update(resultPath: 'results/job-name/result-abcdef/result.mp4');
    expect(libraryDefaultName(done, input), endsWith('-smaller.mp4'));
    expect(
      libraryDefaultName(done.update(state: JobState.interrupted), input),
      input,
    );
  });
}
