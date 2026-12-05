import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../queue/queue_record.dart';
import '../processing/job_labels.dart';
import 'library_model.dart';

/// Active or waiting work. Navigation only: never starts or continues a queue.
class ActiveJobBanner extends StatelessWidget {
  const ActiveJobBanner({
    super.key,
    required this.session,
    required this.onOpen,
  });
  final ConverterSession session;
  final VoidCallback? onOpen;

  String _title(JobRecord? job) {
    if (job == null) return 'Preparing conversion';
    final label = session.inputDisplayName(job);
    if (label == null) return jobLabel(job);
    return isAudioJob(job)
        ? 'Extracting audio from $label'
        : isCompressionJob(job)
        ? 'Making $label smaller'
        : 'Converting $label';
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
        ? '$waiting ${waiting == 1 ? 'file' : 'files'} waiting'
        : canceling
        ? 'Stopping safely…'
        : _title(job);
    return Material(
      key: const ValueKey('active-job'),
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        button: onOpen != null,
        child: InkWell(
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: text.titleSmall,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (active) ...[
                        const SizedBox(height: 8),
                        LinearProgressIndicator(
                          value: fraction,
                          semanticsLabel: title,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Text(
                        !active
                            ? session.queue.isRunning
                                  ? 'View queue'
                                  : 'Review queue · Nothing starts automatically'
                            : '${waiting > 0 ? '$waiting more waiting · ' : ''}${fraction == null ? 'View progress' : '${(fraction * 100).floor()}% · View progress'}',
                        style: text.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                ExcludeSemantics(
                  child: Icon(
                    Icons.chevron_right,
                    color: colors.onSurfaceVariant,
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
