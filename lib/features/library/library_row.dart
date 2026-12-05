import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../jobs/job_record.dart';
import '../../media/media_types.dart';
import '../../shared/media_labels.dart';
import '../../storage/input_retention_store.dart';
import '../processing/job_labels.dart';
import 'library_model.dart';

/// One saved job in the Library: type icon, name, size and status, plus its
/// manage menu. The whole row opens the job; the menu keeps the existing
/// remove, delete, restore and finish actions.
class LibraryRow extends StatelessWidget {
  const LibraryRow({
    super.key,
    required this.job,
    this.grid = false,
    this.thumbnail,
    required this.name,
    this.retention,
    required this.disabled,
    required this.onOpen,
    required this.onAction,
  });
  final JobRecord job;
  final bool grid;
  final Uint8List? thumbnail;
  final String name;
  final InputRetentionStatus? retention;
  final bool disabled;
  final VoidCallback onOpen;
  final ValueChanged<String> onAction;

  String? get _daysLeft {
    final status = retention;
    if (status == null || status.expired) return null;
    final remaining = status.expiresAt.difference(DateTime.now());
    if (remaining.isNegative) return null;
    final days = (remaining.inHours / 24).ceil();
    return days <= 1 ? 'less than a day left' : '$days days left';
  }

  String get _status {
    String restart(String lead, String action) {
      if (retention?.expired == true) return '$lead · input expired';
      final left = _daysLeft;
      return '$lead · $action${left == null ? '' : ' · $left'}';
    }

    return switch (job.state) {
      JobState.completed => _completed,
      JobState.ready => 'Ready to start · tap to review',
      JobState.inspecting ||
      JobState.processing ||
      JobState.validating => jobStage(job.state),
      JobState.interrupted => restart('Interrupted', 'tap to restart'),
      JobState.canceled => restart('Canceled', 'tap to restart'),
      JobState.failed => restart('Needs attention', 'tap to review'),
      JobState.deleted => jobStage(job.state),
    };
  }

  String get _completed {
    final result = job.resultBytes;
    if (isAudioJob(job)) return 'audio';
    if (isCompressionJob(job) &&
        result != null &&
        job.sourceBytes > 0 &&
        result < job.sourceBytes) {
      final percent = ((1 - result / job.sourceBytes) * 100).round();
      if (percent >= 1) return '$percent% smaller';
    }
    return 'converted';
  }

  String get _typeLabel => isAudioJob(job)
      ? job.request.audioTarget!.extension.toUpperCase()
      : 'MP4';

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final dateLabel = libraryDate(job.createdAt);
    final problem =
        job.state == JobState.interrupted || job.state == JobState.failed;
    final manageable =
        !disabled && !job.isActive && job.state != JobState.ready;
    final openable =
        job.state != JobState.deleted && (!disabled || job.isActive);
    final size = librarySize(job);
    final subtitle = [if (size != null) mediaSize(size), _status].join(' · ');
    final meta = [
      _typeLabel,
      if (job.actual != null) mediaDuration(job.actual!.duration),
      dateLabel,
    ].join(' · ');
    final detail = [
      if (size == null && job.resultBytes != null)
        'Last output: ${mediaSize(job.resultBytes!)}',
      if (job.oversizedBytes != null)
        'Above-limit alternative: ${mediaSize(job.oversizedBytes!)}',
      if (job.state == JobState.failed &&
          job.error == MediaError.validationFailed)
        'The app-owned output is missing or changed. It cannot be opened as a verified result.',
      if (job.state == JobState.deleted) 'The app result cannot be opened or restarted. External copies were not changed.',
      if (job.resultDeletionPending) 'Private cleanup pending. Remaining files are retained until their authorized deletion can finish safely.',
      if (job.exportState == ExportState.interrupted ||
          job.exportCleanupPending)
        'An external save may have completed. Check its destination before saving again.',
    ];
    final managementMenu = PopupMenuButton<String>(
      key: ValueKey('manage-${job.id}'),
      enabled: manageable,
      tooltip: 'Manage entry: $name from $dateLabel',
      icon: const Icon(Icons.more_vert),
      onSelected: onAction,
      itemBuilder: (_) => [
        PopupMenuItem(
          value: job.historyRemoved ? 'restore' : 'remove',
          child: Text(
            job.historyRemoved ? 'Restore to Library' : 'Remove from Library',
          ),
        ),
        if (job.state != JobState.deleted)
          const PopupMenuItem(
            value: 'delete',
            child: Text('Delete app-owned result'),
          ),
        if (job.resultDeletionPending)
          const PopupMenuItem(
            value: 'finish',
            child: Text('Finish authorized deletion'),
          ),
      ],
    );
    if (grid) {
      return Semantics(
        identifier: 'recent-job-${job.id}',
        container: true,
        explicitChildNodes: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              button: openable,
              child: InkWell(
                key: ValueKey('open-${job.id}'),
                onTap: openable ? onOpen : null,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ExcludeSemantics(
                        child: AspectRatio(
                          aspectRatio: 16 / 9,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: problem
                                  ? colors.errorContainer
                                  : colors.secondaryContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: thumbnail != null
                                ? Image.memory(
                                    thumbnail!,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, _, _) => const Icon(
                                      Icons.movie_outlined,
                                      size: 40,
                                    ),
                                  )
                                : Center(
                                    child: Icon(
                                      isAudioJob(job)
                                          ? Icons.audiotrack_outlined
                                          : Icons.movie_outlined,
                                      size: 40,
                                      color: problem
                                          ? colors.onErrorContainer
                                          : colors.onSecondaryContainer,
                                    ),
                                  ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleMedium,
                      ),
                      Text(
                        subtitle,
                        style: text.bodyMedium?.copyWith(
                          color: problem
                              ? colors.error
                              : colors.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        meta,
                        style: text.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      for (final line in detail)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            line,
                            style: text.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: managementMenu,
            ),
          ],
        ),
      );
    }
    return Semantics(
      identifier: 'recent-job-${job.id}',
      container: true,
      explicitChildNodes: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Semantics(
              button: openable,
              child: InkWell(
                key: ValueKey('open-${job.id}'),
                onTap: openable ? onOpen : null,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 0, 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ExcludeSemantics(
                        child: Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: problem
                                ? colors.errorContainer
                                : colors.secondaryContainer,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            isAudioJob(job)
                                ? Icons.audiotrack_outlined
                                : Icons.movie_outlined,
                            color: problem
                                ? colors.onErrorContainer
                                : colors.onSecondaryContainer,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              style: text.titleMedium,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              subtitle,
                              style: text.bodyMedium?.copyWith(
                                color: problem
                                    ? colors.error
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              meta,
                              style: text.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                            for (final line in detail)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  line,
                                  style: text.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: managementMenu,
          ),
        ],
      ),
    );
  }
}
