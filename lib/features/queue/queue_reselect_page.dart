import 'package:flutter/material.dart';

import '../../app/converter_session.dart';
import '../../inputs/input_types.dart';
import '../../jobs/job_record.dart';
import '../../media/media_engine.dart';
import '../../queue/queue_record.dart';
import '../../shared/media_edit_labels.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_content.dart';
import '../../l10n/app_strings.dart';

/// Reselecting only repairs the waiting queue. Continue remains a separate
/// deliberate action, and the failed historical job keeps its original request.
class QueueReselectPage extends StatefulWidget {
  const QueueReselectPage({
    super.key,
    required this.session,
    required this.jobId,
  });
  final ConverterSession session;
  final String jobId;
  @override
  State<QueueReselectPage> createState() => _QueueReselectPageState();
}

class _QueueReselectPageState extends State<QueueReselectPage> {
  SelectedSource? _reviewed;
  bool _picking = false, _saving = false;
  String? _error;
  ConverterSession get session => widget.session;
  JobRecord? get _job => session.jobs.retainedRecords
      .where((job) => job.id == widget.jobId)
      .firstOrNull;
  bool get _eligible {
    final member = session.queue.record?.members
        .where((member) => member.jobId == widget.jobId)
        .firstOrNull;
    return _job != null &&
        _job!.state != JobState.completed &&
        _job!.state != JobState.deleted &&
        {
          QueueMemberState.failed,
          QueueMemberState.canceled,
          QueueMemberState.interrupted,
        }.contains(member?.state);
  }

  bool get _matches =>
      _reviewed != null &&
      _job != null &&
      _reviewed!.input.sha256 == _job!.sourceSha256 &&
      _reviewed!.input.bytes == _job!.sourceBytes;

  Future<void> _pick(InputKind kind) async {
    if (_picking || _saving || session.isBusy || !_eligible) return;
    setState(() {
      _picking = true;
      _error = null;
    });
    final before = session.source;
    try {
      await session.acquire(kind);
      if (!mounted) return;
      setState(() {
        if (session.acquisition == AcquisitionState.ready &&
            !identical(before, session.source)) {
          _reviewed = session.source;
        } else {
          _error =
              session.message ??
              'The original could not be selected. Try again.';
        }
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'The original could not be selected. Your queue was retained.',
        );
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _replace() async {
    final reviewed = _reviewed;
    if (_picking ||
        _saving ||
        session.isBusy ||
        !_eligible ||
        !_matches ||
        reviewed == null ||
        !identical(reviewed, session.source)) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await session.replaceQueueSource(widget.jobId, reviewed);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = switch (error) {
            QueueReselectionFailure() => error.message,
            MediaFailure() => error.message,
            _ => 'The queue could not be updated. Your earlier job and results were retained.',
          },
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final disabled = _picking || _saving || session.isBusy || !_eligible;
      final current = _reviewed != null && identical(_reviewed, session.source);
      final job = _job;
      return PopScope(
        canPop: !_picking && !_saving,
        child: Scaffold(
          appBar: AppBar(title: Text(context.tr('Reselect original'))),
          body: SafeArea(
            child: PageContent(
              children: [
                Text(
                  context.tr('Choose the same original.'),
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 12),
                Text(
                  context.tr(
                    'Make a fresh private copy of the original used for this job. Changed media needs a new conversion.',
                  ),
                ),
                if (job != null) ...[
                  const SizedBox(height: 16),
                  Text(
                    session.jobDisplayName(job) ?? context.tr('Queued file'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(
                    context.tr('Original size: {0}', [
                      mediaSize(job.sourceBytes, context.numbers),
                    ]),
                  ),
                  if (job.snapshots?.preset != null)
                    Text(
                      context.tr('Saved preset: {0}', [
                        job.snapshots!.preset!.name,
                      ]),
                    ),
                  for (final edit in mediaEditLabels(
                    job.request.edits,
                    AppStrings.of(context),
                  ))
                    Text(edit),
                ],
                if (!_eligible)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      context.tr(
                        'This queue member no longer needs an original. Return to the queue for its current state.',
                      ),
                    ),
                  ),
                const SizedBox(height: 20),
                OutlinedButton.icon(
                  onPressed: disabled ? null : () => _pick(InputKind.files),
                  icon: const Icon(Icons.folder_open),
                  label: Text(context.tr('Choose original from Files')),
                ),
                OutlinedButton.icon(
                  onPressed: disabled ? null : () => _pick(InputKind.photos),
                  icon: const Icon(Icons.photo_library_outlined),
                  label: Text(context.tr('Choose original from Photos')),
                ),
                if (_picking || _saving) ...[
                  LinearProgressIndicator(
                    semanticsLabel: context.tr(
                      'Verifying the replacement original',
                    ),
                  ),
                  if (session.isAcquiring)
                    TextButton(
                      onPressed: session.cancelAcquisition,
                      child: Text(context.tr('Cancel selection')),
                    ),
                ],
                if (_reviewed != null) ...[
                  const SizedBox(height: 20),
                  Text(
                    _reviewed!.input.displayName ??
                        context.tr('Selected media'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(
                    mediaSummary(
                      _reviewed!.media,
                      _reviewed!.input.bytes,
                      context.numbers,
                    ),
                  ),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      !current
                          ? context.tr(
                              'The current selection changed. Choose the original again.',
                            )
                          : _matches
                          ? context.tr(
                              'This copy matches the original media for this job.',
                            )
                          : context.tr(
                              'This is a different file. Choose the same original, or start a new conversion for changed media.',
                            ),
                    ),
                  ),
                ],
                if (_error != null)
                  Semantics(
                    liveRegion: true,
                    child: Text(context.trComposed(_error!)),
                  ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: disabled || !current || !_matches
                      ? null
                      : _replace,
                  child: Text(context.tr('Use this original')),
                ),
                const SizedBox(height: 12),
                Text(
                  context.tr(
                    'This keeps the reviewed conversion settings and adds a waiting replacement. Nothing starts until you continue the queue. Earlier jobs and completed results are kept.',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
