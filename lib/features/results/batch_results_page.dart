import 'package:flutter/material.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../platform/export_name.dart';
import '../../results/batch_result_actions.dart';
import '../../results/batch_result_deletion.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_content.dart';

class BatchResultsPage extends StatefulWidget {
  const BatchResultsPage({
    super.key,
    required this.session,
    this.jobIds,
    this.preselectAvailable = false,
  });
  final ConverterSession session;

  /// Optional snapshot of the completed jobs being reviewed, e.g. Queue Done.
  /// Every included result is still verified before it can be selected/exported.
  final Set<String>? jobIds;
  final bool preselectAvailable;
  @override
  State<BatchResultsPage> createState() => _BatchResultsPageState();
}

enum _ResultSort { newest, name, size }

class _Entry {
  const _Entry(this.job, this.selection, this.bytes, this.error);
  final JobRecord job;
  final ReviewedResultSelection? selection;
  final int bytes;
  final String? error;
}

class _BatchResultsPageState extends State<BatchResultsPage> {
  late final _actions = BatchResultActions(widget.session);
  late final _deletions = BatchResultDeletion(widget.session);
  final _selected = <String>{};
  final _entries = <_Entry>[];
  bool _loading = true;
  String _query = '';
  _ResultSort _sort = _ResultSort.newest;
  String? _error;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    try {
      var admitted = false;
      await widget.session.withAppTools(() async {
        admitted = true;
        final jobs = widget.session.jobs.records
            .where(
              (j) =>
                  j.state == JobState.completed &&
                  (widget.jobIds == null || widget.jobIds!.contains(j.id)),
            )
            .toList();
        for (final job in jobs) {
          try {
            final artifact = await widget.session.jobs.readResult(job.id);
            final ext = artifact.result.file.path.split('.').last;
            var name = ExportName.normalize('Converted-${job.id}', ext);
            String? warning;
            try {
              final alias = await widget.session.resultNames.read(
                job.id,
                artifact.resultSha256,
              );
              name = alias?.name ?? name;
            } catch (_) {
              warning = 'Saved name unavailable. Review the default name before exporting.';
            }
            _entries.add(
              _Entry(
                job,
                ReviewedResultSelection(
                  jobId: job.id,
                  resultSha256: artifact.resultSha256,
                  name: name,
                ),
                artifact.result.bytes,
                warning,
              ),
            );
            if (widget.preselectAvailable) _selected.add(job.id);
          } catch (_) {
            _entries.add(
              _Entry(
                job,
                null,
                0,
                'This result could not be verified. Review it separately.',
              ),
            );
          }
        }
      });
      if (!admitted) {
        _error = 'Finish the current operation, then select results again.';
      }
    } catch (_) {
      _error = 'The results could not be prepared. Their files were retained.';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<bool> _reviewUncertain(JobRecord job) async {
    if (!mounted) return false;
    return await showAdaptiveDialog<bool>(
          context: context,
          builder: (context) => AlertDialog.adaptive(
            scrollable: true,
            title: const Text('Check the earlier save'),
            content: const Text(
              'An earlier external copy may already exist. Check its destination before deliberately creating another copy.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Skip this result'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Create another copy'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _run({bool share = false}) async {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final selected = _entries
        .where((e) => _selected.contains(e.job.id) && e.selection != null)
        .map((e) => e.selection!)
        .toList();
    if (selected.isEmpty) return;
    try {
      final outcomes = await _actions.run(
        selected,
        share: share,
        confirmUncertain: _reviewUncertain,
      );
      if (mounted) {
        setState(() {
          for (final outcome in outcomes) {
            if (outcome.state == BatchResultState.saved ||
                outcome.state == BatchResultState.handedOff) {
              _selected.remove(outcome.jobId);
            }
          }
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Export could not start. Your results were retained.',
        );
      }
    }
  }

  Future<bool> _confirmDeletion(
    List<ReviewedBatchDeletion> rows, {
    bool uncertain = false,
  }) async {
    if (!mounted) return false;
    final bytes = rows.fold<int>(0, (sum, row) => sum + row.review.bytes);
    return await showAdaptiveDialog<bool>(
          context: context,
          builder: (context) => AlertDialog.adaptive(
            scrollable: true,
            title: Text(
              uncertain
                  ? 'Delete despite uncertain saves?'
                  : 'Delete selected app results?',
            ),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  uncertain
                      ? 'An external copy may already exist for these results. Check each destination. Deleting the app result does not resolve that save and can prevent a later app-based check. Skip keeps these results; other confirmed results can still be deleted.'
                      : 'Delete ${rows.length} reviewed app-owned results (${mediaSize(bytes)} including receipts)? History entries stay, but these jobs will no longer open or restart. Staged inputs, originals, external copies and save journals stay retained.',
                ),
                const SizedBox(height: 12),
                for (final row in rows) Text(row.selection.name),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(
                  uncertain ? 'Skip uncertain results' : 'Keep results',
                ),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(
                  uncertain
                      ? 'Delete despite uncertain saves'
                      : 'Delete app results',
                ),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _deleteSelected() async {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final selected = _entries
        .where(
          (entry) =>
              _selected.contains(entry.job.id) && entry.selection != null,
        )
        .map((entry) => entry.selection!)
        .toList();
    if (selected.isEmpty) return;
    try {
      final outcomes = await _deletions.run(
        selected,
        confirm: (rows) => _confirmDeletion(rows),
        confirmUncertain: (rows) => _confirmDeletion(rows, uncertain: true),
      );
      if (!mounted) return;
      setState(() {
        final removed = outcomes
            .where(
              (row) =>
                  row.state == BatchDeletionState.deleted ||
                  row.state == BatchDeletionState.cleanupPending,
            )
            .map((row) => row.jobId)
            .toSet();
        _selected.removeAll(removed);
        _entries.removeWhere((entry) => removed.contains(entry.job.id));
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Deletion could not start. Remaining app results were retained.',
        );
      }
    }
  }

  @override
  void dispose() {
    _actions.dispose();
    _deletions.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.session, _actions, _deletions]),
    builder: (context, _) {
      final query = _query.trim().toLowerCase();
      final visible =
          _entries
              .where(
                (entry) =>
                    query.isEmpty ||
                    (entry.selection?.name ?? 'Unavailable result')
                        .toLowerCase()
                        .contains(query),
              )
              .toList()
            ..sort((a, b) {
              final order = switch (_sort) {
                _ResultSort.newest => b.job.createdAt.compareTo(
                  a.job.createdAt,
                ),
                _ResultSort.name =>
                  (a.selection?.name ?? '').toLowerCase().compareTo(
                    (b.selection?.name ?? '').toLowerCase(),
                  ),
                _ResultSort.size => b.bytes.compareTo(a.bytes),
              };
              return order != 0 ? order : a.job.id.compareTo(b.job.id);
            });
      final hiddenSelected = _selected
          .difference(visible.map((entry) => entry.job.id).toSet())
          .length;
      final disabled =
          _loading ||
          _actions.running ||
          _deletions.running ||
          widget.session.isBusy;
      final bytes = _entries
          .where((e) => _selected.contains(e.job.id))
          .fold<int>(0, (n, e) => n + e.bytes);
      return PopScope(
        canPop: !_actions.running && !_deletions.running,
        child: Scaffold(
          appBar: AppBar(title: const Text('Select results')),
          body: SafeArea(
            child: PageContent(
              children: [
                Text(
                  'Save or share completed results',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 12),
                const Text(
                  'Choose the results to export. Each file uses its own system save or share sheet; completed copies stay saved if another file fails.',
                ),
                if (_loading)
                  const LinearProgressIndicator(
                    semanticsLabel: 'Verifying selected results',
                  ),
                if (_error != null)
                  Semantics(liveRegion: true, child: Text(_error!)),
                if (!_loading && _entries.isEmpty)
                  const Text('No completed results to select.'),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('result-search'),
                  decoration: const InputDecoration(
                    labelText: 'Search results by name',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: (value) => setState(() => _query = value),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<_ResultSort>(
                  key: const Key('result-sort'),
                  initialValue: _sort,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Sort results'),
                  items: const [
                    DropdownMenuItem(
                      value: _ResultSort.newest,
                      child: Text('Newest first'),
                    ),
                    DropdownMenuItem(
                      value: _ResultSort.name,
                      child: Text('Name A–Z'),
                    ),
                    DropdownMenuItem(
                      value: _ResultSort.size,
                      child: Text('Largest first'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _sort = value);
                  },
                ),
                const SizedBox(height: 12),
                Text('${_selected.length} selected · ${mediaSize(bytes)}'),
                if (hiddenSelected > 0)
                  Text(
                    '$hiddenSelected selected results are hidden by this search. They remain selected for export.',
                  ),
                if (!_loading && visible.isEmpty && _entries.isNotEmpty)
                  const Text('No results match this name.'),
                TextButton(
                  onPressed: disabled
                      ? null
                      : () => setState(() {
                          final eligible = _entries
                              .where((e) => e.selection != null)
                              .map((e) => e.job.id)
                              .toSet();
                          if (_selected.containsAll(eligible)) {
                            _selected.clear();
                          } else {
                            _selected.addAll(eligible);
                          }
                        }),
                  child: const Text('Select or clear all available results'),
                ),
                for (final entry in visible)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _selected.contains(entry.job.id),
                    onChanged: disabled || entry.selection == null
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              _selected.add(entry.job.id);
                            } else {
                              _selected.remove(entry.job.id);
                            }
                          }),
                    title: Text(entry.selection?.name ?? 'Unavailable result'),
                    subtitle: Text(entry.error ?? mediaSize(entry.bytes)),
                  ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: disabled || _selected.isEmpty
                      ? null
                      : () => _run(),
                  icon: const Icon(Icons.save_alt),
                  label: const Text('Save selected copies'),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: disabled || _selected.isEmpty
                      ? null
                      : () => _run(share: true),
                  icon: const Icon(Icons.ios_share),
                  label: const Text('Share selected results'),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: disabled || _selected.isEmpty
                      ? null
                      : _deleteSelected,
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Delete selected app results'),
                ),
                if (_deletions.running)
                  const LinearProgressIndicator(
                    semanticsLabel: 'Reviewing selected result deletion',
                  ),
                if (_deletions.outcomes.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      '${_deletions.outcomes.where((row) => row.state == BatchDeletionState.deleted).length} deleted · '
                      '${_deletions.outcomes.where((row) => row.state == BatchDeletionState.cleanupPending).length} cleanup pending · '
                      '${_deletions.outcomes.where((row) => row.state == BatchDeletionState.failed).length} failed · '
                      '${_deletions.outcomes.where((row) => row.state == BatchDeletionState.skipped).length} kept',
                    ),
                  ),
                  for (final outcome in _deletions.outcomes)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(outcome.name),
                      subtitle: Text(outcome.message),
                    ),
                ],
                if (_actions.running) ...[
                  const LinearProgressIndicator(
                    semanticsLabel: 'Exporting selected results',
                  ),
                  TextButton(
                    onPressed: () => _actions.stopRemaining(),
                    child: const Text('Stop after this file'),
                  ),
                ],
                if (_actions.outcomes.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      '${_actions.count(BatchResultState.saved)} saved · ${_actions.count(BatchResultState.handedOff)} shared · '
                      '${_actions.count(BatchResultState.failed)} failed · ${_actions.count(BatchResultState.canceled)} canceled · '
                      '${_actions.count(BatchResultState.needsReview)} need review · ${_actions.count(BatchResultState.skipped)} skipped',
                    ),
                  ),
                  for (final outcome in _actions.outcomes)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        _entries
                                .where((e) => e.job.id == outcome.jobId)
                                .firstOrNull
                                ?.selection
                                ?.name ??
                            'Result',
                      ),
                      subtitle: Text(
                        outcome.message ??
                            switch (outcome.state) {
                              BatchResultState.saved => 'Copy saved.',
                              BatchResultState.handedOff => 'Share sheet closed.',
                              BatchResultState.canceled =>
                                'Canceled; result kept in the app.',
                              BatchResultState.skipped =>
                                'Skipped; no export started.',
                              BatchResultState.needsReview =>
                                'Earlier save needs review.',
                              BatchResultState.failed =>
                                'Export failed; result kept in the app.',
                            },
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}
