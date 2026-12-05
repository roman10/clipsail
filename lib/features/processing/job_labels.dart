import '../../jobs/job_record.dart';

String jobLabel(JobRecord job) => job.request.operation == JobOperation.audio
    ? 'Audio conversion · ${job.request.audioTarget!.extension.toUpperCase()}'
    : job.request.videoSettings?.targetBytes != null
    ? 'Target-size compression'
    : job.compressionPreset != null
    ? 'Video compression · ${job.compressionPreset!.label}'
    : 'Video conversion';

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
