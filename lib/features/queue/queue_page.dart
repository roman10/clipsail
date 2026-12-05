import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../shared/review_page_route.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../media/media_engine.dart';
import '../../queue/queue_record.dart';
import '../../shared/media_edit_labels.dart';
import '../results/result_page.dart';
import 'queue_reselect_page.dart';
import 'now_card.dart';
import 'queue_thumbnail.dart';
import 'save_done_action.dart';
import '../processing/job_labels.dart';
import '../../shared/widgets/page_heading.dart';
import '../../shared/media_labels.dart';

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
      label: 'Reorder $name',
      hint:
          'Drag to move this waiting file, or use Move earlier and Move later.',
      enabled: enabled,
      child: Tooltip(
        message: 'Drag to reorder waiting file',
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

  Future<void> _action(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    final reviewedSession = session;
    if (!context.mounted || !mounted) return;
    try {
      if (reviewedSession.hasPreemptibleThumbnail) {
        await reviewedSession.stopLibraryThumbnail();
      }
      if (!mounted ||
          !identical(session, reviewedSession) ||
          (reviewedSession.isBusy && !reviewedSession.queue.isRunning)) {
        return;
      }
      await action();
    } catch (_) {
      if (mounted && identical(session, reviewedSession)) {
        ScaffoldMessenger.of(this.context).showSnackBar(
          const SnackBar(
            content: Text(
              'The queue could not be updated. Your jobs and results were retained.',
            ),
          ),
        );
      }
    }
  }

  Future<void> _cancelAll(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancel this queue?'),
        content: const Text(
          'Stop the current file and cancel waiting files. Completed results are kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep queue'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Cancel queue'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await _action(context, session.queue.cancelAll);
    }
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

  Widget _member(
    BuildContext context,
    QueueRecord queue,
    QueueMember member,
    List<String> waiting,
    bool canReorder,
  ) {
    final reviewedSession = session;
    final job = session.jobs.retainedRecords
        .where((j) => j.id == member.jobId)
        .firstOrNull;
    final name = job == null
        ? 'Unavailable file'
        : session.jobDisplayName(job) ??
              'File ${(job.snapshots?.batch?.position ?? queue.members.indexOf(member)) + 1}';
    final index = waiting.indexOf(member.jobId);
    final expired =
        job != null && session.retainedInputStatus(job)?.expired == true;
    final canReselect =
        job != null &&
        ({
              QueueMemberState.failed,
              QueueMemberState.canceled,
              QueueMemberState.interrupted,
            }.contains(member.state) ||
            expired && member.state == QueueMemberState.waiting);
    if (member.state == QueueMemberState.running) {
      return Column(
        key: ValueKey('queue-member-${member.jobId}'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NowCard(
            session: session,
            job: job,
            stopLabel: 'Cancel this file',
            progressLabel: job == null
                ? 'Preparing conversion'
                : jobStage(job.state),
            onStop: () =>
                _action(context, () => session.queue.cancelOne(member.jobId)),
          ),
          if (job != null) Text(mediaEditLabels(job.request.edits).join(' · ')),
        ],
      );
    }
    return Card(
      key: ValueKey('queue-member-${member.jobId}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (job != null &&
                    member.state != QueueMemberState.removed) ...[
                  QueueThumbnail(
                    job: job,
                    size: member.state == QueueMemberState.completed ? 40 : 32,
                    icon: job.request.operation == JobOperation.audio
                        ? Icons.audio_file_outlined
                        : Icons.video_file_outlined,
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Text(
                    name,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (member.state == QueueMemberState.waiting)
                  _waitingHandle(member.jobId, name, index, canReorder),
              ],
            ),
            Text(
              expired && member.state == QueueMemberState.waiting
                  ? 'Original expired · reselect required'
                  : member.state == QueueMemberState.completed &&
                        job?.state != JobState.completed
                  ? 'Result unavailable'
                  : member.state.name,
            ),
            if (member.state == QueueMemberState.completed &&
                job?.state == JobState.completed)
              Text(
                '${mediaSize(job!.resultBytes ?? 0)} · ${jobOutcomeLabel(job)}',
              ),
            if (job != null)
              Text(mediaEditLabels(job.request.edits).join(' · ')),
            if (job?.error != null) Text(MediaFailure(job!.error!).message),
            if (member.state == QueueMemberState.waiting)
              Wrap(
                spacing: 8,
                children: [
                  if (index > 0)
                    TextButton(
                      onPressed: canReorder
                          ? () => unawaited(
                              _moveWaiting(
                                context,
                                queue.id,
                                waiting,
                                member.jobId,
                                -1,
                              ),
                            )
                          : null,
                      child: const Text('Move earlier'),
                    ),
                  if (index >= 0 && index < waiting.length - 1)
                    TextButton(
                      onPressed: canReorder
                          ? () => unawaited(
                              _moveWaiting(
                                context,
                                queue.id,
                                waiting,
                                member.jobId,
                                1,
                              ),
                            )
                          : null,
                      child: const Text('Move later'),
                    ),
                  TextButton(
                    onPressed: () => _action(
                      context,
                      () => session.queue.removeWaiting(member.jobId),
                    ),
                    child: const Text('Remove'),
                  ),
                ],
              ),
            if (!expired &&
                {
                  QueueMemberState.failed,
                  QueueMemberState.canceled,
                  QueueMemberState.interrupted,
                }.contains(member.state))
              TextButton(
                onPressed: session.isBusy && !session.hasPreemptibleThumbnail
                    ? null
                    : () async {
                        if (session.hasPreemptibleThumbnail) {
                          await session.stopLibraryThumbnail();
                        }
                        if (!context.mounted || session.isBusy) return;
                        await _action(
                          context,
                          () => session.queue.retry(member.jobId),
                        );
                      },
                child: const Text('Retry this file'),
              ),
            if (canReselect)
              OutlinedButton(
                onPressed: session.isBusy && !session.hasPreemptibleThumbnail
                    ? null
                    : () => _openReselect(
                        reviewedSession,
                        queue.id,
                        member.jobId,
                      ),
                child: const Text('Reselect original'),
              ),
            if (member.state == QueueMemberState.completed &&
                job?.state == JobState.completed)
              OutlinedButton(
                onPressed: () async {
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
                      builder: (_) => ResultPage(
                        session: session,
                        jobId: member.jobId,
                        queueOrigin: true,
                      ),
                    ),
                  );
                },
                child: const Text('View result'),
              ).nativeUiId(NativeUiIds.job(member.jobId, 'queue-view-result')),
          ],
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
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 32),
                  sliver: SliverMainAxisGroup(
                    slivers: [
                      SliverList.list(
                        children: [
                          Text(
                            'Queue',
                            style: Theme.of(context).textTheme.headlineLarge,
                          ),
                          const SizedBox(height: 12),
                          if (queue == null)
                            const Text(
                              'Your next reviewed batch will appear here. Nothing starts automatically.',
                            ),
                          if (queue != null) ...[
                            Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              children: [
                                Text(
                                  '${queue.count(QueueMemberState.completed)} done',
                                ),
                                Text(
                                  '${queue.count(QueueMemberState.running)} processing',
                                ),
                                Text('${waiting.length} waiting'),
                                for (final state in [
                                  QueueMemberState.interrupted,
                                  QueueMemberState.failed,
                                  QueueMemberState.canceled,
                                  QueueMemberState.removed,
                                ])
                                  if (queue.count(state) > 0)
                                    Text('${queue.count(state)} ${state.name}'),
                              ],
                            ),
                            const SizedBox(height: 12),
                            if (session.queueMessage != null)
                              Text(session.queueMessage!),
                            if (!running && session.queueWaitReason != null)
                              Text(session.queueWaitReason!),
                            if (running) ...[
                              const Text(
                                'One file processes at a time. Keep ClipSail open to start the following file.',
                              ),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                title: const Text('Stop after current file'),
                                value: queue.stopAfterCurrent,
                                onChanged: (value) => _action(
                                  context,
                                  () =>
                                      session.queue.setStopAfterCurrent(value),
                                ),
                              ).nativeUiId(
                                NativeUiIds.queue(
                                  queue.id,
                                  'stop-after-current',
                                ),
                              ),
                            ] else if (waiting.isNotEmpty)
                              FilledButton(
                                onPressed:
                                    session.isBusy &&
                                        !session.hasPreemptibleThumbnail
                                    ? null
                                    : () => unawaited(session.startQueue()),
                                child: Text(
                                  queue.members.any(
                                        (m) =>
                                            m.state != QueueMemberState.waiting,
                                      )
                                      ? 'Continue queue'
                                      : 'Start queue',
                                ),
                              ).nativeUiId(
                                NativeUiIds.queue(queue.id, 'start'),
                              ),
                            if (running || waiting.isNotEmpty)
                              TextButton(
                                onPressed: () => _cancelAll(context),
                                child: const Text('Cancel queue'),
                              ).nativeUiId(
                                NativeUiIds.queue(queue.id, 'cancel'),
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
                                  child: PageHeading(
                                    section.$1,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium,
                                  ),
                                ),
                                if (section.$1 == 'Up next')
                                  Text(
                                    running
                                        ? 'Waiting files run one at a time while this queue can continue. Drag a handle or use Move earlier and Move later.'
                                        : 'Drag a handle or use Move earlier and Move later. Nothing starts until you choose Start or Continue.',
                                  ),
                                if (section.$1 == 'Done')
                                  SaveDoneAction(
                                    session: session,
                                    jobIds: doneIds,
                                  ),
                              ],
                            ),
                            if (section.$1 == 'Up next' && canReorder)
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
                            else
                              SliverList.list(
                                children: [
                                  for (final member in section.$2)
                                    _member(
                                      context,
                                      queue,
                                      member,
                                      waiting,
                                      canReorder,
                                    ),
                                ],
                              ),
                          ],
                    ],
                  ),
                ),
              ],
            ).nativeUiId(NativeUiIds.queueContent, mergeDescendants: false),
          ),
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
                title: const Text('Batch queue')
                    .nativeUiId(NativeUiIds.queueRoute),
              ),
              body: SafeArea(child: body),
            ),
          );
  }
}
