import '../../jobs/job_record.dart';
import '../../l10n/app_strings.dart';

String jobLabel(JobRecord job, [AppStrings strings = const AppStrings({})]) =>
    job.request.operation == JobOperation.audio
    ? strings.message('Audio conversion · {0}', [
        job.request.audioTarget!.extension.toUpperCase(),
      ])
    : job.request.videoSettings?.targetBytes != null
    ? strings.message('Target-size compression')
    : job.compressionPreset != null
    ? strings.message('Video compression · {0}', [
        strings.message(job.compressionPreset!.label),
      ])
    : strings.message('Video conversion');

String jobStage(JobState state) => switch (state) {
  JobState.ready => 'Ready to start',
  JobState.inspecting => 'Inspecting media',
  JobState.processing => 'Processing media',
  JobState.validating => 'Verifying result',
  JobState.completed => 'Conversion complete',
  JobState.canceled => 'Conversion canceled',
  JobState.failed => 'Conversion needs attention',
  JobState.interrupted => 'Conversion interrupted',
  JobState.deleted => 'App result deleted',
};
