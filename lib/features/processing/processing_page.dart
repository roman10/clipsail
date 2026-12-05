import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../shared/review_page_route.dart';

import '../../app/converter_session.dart';
import '../../app/launch_features.dart';
import '../../jobs/job_record.dart';
import '../../storage/input_retention_store.dart';
import '../../media/media_types.dart';
import '../../shared/media_labels.dart';
import '../configure/configure_page.dart';
import '../configure/conversion_plan.dart';
import '../configure/audio_conversion_plan.dart';
import '../../shared/widgets/page_content.dart';
import '../../shared/widgets/page_heading.dart';
import '../../shared/widgets/media_edit_summary.dart';
import '../queue/card_surface.dart';
import '../../shared/widgets/confirm_dialog.dart';
import '../queue/now_card.dart';
import 'job_labels.dart';
import '../results/result_page.dart';

export '../queue/now_card.dart' show processingPolicyMessage;

class ProcessingPage extends StatelessWidget {
  const ProcessingPage({super.key, required this.session, this.jobId});
  final ConverterSession session;
  final String? jobId;

  static Future<void> start(
    BuildContext context,
    ConverterSession session,
    ConversionPlan plan,
  ) async {
    final running = session.convertVideo(plan);
    Navigator.of(context).pushReplacement<void, void>(
      MaterialPageRoute(builder: (_) => ProcessingPage(session: session)),
    );
    await running;
  }

  static Future<void> startAudio(
    BuildContext context,
    ConverterSession session,
    AudioConversionPlan plan,
  ) async {
    final running = session.convertAudio(plan);
    Navigator.of(context).pushReplacement<void, void>(
      MaterialPageRoute(builder: (_) => ProcessingPage(session: session)),
    );
    await running;
  }

  Future<void> _differentSettings(BuildContext context, JobRecord job) async {
    await session.reviewJobInput(job.id);
    if (!context.mounted) return;
    if (session.acquisition != AcquisitionState.ready) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(session.message ?? 'Select the original file again.'),
        ),
      );
      return;
    }
    Navigator.of(context).pushReplacement<void, void>(
      reviewPageRoute<void>(
        context: context,
        builder: (configureContext) => ConfigurePage(
          session: session,
          compression: true,
          onStart: (plan) => start(configureContext, session, plan),
        ),
      ),
    );
  }

  Future<void> _largerAlternative(BuildContext context, JobRecord job) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Use the larger result?',
      message:
          'This file is ${mediaSize(job.oversizedBytes!)}. It exceeds your ${mediaSize(job.request.videoSettings!.targetBytes!)} limit. You can view or export it, but it does not meet the requested size.',
      keepLabel: 'Not now',
      confirmLabel: 'View larger alternative',
    );
    if (confirmed == true && context.mounted) {
      Navigator.of(context).push<void>(
        reviewPageRoute<void>(
          context: context,
          builder: (_) =>
              ResultPage(session: session, jobId: job.id, oversized: true),
        ),
      );
    }
  }

  Future<void> _restart(BuildContext context, JobRecord job) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Restart from the beginning?',
      message: 'Use the saved input copy and the same settings. A completed export will never be retried automatically.',
      keepLabel: 'Not now',
      confirmLabel: 'Restart',
    );
    if (confirmed == true) await session.restartJob(job.id);
  }

  String _description(JobRecord? job) {
    if (job == null) {
      return session.conversionMessage ??
          'This conversion record is no longer available.';
    }
    if (job.state == JobState.completed) {
      return 'Your verified result is kept in this app. Your original is unchanged.';
    }
    if (!LaunchFeatures.allows(job.request)) {
      return const MediaFailure(MediaError.targetSizeUnavailable).message;
    }
    if (session.retainedInputStatus(job)?.expired == true) {
      return 'The retained input is no longer available for restarting. Your original is unchanged.';
    }
    if (job.state == JobState.interrupted) {
      return 'The previous attempt did not finish. Nothing restarts automatically. You can restart using the retained input copy.';
    }
    if (session.currentJob?.id == job.id && session.conversionMessage != null) {
      return session.conversionMessage!;
    }
    return job.error == null
        ? 'This saved conversion is available for an explicit new attempt.'
        : MediaFailure(job.error!).message;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final job = jobId == null
          ? session.currentJob
          : session.jobs.retainedRecords
                .where((job) => job.id == jobId)
                .firstOrNull;
      final busy =
          session.isConverting &&
          (jobId == null || jobId == session.currentJob?.id);
      final canceling = busy && session.isCancelingConversion;
      final targetMissed = job?.error == MediaError.targetUnreachable;
      final retention = job == null ? null : session.retainedInputStatus(job);
      final inputExpired = retention?.expired == true;
      final requestAllowed = job == null || LaunchFeatures.allows(job.request);
      final title = canceling
          ? 'Stopping safely…'
          : job == null
          ? busy
                ? 'Preparing conversion'
                : 'Conversion needs attention'
          : targetMissed
          ? 'Size limit not met'
          : busy &&
                session.jobs.isCorrectionPass &&
                job.state == JobState.processing
          ? 'Adjusting size · final attempt'
          : jobStage(job.state);
      final theme = Theme.of(context);
      return Scaffold(
        appBar: AppBar(title: const Text('Your conversion')),
        body: SafeArea(
          child: PageContent(
            children: [
              const SizedBox(height: 8),
              PageHeading(
                title,
                liveRegion: true,
                style: theme.textTheme.headlineMedium,
              ).nativeUiId(NativeUiIds.processingRoute),
              if (session.isAcquiring) ...[
                const SizedBox(height: 16),
                const LinearProgressIndicator(
                  semanticsLabel: 'Checking retained input',
                ),
                const Text('Checking the retained input before new settings…'),
                TextButton(
                  onPressed: session.cancelAcquisition,
                  child: const Text('Cancel input review'),
                ),
              ],
              if (job != null) MediaEditSummary(edits: job.request.edits),
              const SizedBox(height: 16),
              if (busy)
                NowCard(
                  session: session,
                  job: job,
                  stopLabel: 'Cancel conversion',
                  progressLabel: title,
                  percentLabel: (percent) => '$percent% of processing',
                )
              else
                _StatusCard(
                  session: session,
                  job: job,
                  description: _description(job),
                  retention: retention,
                  targetMissed: targetMissed,
                ),
              if (!busy) ...[
                if (job != null &&
                    (targetMissed || !requestAllowed) &&
                    job.state != JobState.completed &&
                    job.state != JobState.deleted) ...[
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: session.isBusy || inputExpired
                        ? null
                        : () => _differentSettings(context, job),
                    child: const Text('Try different settings'),
                  ),
                  if (job.oversizedPath != null) ...[
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: session.isBusy
                          ? null
                          : () => _largerAlternative(context, job),
                      child: const Text('Use larger result'),
                    ),
                  ],
                ],
                if (job?.state == JobState.completed) ...[
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: session.isBusy
                        ? null
                        : () => Navigator.of(context)
                              .pushReplacement<void, void>(
                                reviewPageRoute<void>(
                                  context: context,
                                  builder: (context) => ResultPage(
                                    session: session,
                                    jobId: job!.id,
                                  ),
                                ),
                              ),
                    child: const Text('View result'),
                  ).nativeUiId(NativeUiIds.job(job?.id, 'view-result')),
                ],
                if (job != null &&
                    (job.canRestart || job.state == JobState.ready) &&
                    requestAllowed &&
                    !inputExpired) ...[
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: session.isBusy
                        ? null
                        : () => _restart(context, job),
                    child: const Text('Restart conversion'),
                  ).nativeUiId(NativeUiIds.job(job.id, 'restart')),
                ],
              ],
              const SizedBox(height: 24),
              TextButton(
                onPressed: () =>
                    Navigator.of(context).popUntil((route) => route.isFirst),
                child: const Text('Back to Library'),
              ).nativeUiId(NativeUiIds.job(job?.id, 'back')),
              if (busy)
                const Text(
                  'Your conversion stays available in Library and Queue.',
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// The processing route's card for a job that is not running: what happened
/// and what the retained input allows.
class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.session,
    required this.job,
    required this.description,
    required this.retention,
    required this.targetMissed,
  });
  final ConverterSession session;
  final JobRecord? job;
  final String description;
  final InputRetentionStatus? retention;
  final bool targetMissed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final job = this.job;
    final name = job == null ? null : session.inputDisplayName(job);
    return CardSurface(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TypeTile(
                  icon: job == null
                      ? Icons.error_outline
                      : job.state == JobState.completed
                      ? Icons.check_circle_outline
                      : job.canRestart || job.state == JobState.failed
                      ? Icons.warning_amber_rounded
                      : jobTask(job).icon,
                ),
                if (job != null) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (name != null)
                          Text(
                            name,
                            style: theme.textTheme.titleMedium,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        Text(
                          jobLabel(job),
                          style: name == null
                              ? theme.textTheme.titleMedium
                              : theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 16),
            Text(description).nativeUiId(
              NativeUiIds.jobState(job?.id, job?.state.name ?? 'unavailable'),
            ),
            if (retention != null &&
                (job!.canRestart || job.state == JobState.ready)) ...[
              const SizedBox(height: 12),
              Text(inputRetentionMessage(retention!)),
            ],
            if (job != null &&
                targetMissed &&
                job.state != JobState.completed &&
                job.state != JobState.deleted) ...[
              const SizedBox(height: 12),
              Text(
                'Requested limit: ${mediaSize(job.request.videoSettings!.targetBytes!)}',
              ),
              if (job.oversizedBytes != null)
                Text(
                  'Measured result: ${mediaSize(job.oversizedBytes!)} · exceeds the limit',
                ),
              const Text(
                'Choose a quality level for a new job. Your original is unchanged.',
              ),
            ],
          ],
        ),
      ),
    ).nativeUiId(NativeUiIds.job(job?.id, 'status'), mergeDescendants: false);
  }
}
