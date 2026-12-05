import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_heading.dart';
import '../queue/card_surface.dart';
import '../queue/now_card.dart';
import '../queue/queue_thumbnail.dart';
import 'job_labels.dart';

/// The Queue tab's content: the running conversion, jobs that need a decision
/// and the latest finished results. Stage 1 has one running job at most.
class JobActivity extends StatelessWidget {
  const JobActivity({super.key, required this.session, required this.onOpen});
  final ConverterSession session;

  /// Called with a job id, or null for the running conversion.
  final ValueChanged<String?> onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final records = [...session.jobs.records]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final current = session.isConverting ? session.currentJob : null;
    final attention = records
        .where(
          (job) =>
              (job.canRestart || job.state == JobState.ready) &&
              job.id != current?.id,
        )
        .take(5)
        .toList();
    final done = records
        .where(
          (job) => job.state == JobState.completed && job.id != current?.id,
        )
        .take(3)
        .toList();
    if (!session.isConverting && attention.isEmpty && done.isEmpty) {
      return const _EmptyQueue();
    }
    Widget heading(String text, {bool first = false}) => Padding(
      padding: EdgeInsets.only(top: first ? 0 : 24, bottom: 8),
      child: PageHeading(text, style: theme.textTheme.titleMedium),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (session.isConverting) ...[
          PageHeading('Now', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          NowCard(
            session: session,
            job: session.currentJob,
            stopLabel: 'Stop',
            progressLabel: session.currentJob == null
                ? 'Preparing conversion'
                : jobStage(session.currentJob!.state),
            onTap: () => onOpen(null),
          ),
        ] else if (attention.isEmpty)
          Text(
            'Nothing is converting right now.',
            style: theme.textTheme.bodyLarge,
          ),
        if (attention.isNotEmpty) ...[
          heading('Needs attention', first: !session.isConverting),
          for (final job in attention)
            _ActivityRow(
              job: job,
              icon: job.state == JobState.ready
                  ? Icons.play_circle_outline
                  : Icons.warning_amber_rounded,
              title: jobName(session, job),
              subtitle: jobStage(job.state),
              onTap: () async {
                if (session.hasPreemptibleThumbnail) {
                  await session.stopLibraryThumbnail();
                }
                if (!context.mounted || session.isBusy) return;
                onOpen(job.id);
              },
            ),
        ],
        if (done.isNotEmpty) ...[
          heading('Done'),
          for (final job in done)
            _ActivityRow(
              job: job,
              icon: Icons.check_circle_outline,
              title: jobName(session, job),
              subtitle:
                  '${mediaSize(job.resultBytes ?? 0)} · ${jobOutcomeLabel(job)}',
              onTap: () async {
                if (session.hasPreemptibleThumbnail) {
                  await session.stopLibraryThumbnail();
                }
                if (!context.mounted || session.isBusy) return;
                onOpen(job.id);
              },
            ),
          const SizedBox(height: 8),
          Text(
            'See all in Library',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

class _EmptyQueue extends StatelessWidget {
  const _EmptyQueue();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        const SizedBox(height: 48),
        Icon(
          Icons.playlist_play,
          size: 48,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(height: 16),
        Semantics(
          header: true,
          child: Text(
            'Nothing in the queue',
            style: theme.textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Files you convert show here while they run.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({
    required this.job,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });
  final JobRecord job;
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: MergeSemantics(
        child: Semantics(
          button: true,
          child: CardSurface(
            radius: 16,
            child: InkWell(
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 64),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      QueueThumbnail(
                        job: job,
                        size: job.state == JobState.completed ? 40 : 32,
                        icon: icon,
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: theme.textTheme.titleSmall,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              subtitle,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        Icons.chevron_right,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ).nativeUiId(NativeUiIds.job(job.id, 'queue-open'));
  }
}
