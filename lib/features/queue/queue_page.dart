import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../shared/native_ui_ids.dart';

import '../../shared/review_page_route.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../media/media_engine.dart';
import '../../queue/queue_record.dart';
import '../../shared/media_edit_labels.dart';
import '../results/result_page.dart';
import 'queue_reselect_page.dart';
import 'card_surface.dart';
import 'now_card.dart';
import 'queue_row.dart';
import 'queue_thumbnail.dart';
import 'save_done_action.dart';
import '../processing/job_labels.dart';
import '../../shared/widgets/confirm_dialog.dart';
import '../../shared/widgets/page_heading.dart';
import '../../shared/media_labels.dart';
import '../../l10n/app_strings.dart';

/// Runs one queue mutation with the page's existing guards: the preview
/// thumbnail yields first, a different app operation blocks it, and a
/// replaced session or disposed page drops it.
Future<void> _runQueueAction(
  BuildContext context,
  ConverterSession reviewedSession,
  bool Function() isCurrent,
  Future<void> Function() action,
) async {
  if (!context.mounted || !isCurrent()) return;
  try {
    if (reviewedSession.hasPreemptibleThumbnail) {
      await reviewedSession.stopLibraryThumbnail();
    }
    if (!isCurrent() ||
        (reviewedSession.isBusy && !reviewedSession.queue.isRunning)) {
      return;
    }
    await action();
  } catch (_) {
    if (isCurrent() && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.tr(
              'The queue could not be updated. Your jobs and results were retained.',
            ),
          ),
        ),
      );
    }
  }
}

/// Whether the shown queue has nothing running or waiting.
bool _queueFinished(ConverterSession session) {
  final queue = session.queue.record;
  return queue != null &&
      !session.queue.isRunning &&
      queue.count(QueueMemberState.waiting) == 0 &&
      queue.count(QueueMemberState.running) == 0;
}

/// Confirms, then forgets a finished queue record. Jobs, results, inputs and
/// export journals are never touched; Library keeps every result.
Future<void> _confirmClearFinished(
  BuildContext context,
  ConverterSession reviewed,
  bool Function() isCurrent,
) async {
  final confirmed = await showConfirmDialog(
    context,
    title: context.tr('Clear this finished queue?'),
    message: context.tr('Results stay in Library.'),
    keepLabel: context.tr('Keep'),
    confirmLabel: context.tr('Clear finished'),
  );
  if (confirmed != true || !context.mounted) return;
  await _runQueueAction(context, reviewed, isCurrent, () async {
    if (!_queueFinished(reviewed)) return;
    await reviewed.queue.clearFinished();
  });
}

/// App-bar overflow (three dots) for the batch queue: Cancel queue while work
/// is running or waiting, Clear finished once it is done, each behind its
/// confirmation.
class QueueOverflowMenu extends StatefulWidget {
  const QueueOverflowMenu({super.key, required this.session});
  final ConverterSession session;
  @override
  State<QueueOverflowMenu> createState() => _QueueOverflowMenuState();
}

class _QueueOverflowMenuState extends State<QueueOverflowMenu> {
  Future<void> _cancelAll(BuildContext context) async {
    final reviewed = widget.session;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Cancel this queue?')),
        content: Text(
          context.tr(
            'Stop the current file and cancel waiting files. Completed results are kept.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('Keep queue')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('Cancel queue')),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await _runQueueAction(
        context,
        reviewed,
        () => mounted && identical(widget.session, reviewed),
        reviewed.queue.cancelAll,
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) {
      final session = widget.session;
      final queue = session.queue.record;
      if (queue == null ||
          (session.isConverting && !session.queue.isRunning) ||
          !(session.queue.isRunning ||
              queue.hasWaiting ||
              _queueFinished(session))) {
        return const SizedBox.shrink();
      }
      final active = session.queue.isRunning || queue.hasWaiting;
      return PopupMenuButton<int>(
        onSelected: (value) => value == 0
            ? _cancelAll(context)
            : _confirmClearFinished(
                context,
                widget.session,
                () => mounted && identical(widget.session, session),
              ),
        itemBuilder: (context) => [
          if (active)
            PopupMenuItem<int>(
              value: 0,
              child: Text(context.tr('Cancel queue'))
                  .nativeUiId(NativeUiIds.queue(queue.id, 'cancel')),
            )
          else
            PopupMenuItem<int>(
              value: 1,
              child: Text(context.tr('Clear finished'))
                  .nativeUiId(NativeUiIds.queue(queue.id, 'clear-finished')),
            ),
        ],
      );
    },
  );
}

class QueuePage extends StatefulWidget {
  const QueuePage({super.key, required this.session, this.embedded = false});
  final ConverterSession session;
  final bool embedded;
  @override
  State<QueuePage> createState() => _QueuePageState();
}

class _QueuePageState extends State<QueuePage> {
  ConverterSession get session => widget.session;
  bool _reordering = false;
  bool _showRemoved = false;
  bool _wasActive = false;

  // Waiting order is lightweight durable metadata. It remains editable while
  // this queue owns processing, but never through a different app operation.
  bool get _canEditWaiting =>
      !_reordering &&
      (!session.isBusy ||
          session.hasPreemptibleThumbnail ||
          session.queue.isRunning);

  Future<void> _persistWaitingOrder(
    BuildContext context,
    String queueId,
    List<String> expected,
    List<String> order,
  ) async {
    final reviewedSession = session;
    bool sameMembership() {
      final record = reviewedSession.queue.record;
      final current = record?.members
          .where((member) => member.state == QueueMemberState.waiting)
          .map((member) => member.jobId)
          .toList();
      return record?.id == queueId &&
          current != null &&
          listEquals(current, expected) &&
          current.length >= 2 &&
          !listEquals(current, order);
    }

    if (!context.mounted || !_canEditWaiting || !sameMembership()) return;
    // Reserve the first callback before *any* async cancellation. A second
    // same-frame drop must not overtake the first while its preview drains.
    setState(() => _reordering = true);
    try {
      if (reviewedSession.hasPreemptibleThumbnail) {
        await reviewedSession.stopLibraryThumbnail();
      }
      if (!mounted ||
          !identical(session, reviewedSession) ||
          (reviewedSession.isBusy && !reviewedSession.queue.isRunning) ||
          !sameMembership()) {
        return;
      }
      await _action(
        this.context,
        () => reviewedSession.queue.reorderWaiting(order),
      );
    } finally {
      if (mounted) setState(() => _reordering = false);
    }
  }

  Future<void> _moveWaiting(
    BuildContext context,
    String queueId,
    List<String> expected,
    String jobId,
    int offset,
  ) {
    final index = expected.indexOf(jobId);
    final target = index + offset;
    if (index < 0 || target < 0 || target >= expected.length) {
      return Future.value();
    }
    final order = [...expected];
    order.insert(target, order.removeAt(index));
    return _persistWaitingOrder(context, queueId, expected, order);
  }

  Widget _waitingHandle(
    String jobId,
    String name,
    int index,
    bool enabled,
  ) => ReorderableDragStartListener(
    key: ValueKey('queue-drag-$jobId'),
    index: index,
    enabled: enabled,
    child: Semantics(
      label: context.tr('Reorder {0}', [name]),
      hint: context.tr(
        'Drag to move this waiting file, or use Move earlier and Move later.',
      ),
      enabled: enabled,
      child: Tooltip(
        message: context.tr('Drag to reorder waiting file'),
        excludeFromSemantics: true,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Icon(
            Icons.drag_handle,
            color: enabled ? null : Theme.of(context).disabledColor,
          ),
        ),
      ),
    ),
  );

  Future<void> _action(BuildContext context, Future<void> Function() action) {
    final reviewedSession = session;
    return _runQueueAction(
      context,
      reviewedSession,
      () => mounted && identical(session, reviewedSession),
      action,
    );
  }

  Future<void> _openReselect(
    ConverterSession reviewedSession,
    String queueId,
    String jobId,
  ) async {
    if (!mounted || !identical(session, reviewedSession)) return;
    if (reviewedSession.hasPreemptibleThumbnail) {
      await reviewedSession.stopLibraryThumbnail();
    }
    if (!mounted ||
        !identical(session, reviewedSession) ||
        reviewedSession.isBusy) {
      return;
    }
    final queue = reviewedSession.queue.record;
    final member = queue?.members.where((m) => m.jobId == jobId).firstOrNull;
    final job = reviewedSession.jobs.retainedRecords
        .where((j) => j.id == jobId)
        .firstOrNull;
    if (queue?.id != queueId ||
        job == null ||
        job.state == JobState.completed ||
        job.state == JobState.deleted ||
        job.historyRemoved ||
        member == null ||
        !({
              QueueMemberState.failed,
              QueueMemberState.canceled,
              QueueMemberState.interrupted,
            }.contains(member.state) ||
            member.state == QueueMemberState.waiting &&
                reviewedSession.retainedInputStatus(job)?.expired == true)) {
      return;
    }
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) =>
            QueueReselectPage(session: reviewedSession, jobId: jobId),
      ),
    );
  }

  String _stateLabel(BuildContext context, QueueMemberState state) =>
      switch (state) {
        QueueMemberState.waiting => context.tr('Waiting'),
        QueueMemberState.running => context.tr('Converting'),
        QueueMemberState.completed => context.tr('Done'),
        QueueMemberState.failed => context.tr("Couldn't finish"),
        QueueMemberState.canceled => context.tr('Canceled'),
        QueueMemberState.interrupted => context.tr(
          'Stopped when ClipSail closed',
        ),
        QueueMemberState.removed => context.tr('Removed'),
      };

  String _countLabel(BuildContext context, QueueMemberState state, int count) =>
      switch (state) {
        QueueMemberState.interrupted => context.tr('{0} stopped', [count]),
        QueueMemberState.failed => context.tr('{0} failed', [count]),
        QueueMemberState.canceled => context.tr('{0} canceled', [count]),
        QueueMemberState.removed => context.tr('{0} removed', [count]),
        QueueMemberState.waiting => context.tr('{0} waiting', [count]),
        QueueMemberState.running => context.tr('{0} processing', [count]),
        QueueMemberState.completed => context.tr('{0} done', [count]),
      };

  Widget _editLine(BuildContext context, JobRecord job) {
    final text = mediaEditLabels(
      job.request.edits,
      AppStrings.of(context),
    ).join(' · ');
    if (text.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.bodyMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }

  Future<void> _retry(BuildContext context, String jobId) async {
    if (session.hasPreemptibleThumbnail) {
      await session.stopLibraryThumbnail();
    }
    if (!context.mounted || session.isBusy) return;
    await _action(context, () => session.queue.retry(jobId));
  }

  /// Members that Retry would accept right now: unprocessed, original still
  /// available, job retained and not completed or deleted.
  List<String> _retryable(QueueRecord queue) => [
    for (final member in queue.members)
      if ({
        QueueMemberState.failed,
        QueueMemberState.canceled,
        QueueMemberState.interrupted,
      }.contains(member.state))
        if (session.jobs.retainedRecords
                .where((j) => j.id == member.jobId)
                .firstOrNull
            case final job?)
          if (session.retainedInputStatus(job)?.expired != true &&
              job.state != JobState.completed &&
              job.state != JobState.deleted &&
              !job.historyRemoved &&
              (job.canRestart || job.state == JobState.ready))
            member.jobId,
  ];

  /// Retries each eligible member through the single-member path, one after
  /// another. Retry only queues the file again; it never starts it.
  Future<void> _retryAll(String queueId) async {
    final reviewed = session;
    for (final id in _retryable(session.queue.record!)) {
      if (!mounted ||
          !identical(session, reviewed) ||
          session.queue.record?.id != queueId) {
        return;
      }
      final stillRetryable = _retryable(session.queue.record!).contains(id);
      if (stillRetryable) await _retry(context, id);
    }
  }

  /// Removes a waiting file and offers Undo while the snackbar is visible.
  Future<void> _remove(
    BuildContext context,
    QueueRecord queue,
    String jobId,
    String name,
  ) async {
    final reviewed = session;
    var removed = false;
    await _action(context, () async {
      await session.queue.removeWaiting(jobId);
      removed = true;
    });
    if (!removed || !mounted || !identical(session, reviewed)) return;
    ScaffoldMessenger.of(this.context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(this.context.tr('Removed {0}', [name])),
          action: SnackBarAction(
            label: this.context.tr('Undo'),
            onPressed: () => unawaited(
              _action(
                this.context,
                () => reviewed.queue.restoreRemoved(jobId, queueId: queue.id),
              ),
            ),
          ),
        ),
      );
  }

  Future<void> _openResult(BuildContext context, String jobId) async {
    if (session.hasPreemptibleThumbnail) {
      await session.stopLibraryThumbnail();
    }
    if (!context.mounted ||
        ModalRoute.of(context)?.isCurrent != true ||
        !session.canReadCompletedResultMetadata) {
      return;
    }
    await Navigator.of(context).push<void>(
      reviewPageRoute<void>(
        context: context,
        builder: (_) =>
            ResultPage(session: session, jobId: jobId, queueOrigin: true),
      ),
    );
  }

  Widget _member(
    BuildContext context,
    QueueRecord queue,
    QueueMember member,
    List<String> waiting,
    bool canReorder,
    QueueRowPosition position,
  ) {
    final reviewedSession = session;
    final job = session.jobs.retainedRecords
        .where((j) => j.id == member.jobId)
        .firstOrNull;
    final name = job == null
        ? context.tr('Unavailable file')
        : session.jobDisplayName(job) ??
              context.tr('File {0}', [
                (job.snapshots?.batch?.position ??
                        queue.members.indexOf(member)) +
                    1,
              ]);
    final index = waiting.indexOf(member.jobId);
    final expired =
        job != null && session.retainedInputStatus(job)?.expired == true;
    final failedKind = {
      QueueMemberState.failed,
      QueueMemberState.canceled,
      QueueMemberState.interrupted,
    }.contains(member.state);
    final isWaiting = member.state == QueueMemberState.waiting;
    final isDone = member.state == QueueMemberState.completed;
    final canReselect = job != null && (failedKind || expired && isWaiting);
    final blocked = session.isBusy && !session.hasPreemptibleThumbnail;
    final doneOk = isDone && job?.state == JobState.completed;
    final leading = job != null && member.state != QueueMemberState.removed
        ? QueueThumbnail(
            job: job,
            size: isDone ? 40 : 36,
            icon: job.request.operation == JobOperation.audio
                ? Icons.music_note
                : Icons.video_file_outlined,
          )
        : null;
    void reselect() =>
        unawaited(_openReselect(reviewedSession, queue.id, member.jobId));
    final String subtitle;
    var error = false;
    if (isWaiting && expired) {
      subtitle = context.tr('Original expired · reselect required');
      error = true;
    } else if (isWaiting) {
      subtitle = job == null
          ? context.tr('Waiting')
          : [
              context.tr(jobTask(job).label),
              if (job.sourceBytes > 0)
                mediaSize(job.sourceBytes, context.numbers),
            ].join(' · ');
    } else if (isDone) {
      subtitle = doneOk
          ? '${mediaSize(job!.resultBytes ?? 0, context.numbers)} · ${context.tr(jobOutcomeLabel(job))}'
          : context.tr('Result unavailable');
    } else if (failedKind) {
      subtitle = job?.error != null
          ? context.trComposed(MediaFailure(job!.error!).message)
          : _stateLabel(context, member.state);
      error = true;
    } else {
      subtitle = _stateLabel(context, member.state);
    }
    final actions = <QueueRowAction>[
      if (isWaiting) ...[
        if (index > 0)
          QueueRowAction(
            context.tr('Move earlier'),
            () => unawaited(
              _moveWaiting(context, queue.id, waiting, member.jobId, -1),
            ),
            enabled: canReorder,
          ),
        if (index >= 0 && index < waiting.length - 1)
          QueueRowAction(
            context.tr('Move later'),
            () => unawaited(
              _moveWaiting(context, queue.id, waiting, member.jobId, 1),
            ),
            enabled: canReorder,
          ),
        QueueRowAction(
          context.tr('Remove'),
          () => unawaited(_remove(context, queue, member.jobId, name)),
        ),
      ],
      if (failedKind && canReselect && !expired)
        QueueRowAction(
          context.tr('Reselect original'),
          reselect,
          enabled: !blocked,
        ),
    ];
    final trailing = <Widget>[
      if (isWaiting && !expired)
        IconButton(
          tooltip: context.tr('Remove {0}', [name]),
          icon: const Icon(Icons.close),
          onPressed: () =>
              unawaited(_remove(context, queue, member.jobId, name)),
        ),
      if (canReselect && expired)
        TextButton(
          onPressed: blocked ? null : reselect,
          child: Text(context.tr('Reselect')),
        ),
      if (failedKind && !expired)
        TextButton(
          onPressed: blocked
              ? null
              : () => unawaited(_retry(context, member.jobId)),
          child: Text(context.tr('Retry')),
        ),
    ];
    return QueueRow(
      key: ValueKey('queue-member-${member.jobId}'),
      position: position,
      title: name,
      subtitle: subtitle,
      subtitleIsError: error,
      leading: leading,
      handle: isWaiting
          ? _waitingHandle(member.jobId, name, index, canReorder)
          : null,
      trailing: trailing,
      actions: actions,
      onTap: doneOk
          ? () => unawaited(_openResult(context, member.jobId))
          : null,
      identifier: doneOk
          ? NativeUiIds.job(member.jobId, 'queue-view-result')
          : null,
    );
  }

  Widget _runningMember(
    BuildContext context,
    QueueRecord queue,
    QueueMember member,
  ) {
    final job = session.jobs.retainedRecords
        .where((j) => j.id == member.jobId)
        .firstOrNull;
    return Column(
      key: ValueKey('queue-member-${member.jobId}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NowCard(
          session: session,
          job: job,
          stopLabel: context.tr('Cancel this file'),
          progressLabel: job == null
              ? context.tr('Preparing conversion')
              : context.tr(jobStage(job.state)),
          showPolicy: false,
          onStop: () =>
              _action(context, () => session.queue.cancelOne(member.jobId)),
        ),
        if (job != null) _editLine(context, job),
      ],
    );
  }

  /// Progress-first header: one bold line, short counts, one segment per file.
  Widget _header(BuildContext context, QueueRecord queue, bool running) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final members = queue.members
        .where((m) => m.state != QueueMemberState.removed)
        .toList();
    final total = members.length;
    final done = queue.count(QueueMemberState.completed);
    final waitingCount = queue.count(QueueMemberState.waiting);
    final finished = members
        .where(
          (m) =>
              m.state != QueueMemberState.waiting &&
              m.state != QueueMemberState.running,
        )
        .length;
    final title = running
        ? context.tr('File {0} of {1}', [finished + 1, total])
        : waitingCount == total
        ? total == 1
              ? context.tr('1 file ready')
              : context.tr('{0} files ready', [total])
        : waitingCount > 0
        ? context.tr('Paused · {0} of {1} done', [done, total])
        : done == total
        ? total == 1
              ? context.tr('1 file done')
              : context.tr('All {0} files done', [total])
        : context.tr('{0} of {1} done', [done, total]);
    final runningJob = running
        ? session.jobs.retainedRecords
              .where(
                (j) => members.any(
                  (m) => m.state == QueueMemberState.running && m.jobId == j.id,
                ),
              )
              .firstOrNull
        : null;
    final fraction = conversionFraction(session, runningJob) ?? 0;
    Widget segment(QueueMember m) {
      final (Color color, double fill) = switch (m.state) {
        QueueMemberState.completed => (scheme.primary, 1.0),
        QueueMemberState.running => (scheme.primary, fraction),
        QueueMemberState.failed ||
        QueueMemberState.canceled ||
        QueueMemberState.interrupted => (scheme.error, 1.0),
        _ => (scheme.surfaceContainerHighest, 0.0),
      };
      return Expanded(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: SizedBox(
            height: 6,
            child: ColoredBox(
              color: scheme.surfaceContainerHighest,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FractionallySizedBox(
                  widthFactor: fill.clamp(0.0, 1.0),
                  child: ColoredBox(color: color),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.primary,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Flexible(
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                children: [
                  for (final state in [
                    QueueMemberState.completed,
                    QueueMemberState.running,
                    QueueMemberState.waiting,
                    QueueMemberState.interrupted,
                    QueueMemberState.failed,
                    QueueMemberState.canceled,
                  ])
                    if (queue.count(state) > 0)
                      Text(
                        _countLabel(context, state, queue.count(state)),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color:
                              state == QueueMemberState.completed ||
                                  state == QueueMemberState.running ||
                                  state == QueueMemberState.waiting
                              ? scheme.onSurfaceVariant
                              : scheme.error,
                        ),
                      ),
                ],
              ),
            ),
          ],
        ),
        if (members.isNotEmpty) ...[
          const SizedBox(height: 10),
          ExcludeSemantics(
            child: Row(
              children: [
                for (var i = 0; i < members.length; i++) ...[
                  if (i > 0) const SizedBox(width: 4),
                  segment(members[i]),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// Short size changes between sections; off when the platform asks for
  /// reduced motion.
  Widget _motion(BuildContext context, Widget child) =>
      MediaQuery.disableAnimationsOf(context)
      ? child
      : AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: child,
        );

  /// Finished queue summary: replaces the progress header once nothing is
  /// running or waiting.
  Widget _summary(BuildContext context, QueueRecord queue) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final members = queue.members
        .where((m) => m.state != QueueMemberState.removed)
        .toList();
    final total = members.length;
    final done = queue.count(QueueMemberState.completed);
    var bytes = 0;
    for (final member in members) {
      if (member.state != QueueMemberState.completed) continue;
      final job = session.jobs.retainedRecords
          .where((j) => j.id == member.jobId)
          .firstOrNull;
      if (job?.state == JobState.completed) bytes += job!.resultBytes ?? 0;
    }
    final title = done == total
        ? total == 1
              ? context.tr('1 file done')
              : context.tr('All {0} files done', [total])
        : context.tr('{0} of {1} done', [done, total]);
    final subtitle = bytes > 0
        ? context.tr('{0} in total · originals unchanged', [
            mediaSize(bytes, context.numbers),
          ])
        : context.tr('Originals unchanged');
    final ok = done > 0;
    final blocked = session.isBusy && !session.hasPreemptibleThumbnail;
    return CardSurface(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: ok ? scheme.primary : scheme.errorContainer,
                  ),
                  child: Icon(
                    ok ? Icons.check : Icons.error_outline,
                    color: ok ? scheme.onPrimary : scheme.onErrorContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          title,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final state in [
                            QueueMemberState.interrupted,
                            QueueMemberState.failed,
                            QueueMemberState.canceled,
                          ])
                            if (queue.count(state) > 0)
                              Text(
                                _countLabel(context, state, queue.count(state)),
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: scheme.error,
                                ),
                              ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                onPressed: blocked
                    ? null
                    : () {
                        final reviewed = session;
                        unawaited(
                          _confirmClearFinished(
                            context,
                            reviewed,
                            () => mounted && identical(session, reviewed),
                          ),
                        );
                      },
                child: Text(context.tr('Clear finished')),
              ).nativeUiId(NativeUiIds.queue(queue.id, 'clear-finished-card')),
            ),
          ],
        ),
      ),
    );
  }

  /// Sticky footer: the one action that matters now, plus Save done.
  Widget _footer(
    BuildContext context,
    QueueRecord queue,
    bool running,
    List<String> waiting,
    Set<String> doneIds,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final blocked = session.isBusy && !session.hasPreemptibleThumbnail;
    final hasDone = SaveDoneAction.completedIn(session, doneIds).isNotEmpty;
    Widget? primary;
    if (running) {
      final pausing = queue.stopAfterCurrent;
      primary = Semantics(
        toggled: pausing,
        child: pausing
            ? FilledButton.tonalIcon(
                onPressed: () => _action(
                  context,
                  () => session.queue.setStopAfterCurrent(false),
                ),
                icon: const Icon(Icons.pause_circle),
                label: Text(context.tr('Pausing after this file')),
              )
            : OutlinedButton.icon(
                onPressed: () => _action(
                  context,
                  () => session.queue.setStopAfterCurrent(true),
                ),
                icon: const Icon(Icons.pause_circle_outline),
                label: Text(context.tr('Pause after this file')),
              ),
      ).nativeUiId(NativeUiIds.queue(queue.id, 'stop-after-current'));
    } else if (waiting.isNotEmpty) {
      final started = queue.members.any(
        (m) =>
            m.state != QueueMemberState.waiting &&
            m.state != QueueMemberState.removed,
      );
      primary = FilledButton(
        onPressed: blocked ? null : () => unawaited(session.startQueue()),
        child: Text(
          started
              ? context.tr('Continue · {0} left', [waiting.length])
              : waiting.length == 1
              ? context.tr('Start 1 file')
              : context.tr('Start {0} files', [waiting.length]),
        ),
      ).nativeUiId(NativeUiIds.queue(queue.id, 'start'));
    }
    final save = hasDone
        ? SaveDoneAction(
            session: session,
            jobIds: doneIds,
            showReason: false,
            all: !running && waiting.isEmpty,
          )
        : null;
    if (primary == null && save == null) return const SizedBox.shrink();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (primary != null &&
                    save != null &&
                    MediaQuery.textScalerOf(context).scale(14) > 18)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [primary, const SizedBox(height: 8), save],
                  )
                else if (primary != null && save != null)
                  Row(
                    children: [
                      Expanded(child: primary),
                      const SizedBox(width: 12),
                      Expanded(child: save),
                    ],
                  )
                else
                  primary ?? save!,
                if (blocked && (save != null || !running && primary != null))
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      context.tr(
                        save != null
                            ? 'Finish the current operation before selecting completed results.'
                            : 'Wait for the current operation to finish.',
                      ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final queue = session.queue.record;
        final running = session.queue.isRunning;
        final waiting =
            queue?.members
                .where((m) => m.state == QueueMemberState.waiting)
                .map((m) => m.jobId)
                .toList() ??
            [];
        final canReorder = _canEditWaiting && waiting.length > 1;
        final members = queue?.members ?? <QueueMember>[];
        final sections = [
          (
            'Now',
            members.where((m) => m.state == QueueMemberState.running).toList(),
          ),
          (
            'Up next',
            members.where((m) => m.state == QueueMemberState.waiting).toList(),
          ),
          (
            'Needs attention',
            members
                .where(
                  (m) => {
                    QueueMemberState.failed,
                    QueueMemberState.canceled,
                    QueueMemberState.interrupted,
                  }.contains(m.state),
                )
                .toList(),
          ),
          (
            'Done',
            members
                .where((m) => m.state == QueueMemberState.completed)
                .toList(),
          ),
          (
            'Removed',
            members.where((m) => m.state == QueueMemberState.removed).toList(),
          ),
        ];
        final doneIds = members
            .where((m) => m.state == QueueMemberState.completed)
            .map((m) => m.jobId)
            .toSet();
        final retryable = queue == null ? const <String>[] : _retryable(queue);
        final finishedNow = queue != null && _queueFinished(session);
        if (queue == null) {
          _wasActive = false;
        } else if (!finishedNow) {
          _wasActive = true;
        } else if (_wasActive) {
          _wasActive = false;
          // Once, as the queue becomes finished, and only while on screen.
          if (TickerMode.valuesOf(context).enabled &&
              ModalRoute.of(context)?.isCurrent != false) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) unawaited(HapticFeedback.lightImpact());
            });
          }
        }
        final runningId = members
            .where((m) => m.state == QueueMemberState.running)
            .map((m) => m.jobId)
            .firstOrNull;
        final scroll = Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                  sliver: SliverMainAxisGroup(
                    slivers: [
                      SliverList.list(
                        children: [
                          if (queue == null)
                            Text(
                              context.tr(
                                'Your next reviewed batch will appear here. Nothing starts automatically.',
                              ),
                            ),
                          if (queue != null) ...[
                            _motion(
                              context,
                              finishedNow &&
                                      members.any(
                                        (m) =>
                                            m.state != QueueMemberState.removed,
                                      )
                                  ? _summary(context, queue)
                                  : _header(context, queue, running),
                            ),
                            const SizedBox(height: 12),
                            if (running)
                              QueueBanner(
                                text: context.trComposed(
                                  nowStatusMessage(session),
                                ),
                                identifier: NativeUiIds.job(
                                  runningId,
                                  'policy',
                                ),
                              )
                            else if ((session.queueMessage ??
                                    session.queueWaitReason) !=
                                null)
                              QueueBanner(
                                text: queueMessageText(
                                  context,
                                  (session.queueMessage ??
                                      session.queueWaitReason)!,
                                ),
                              ),
                            const SizedBox(height: 12),
                          ],
                        ],
                      ),
                      if (queue != null)
                        for (final section in sections)
                          if (section.$2.isNotEmpty) ...[
                            SliverList.list(
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(
                                    top: 12,
                                    bottom: 8,
                                  ),
                                  child: section.$1 == 'Removed'
                                      ? Row(
                                          children: [
                                            Expanded(
                                              child: PageHeading(
                                                context.tr('{0} removed', [
                                                  section.$2.length,
                                                ]),
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .titleMedium,
                                              ),
                                            ),
                                            TextButton(
                                              onPressed: () => setState(
                                                () => _showRemoved =
                                                    !_showRemoved,
                                              ),
                                              child: Text(
                                                _showRemoved
                                                    ? context.tr('Hide')
                                                    : context.tr('Show'),
                                              ),
                                            ),
                                          ],
                                        )
                                      : section.$1 == 'Needs attention' &&
                                            retryable.isNotEmpty
                                      ? Wrap(
                                          alignment: WrapAlignment.spaceBetween,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            PageHeading(
                                              context.tr(section.$1),
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .titleMedium,
                                            ),
                                            TextButton(
                                              onPressed:
                                                  session.isBusy &&
                                                      !session
                                                          .hasPreemptibleThumbnail
                                                  ? null
                                                  : () => unawaited(
                                                      _retryAll(queue.id),
                                                    ),
                                              child: Text(
                                                context.tr('Retry all ({0})', [
                                                  retryable.length,
                                                ]),
                                              ),
                                            ).nativeUiId(
                                              NativeUiIds.queue(
                                                queue.id,
                                                'retry-all',
                                              ),
                                            ),
                                          ],
                                        )
                                      : PageHeading(
                                          context.tr(section.$1),
                                          style: Theme.of(context)
                                              .textTheme
                                              .titleMedium,
                                        ),
                                ),
                                if (section.$1 == 'Up next')
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: Text(
                                      running
                                          ? context.tr(
                                              'Files run one at a time. Drag to reorder, or touch and hold a file for more options.',
                                            )
                                          : context.tr(
                                              'Drag to reorder, or touch and hold a file for more options. Nothing starts until you tap Start or Continue.',
                                            ),
                                    ),
                                  ),
                              ],
                            ),
                            if (section.$1 == 'Now')
                              SliverList.list(
                                children: [
                                  for (final member in section.$2)
                                    _runningMember(context, queue, member),
                                ],
                              )
                            else if (section.$1 == 'Up next' && canReorder)
                              SliverReorderableList(
                                // Membership/order changes invalidate an in-flight
                                // drag, including promotion of the next active job.
                                key: ValueKey(
                                  'queue-waiting-${queue.id}-${waiting.join(',')}',
                                ),
                                itemCount: waiting.length,
                                findChildIndexCallback: (key) {
                                  final index = waiting.indexWhere(
                                    (id) => key == ValueKey('queue-member-$id'),
                                  );
                                  return index < 0 ? null : index;
                                },
                                itemBuilder: (context, index) => _member(
                                  context,
                                  queue,
                                  section.$2[index],
                                  waiting,
                                  canReorder,
                                  QueueRowPosition(index, waiting.length),
                                ),
                                // The pinned SDK already normalizes newIndex here.
                                onReorderItem: (oldIndex, newIndex) {
                                  if (oldIndex < 0 ||
                                      oldIndex >= waiting.length ||
                                      newIndex < 0 ||
                                      newIndex >= waiting.length) {
                                    return;
                                  }
                                  final order = [...waiting];
                                  order.insert(
                                    newIndex,
                                    order.removeAt(oldIndex),
                                  );
                                  unawaited(
                                    _persistWaitingOrder(
                                      context,
                                      queue.id,
                                      waiting,
                                      order,
                                    ),
                                  );
                                },
                              )
                            else if (section.$1 != 'Removed' || _showRemoved)
                              SliverToBoxAdapter(
                                child: _motion(
                                  context,
                                  QueueRowGroup(
                                    count: section.$2.length,
                                    builder: (context, position) => _member(
                                      context,
                                      queue,
                                      section.$2[position.index],
                                      waiting,
                                      canReorder,
                                      position,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                    ],
                  ),
                ),
              ],
            ).nativeUiId(NativeUiIds.queueContent, mergeDescendants: false),
          ),
        );
        return Column(
          children: [
            Expanded(child: scroll),
            if (queue != null)
              _footer(context, queue, running, waiting, doneIds),
          ],
        );
      },
    );
    return widget.embedded
        ? body
        : QueueThumbnailScope(
            session: session,
            active: true,
            child: Scaffold(
              appBar: AppBar(
                title: Text(context.tr('Batch queue'))
                    .nativeUiId(NativeUiIds.queueRoute),
                actions: [QueueOverflowMenu(session: session)],
              ),
              body: SafeArea(child: body),
            ),
          );
  }
}

final _reviewedQueuedMessage = RegExp(
  r'^(\d+) reviewed files are queued\. Tap Start to begin\.$',
);

/// Localizes the session's batch-admission message, which is composed in
/// English with a count. Any other message is translated as a whole.
String queueMessageText(BuildContext context, String message) {
  final match = _reviewedQueuedMessage.firstMatch(message);
  if (match == null) return context.trComposed(message);
  final count = int.parse(match.group(1)!);
  return count == 1
      ? context.tr('1 reviewed file is queued. Tap Start to begin.')
      : context.tr('{0} reviewed files are queued. Tap Start to begin.', [
          count,
        ]);
}
