import 'package:flutter/material.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../results/batch_result_actions.dart';
import '../../results/batch_result_deletion.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_content.dart';
import 'batch_result_dialogs.dart';
import '../../l10n/app_strings.dart';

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
      final reviewed = await reviewCompletedResults(
        widget.session,
        jobIds: widget.jobIds,
      );
      if (reviewed == null) {
        _error = 'Finish the current operation, then select results again.';
      } else {
        for (final row in reviewed) {
          _entries.add(_Entry(row.job, row.selection, row.bytes, row.warning));
          if (widget.preselectAvailable && row.selection != null) {
            _selected.add(row.job.id);
          }
        }
      }
    } catch (_) {
      _error = 'The results could not be prepared. Their files were retained.';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<bool> _reviewUncertain(JobRecord job) async =>
      mounted && await confirmUncertainResultExport(context);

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
  }) async =>
      mounted &&
      await confirmBatchResultDeletion(context, rows, uncertain: uncertain);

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
          appBar: AppBar(title: Text(context.tr('Select results'))),
          body: SafeArea(
            child: PageContent(
              children: [
                Text(
                  context.tr('Save or share completed results'),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 12),
                Text(
                  context.tr(
                    'Choose the results to export. Each file uses its own system save or share sheet; completed copies stay saved if another file fails.',
                  ),
                ),
                if (_loading)
                  LinearProgressIndicator(
                    semanticsLabel: context.tr('Verifying selected results'),
                  ),
                if (_error != null)
                  Semantics(
                    liveRegion: true,
                    child: Text(context.trComposed(_error!)),
                  ),
                if (!_loading && _entries.isEmpty)
                  Text(context.tr('No completed results to select.')),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('result-search'),
                  decoration: InputDecoration(
                    labelText: context.tr('Search results by name'),
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: (value) => setState(() => _query = value),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<_ResultSort>(
                  key: const Key('result-sort'),
                  initialValue: _sort,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: context.tr('Sort results'),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: _ResultSort.newest,
                      child: Text(context.tr('Newest first')),
                    ),
                    DropdownMenuItem(
                      value: _ResultSort.name,
                      child: Text(context.tr('Name A–Z')),
                    ),
                    DropdownMenuItem(
                      value: _ResultSort.size,
                      child: Text(context.tr('Largest first')),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _sort = value);
                  },
                ),
                const SizedBox(height: 12),
                Text(
                  context.tr('{0} selected · {1}', [
                    _selected.length,
                    mediaSize(bytes, context.numbers),
                  ]),
                ),
                if (hiddenSelected > 0)
                  Text(
                    context.tr(
                      '{0} selected results are hidden by this search. They remain selected for export.',
                      [hiddenSelected],
                    ),
                  ),
                if (!_loading && visible.isEmpty && _entries.isNotEmpty)
                  Text(context.tr('No results match this name.')),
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
                  child: Text(
                    context.tr('Select or clear all available results'),
                  ),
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
                    title: Text(
                      entry.selection?.name ?? context.tr('Unavailable result'),
                    ),
                    subtitle: Text(
                      entry.error ?? mediaSize(entry.bytes, context.numbers),
                    ),
                  ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: disabled || _selected.isEmpty
                      ? null
                      : () => _run(),
                  icon: const Icon(Icons.save_alt),
                  label: Text(context.tr('Save selected copies')),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: disabled || _selected.isEmpty
                      ? null
                      : () => _run(share: true),
                  icon: const Icon(Icons.ios_share),
                  label: Text(context.tr('Share selected results')),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: disabled || _selected.isEmpty
                      ? null
                      : _deleteSelected,
                  icon: const Icon(Icons.delete_outline),
                  label: Text(context.tr('Delete selected app results')),
                ),
                if (_deletions.running)
                  LinearProgressIndicator(
                    semanticsLabel: context.tr(
                      'Reviewing selected result deletion',
                    ),
                  ),
                if (_deletions.outcomes.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      context.tr(
                        '{0} deleted · {1} cleanup pending · {2} failed · {3} kept',
                        [
                          _deletions.outcomes
                              .where(
                                (row) =>
                                    row.state == BatchDeletionState.deleted,
                              )
                              .length,
                          _deletions.outcomes
                              .where(
                                (row) =>
                                    row.state ==
                                    BatchDeletionState.cleanupPending,
                              )
                              .length,
                          _deletions.outcomes
                              .where(
                                (row) => row.state == BatchDeletionState.failed,
                              )
                              .length,
                          _deletions.outcomes
                              .where(
                                (row) =>
                                    row.state == BatchDeletionState.skipped,
                              )
                              .length,
                        ],
                      ),
                    ),
                  ),
                  for (final outcome in _deletions.outcomes)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(outcome.name),
                      subtitle: Text(context.trComposed(outcome.message)),
                    ),
                ],
                if (_actions.running) ...[
                  LinearProgressIndicator(
                    semanticsLabel: context.tr('Exporting selected results'),
                  ),
                  TextButton(
                    onPressed: () => _actions.stopRemaining(),
                    child: Text(context.tr('Stop after this file')),
                  ),
                ],
                if (_actions.outcomes.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      context.tr(
                        '{0} saved · {1} shared · {2} failed · {3} canceled · {4} need review · {5} skipped',
                        [
                          _actions.count(BatchResultState.saved),
                          _actions.count(BatchResultState.handedOff),
                          _actions.count(BatchResultState.failed),
                          _actions.count(BatchResultState.canceled),
                          _actions.count(BatchResultState.needsReview),
                          _actions.count(BatchResultState.skipped),
                        ],
                      ),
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
                            context.tr('Result'),
                      ),
                      subtitle: Text(
                        outcome.message ??
                            switch (outcome.state) {
                              BatchResultState.saved => context.tr(
                                'Copy saved.',
                              ),
                              BatchResultState.handedOff => context.tr(
                                'Share sheet closed.',
                              ),
                              BatchResultState.canceled => context.tr(
                                'Canceled; result kept in the app.',
                              ),
                              BatchResultState.skipped => context.tr(
                                'Skipped; no export started.',
                              ),
                              BatchResultState.needsReview => context.tr(
                                'Earlier save needs review.',
                              ),
                              BatchResultState.failed => context.tr(
                                'Export failed; result kept in the app.',
                              ),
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
