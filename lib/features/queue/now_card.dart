import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../app/conversion_task.dart';
import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../platform/processing_lifecycle.dart';
import '../processing/job_labels.dart';
import 'card_surface.dart';
import 'queue_thumbnail.dart';
import '../../shared/widgets/confirm_dialog.dart';

/// What the user asked for, derived from the persisted request only.
ConversionTask jobTask(JobRecord job) =>
    job.request.operation == JobOperation.audio
    ? ConversionTask.audio
    : job.request.videoSettings?.targetBytes != null ||
          job.compressionPreset != null
    ? ConversionTask.compress
    : ConversionTask.video;

/// Present-tense action for a running job, e.g. 'Making smaller'.
String jobActionLabel(JobRecord job) => switch (jobTask(job)) {
  ConversionTask.compress => 'Making smaller',
  ConversionTask.video => 'Converting to MP4',
  ConversionTask.audio => 'Extracting audio',
};

/// Past-tense outcome for a finished job, e.g. 'Made smaller'. Compression
/// can produce a larger file, so it only claims what the sizes show.
String jobOutcomeLabel(JobRecord job) => switch (jobTask(job)) {
  ConversionTask.compress
      when (job.resultBytes ?? job.sourceBytes) < job.sourceBytes =>
    'Made smaller',
  ConversionTask.compress || ConversionTask.video => 'Converted to MP4',
  ConversionTask.audio => 'Audio extracted',
};

/// The original file name while its staged input is retained, else the job
/// label that Phase 1 always showed.
String jobName(ConverterSession session, JobRecord job) =>
    session.inputDisplayName(job) ?? jobLabel(job);

/// Progress of the running job, or null when only an indeterminate indicator
/// is honest (inspecting, validating, stopping or no usable engine value).
/// It never reaches 1 before validation finishes.
double? conversionFraction(ConverterSession session, JobRecord? job) =>
    (session.isConverting || session.queue.isRunning) &&
        !session.isCancelingConversion &&
        !session.jobs.isStopping &&
        job?.state == JobState.processing &&
        session.jobs.hasProgress
    ? math.min(.99, session.jobs.progress)
    : null;

String processingPolicyMessage(ProcessingPolicy? policy) => switch (policy) {
  null => 'Preparing processing. Keep this app open until conversion starts.',
  ProcessingPolicy.foregroundOnly => 'Keep this app open. Leaving it stops processing safely; you can restart from the beginning.',
  ProcessingPolicy.foregroundService => 'Processing can continue when you leave this app, subject to system limits. If it stops, reopen the app and restart.',
  ProcessingPolicy.continuedProcessing => 'The system has allowed this conversion to continue when you leave the app. It may still stop; reopen the app to review or restart.',
};

/// The one confirmation and cancel path for a running conversion. The Queue
/// tab and the processing route both call it.
Future<void> confirmCancelConversion(
  BuildContext context,
  ConverterSession session,
) async {
  final confirmed = await showConfirmDialog(
    context,
    title: 'Cancel this conversion?',
    message: 'Your original and earlier results will be kept. Processing may take a moment to stop safely.',
    keepLabel: 'Keep processing',
    confirmLabel: 'Stop conversion',
  );
  if (confirmed == true) await session.cancelConversion();
}

/// The running conversion: what it is, how far along, the named steps and a
/// way to stop it. Steps map only the existing job states: inspecting,
/// processing and validating.
class NowCard extends StatelessWidget {
  const NowCard({
    super.key,
    required this.session,
    required this.job,
    required this.stopLabel,
    required this.progressLabel,
    this.percentLabel = _percent,
    this.onTap,
    this.onStop,
  });
  final ConverterSession session;

  /// Null while the job record is still being created.
  final JobRecord? job;
  final String stopLabel, progressLabel;
  final String Function(int percent) percentLabel;

  /// Makes the summary part of the card a button; the stop button stays apart.
  final VoidCallback? onTap;

  /// Durable queues retain their existing member-specific cancel operation.
  /// Single-file callers keep the confirmed conversion cancel path.
  final VoidCallback? onStop;

  static String _percent(int value) => '$value%';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final job = this.job;
    final canceling =
        session.isCancelingConversion ||
        (session.queue.isRunning && session.jobs.isStopping);
    final fraction = conversionFraction(session, job);
    final task = job == null ? null : jobTask(job);
    final step = switch (job?.state) {
      JobState.processing => 1,
      JobState.validating => 2,
      _ => 0,
    };
    final action = job == null ? 'Getting ready' : jobActionLabel(job);
    final labels = [
      ('Checking the file', 'File checked'),
      task == ConversionTask.audio
          ? ('Extracting audio', 'Audio extracted')
          : ('Converting', 'Converted'),
      ('Checking the result plays', 'Result checked'),
    ];
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (job == null)
              TypeTile(icon: Icons.hourglass_top, size: 52)
            else
              QueueThumbnail(
                job: job,
                size: 52,
                icon: task?.icon ?? Icons.video_file_outlined,
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    job == null ? 'Preparing your file' : jobName(session, job),
                    style: theme.textTheme.titleMedium,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    canceling
                        ? '$action · Stopping'
                        : '$action · Step ${step + 1} of 3',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        LinearProgressIndicator(
          value: fraction,
          semanticsLabel: progressLabel,
          minHeight: 8,
          borderRadius: BorderRadius.circular(4),
        ).nativeUiId(NativeUiIds.job(job?.id, 'progress')),
        if (fraction != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              percentLabel((fraction * 100).floor()),
              style: theme.textTheme.titleSmall,
            ).nativeUiId(NativeUiIds.job(job?.id, 'progress-text')),
          ),
        const SizedBox(height: 12),
        for (var i = 0; i < labels.length; i++)
          _StepRow(
            label: i < step ? labels[i].$2 : labels[i].$1,
            status: i < step
                ? _StepStatus.done
                : i == step
                ? _StepStatus.current
                : _StepStatus.waiting,
          ),
      ],
    );
    return CardSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (onTap == null)
            Padding(padding: const EdgeInsets.all(16), child: summary)
          else
            Semantics(
              explicitChildNodes: true,
              child: Semantics(
                identifier: NativeUiIds.job(job?.id, 'open-processing'),
                button: true,
                child: InkWell(
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: summary,
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  canceling
                      ? 'Waiting for processing to stop safely. Your original is unchanged.'
                      : processingPolicyMessage(session.jobs.processingPolicy),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ).nativeUiId(NativeUiIds.job(job?.id, 'policy')),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: canceling
                      ? null
                      : onStop ??
                            () => confirmCancelConversion(context, session),
                  child: Text(stopLabel),
                ).nativeUiId(NativeUiIds.job(job?.id, 'stop')),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _StepStatus { done, current, waiting }

class _StepRow extends StatelessWidget {
  const _StepRow({required this.label, required this.status});
  final String label;
  final _StepStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final icon = switch (status) {
      _StepStatus.done => Icons.check_circle,
      _StepStatus.current => Icons.radio_button_checked,
      _StepStatus.waiting => Icons.radio_button_unchecked,
    };
    final spoken = switch (status) {
      _StepStatus.done => 'done',
      _StepStatus.current => 'in progress',
      _StepStatus.waiting => 'waiting',
    };
    return Semantics(
      container: true,
      label: '$label, $spoken',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              size: 20,
              color: status == _StepStatus.waiting
                  ? scheme.onSurfaceVariant
                  : scheme.primary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: status == _StepStatus.waiting
                      ? scheme.onSurfaceVariant
                      : scheme.onSurface,
                  fontWeight: status == _StepStatus.current
                      ? FontWeight.w600
                      : null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
