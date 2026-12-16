import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_heading.dart';
import '../../shared/widgets/section_header_row.dart';
import '../queue/now_card.dart';
import '../queue/queue_row.dart';
import '../queue/queue_thumbnail.dart';
import 'job_labels.dart';
import '../../l10n/app_strings.dart';

/// The Queue tab's content: the running conversion, jobs that need a decision
/// and the latest finished results. Stage 1 has one running job at most.
class JobActivity extends StatelessWidget {
  const JobActivity({
    super.key,
    required this.session,
    required this.onOpen,
    this.onShowLibrary,
  });
  final ConverterSession session;

  /// Switches to the Library tab; the links that need it are hidden when null.
  final VoidCallback? onShowLibrary;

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
      return _EmptyQueue(onShowLibrary: onShowLibrary);
    }
    Widget heading(String text, {bool first = false}) => Padding(
      padding: EdgeInsets.only(top: first ? 0 : 24, bottom: 8),
      child: PageHeading(text, style: theme.textTheme.titleMedium),
    );
    Future<void> open(String id) async {
      if (session.hasPreemptibleThumbnail) {
        await session.stopLibraryThumbnail();
      }
      if (!context.mounted || session.isBusy) return;
      onOpen(id);
    }

    final chevron = Icon(
      Icons.chevron_right,
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (session.isConverting) ...[
          PageHeading(context.tr('Now'), style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          NowCard(
            session: session,
            job: session.currentJob,
            stopLabel: context.tr('Stop'),
            progressLabel: session.currentJob == null
                ? context.tr('Preparing conversion')
                : context.tr(jobStage(session.currentJob!.state)),
            onTap: () => onOpen(null),
            showPolicy: false,
          ),
          const SizedBox(height: 12),
          QueueBanner(
            text: context.trComposed(nowStatusMessage(session)),
            identifier: NativeUiIds.job(session.currentJob?.id, 'policy'),
          ),
        ] else if (attention.isEmpty)
          Text(
            context.tr('Nothing is converting right now.'),
            style: theme.textTheme.bodyLarge,
          ),
        if (attention.isNotEmpty) ...[
          heading(context.tr('Needs attention'), first: !session.isConverting),
          QueueRowGroup(
            count: attention.length,
            builder: (context, position) {
              final job = attention[position.index];
              return QueueRow(
                position: position,
                leading: QueueThumbnail(
                  job: job,
                  size: 36,
                  icon: job.state == JobState.ready
                      ? Icons.play_circle_outline
                      : Icons.warning_amber_rounded,
                ),
                title: jobName(context, session, job),
                subtitle: context.tr(jobStage(job.state)),
                trailing: [chevron],
                onTap: () => open(job.id),
                identifier: NativeUiIds.job(job.id, 'queue-open'),
              );
            },
          ),
        ],
        if (done.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.only(top: 24, bottom: 8),
            child: SectionHeaderRow(
              title: context.tr('Recent'),
              style: theme.textTheme.titleMedium,
              action: onShowLibrary == null
                  ? null
                  : TextButton(
                      onPressed: onShowLibrary,
                      child: Text(context.tr('See all in Library')),
                    ),
            ),
          ),
          QueueRowGroup(
            count: done.length,
            builder: (context, position) {
              final job = done[position.index];
              return QueueRow(
                position: position,
                leading: QueueThumbnail(
                  job: job,
                  size: 40,
                  icon: job.request.operation == JobOperation.audio
                      ? Icons.music_note
                      : Icons.check_circle_outline,
                ),
                title: jobName(context, session, job),
                subtitle:
                    '${mediaSize(job.resultBytes ?? 0, context.numbers)} · ${context.tr(jobOutcomeLabel(job))}',
                trailing: [chevron],
                onTap: () => open(job.id),
                identifier: NativeUiIds.job(job.id, 'queue-open'),
              );
            },
          ),
        ],
      ],
    );
  }
}

class _EmptyQueue extends StatelessWidget {
  const _EmptyQueue({this.onShowLibrary});
  final VoidCallback? onShowLibrary;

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
            context.tr('Nothing converting'),
            style: theme.textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          context.tr(
            'Choose one file or a batch of up to 20. They line up here and run one at a time.',
          ),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
          textAlign: TextAlign.center,
        ),
        if (onShowLibrary != null) ...[
          const SizedBox(height: 16),
          FilledButton(
            onPressed: onShowLibrary,
            child: Text(context.tr('Choose files')),
          ),
        ],
      ],
    );
  }
}
