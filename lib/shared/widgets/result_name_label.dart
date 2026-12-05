import 'package:flutter/material.dart';

import '../../jobs/job_record.dart';
import '../../results/result_name_store.dart';

/// Cache the metadata read across progress ticks, and refresh after an explicit
/// rename or when the receipt-backed result identity changes.
class ResultNameLabel extends StatefulWidget {
  const ResultNameLabel({
    super.key,
    required this.store,
    required this.job,
    required this.fallback,
    this.style,
  });
  final ResultNameStore store;
  final JobRecord job;
  final String fallback;
  final TextStyle? style;
  @override
  State<ResultNameLabel> createState() => _ResultNameLabelState();
}

class _ResultNameLabelState extends State<ResultNameLabel> {
  late Future<String?> _name;
  late int _generation;
  void _load() {
    _generation = widget.store.generation;
    final digest = widget.job.resultSha256;
    _name = digest == null
        ? Future.value()
        : widget.store
              .read(widget.job.id, digest)
              .then((record) => record?.name, onError: (Object _) => null);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ResultNameLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store ||
        oldWidget.job.id != widget.job.id ||
        oldWidget.job.resultSha256 != widget.job.resultSha256 ||
        _generation != widget.store.generation) {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: _name,
    builder: (context, snapshot) =>
        Text(snapshot.data ?? widget.fallback, style: widget.style),
  );
}
