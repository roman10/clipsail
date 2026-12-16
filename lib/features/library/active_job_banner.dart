import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../queue/queue_record.dart';
import '../processing/job_labels.dart';
import 'library_model.dart';
import '../../l10n/app_strings.dart';

/// Active or waiting work. Navigation only: never starts or continues a queue.
class ActiveJobBanner extends StatelessWidget {
  const ActiveJobBanner({
    super.key,
    required this.session,
    required this.onOpen,
  });
  final ConverterSession session;
  final VoidCallback? onOpen;

  String _title(BuildContext context, JobRecord? job) {
    if (job == null) return context.tr('Preparing conversion');
    final label = session.inputDisplayName(job);
    if (label == null) return jobLabel(job, AppStrings.of(context));
    return isAudioJob(job)
        ? context.tr('Extracting audio from {0}', [label])
        : isCompressionJob(job)
        ? context.tr('Making {0} smaller', [label])
        : context.tr('Converting {0}', [label]);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final runningId = session.queue.isRunning
        ? session.queue.record?.members
              .where((member) => member.state == QueueMemberState.running)
              .firstOrNull
              ?.jobId
        : null;
    final job = session.isConverting
        ? session.currentJob
        : session.jobs.records.where((job) => job.id == runningId).firstOrNull;
    final active = session.activeWorkCount > 0;
    final waiting = session.waitingQueueCount;
    final canceling =
        session.isCancelingConversion ||
        (session.queue.isRunning && session.jobs.isStopping);
    final fraction =
        !canceling &&
            job?.state == JobState.processing &&
            session.jobs.hasProgress
        ? math.min(.99, session.jobs.progress)
        : null;
    final title = !active
        ? waiting == 1
              ? context.tr('1 file waiting')
              : context.tr('{0} files waiting', [waiting])
        : canceling
        ? context.tr('Stopping safely…')
        : _title(context, job);
    return Material(
      key: const ValueKey('active-job'),
      color: colors.inverseSurface,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        button: onOpen != null,
        child: InkWell(
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: text.titleSmall?.copyWith(
                          color: colors.onInverseSurface,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (active) ...[
                        const SizedBox(height: 6),
                        LinearProgressIndicator(
                          value: fraction,
                          semanticsLabel: title,
                          color: colors.inversePrimary,
                          backgroundColor: colors.onInverseSurface.withValues(
                            alpha: .24,
                          ),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Text(
                        !active
                            ? session.queue.isRunning
                                  ? context.tr('View queue')
                                  : context.tr(
                                      'Review queue · Nothing starts automatically',
                                    )
                            : _progressAction(context, waiting, fraction),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall?.copyWith(
                          color: colors.onInverseSurface.withValues(alpha: .78),
                        ),
                      ),
                    ],
                  ),
                ),
                ExcludeSemantics(
                  child: Icon(
                    Icons.chevron_right,
                    color: colors.onInverseSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _progressAction(BuildContext context, int waiting, double? fraction) {
  final action = fraction == null
      ? context.tr('View progress')
      : context.tr('{0}% · View progress', [(fraction * 100).floor()]);
  return waiting > 0
      ? context.tr('{0} more waiting · {1}', [waiting, action])
      : action;
}
