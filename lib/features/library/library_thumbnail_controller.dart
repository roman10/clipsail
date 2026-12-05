import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../storage/result_thumbnail_store.dart';

/// Grid opts into previews; compact list keeps type icons. At most 32
/// current rows are retained, and one receipt/native operation runs at a time.
class LibraryThumbnailController extends ChangeNotifier {
  LibraryThumbnailController(this.session);
  final ConverterSession session;
  final _images = <String, Uint8List>{};
  final _attempted = <String>{};
  List<JobRecord> _wanted = [];
  Timer? _timer;
  Future<void>? _work;
  bool _enabled = false, _disposed = false;
  String? _activeKey;
  String key(JobRecord job) =>
      '${job.id}:${job.resultSha256}:${job.resultPath}:${job.resultBytes}:${job.sourceSha256}:${job.sourceBytes}:${jsonEncode(job.request.toJson())}';
  Uint8List? image(JobRecord job) =>
      job.state == JobState.completed &&
          !job.resultDeletionPending &&
          !job.historyRemoved
      ? _images[key(job)]
      : null;

  void update(List<JobRecord> jobs, {required bool enabled}) {
    if (_disposed) return;
    final next = jobs
        .where(
          (j) =>
              j.state == JobState.completed &&
              j.resultSha256 != null &&
              j.request.operation == JobOperation.video &&
              !j.historyRemoved &&
              !j.resultDeletionPending,
        )
        .take(ResultThumbnailStore.maximumEntries)
        .toList();
    final keys = next.map(key).toSet();
    var pruned = false;
    _images.removeWhere((k, bytes) {
      if (keys.contains(k)) return false;
      MemoryImage(bytes).evict().ignore();
      pruned = true;
      return true;
    });
    _attempted.removeWhere((k) => !keys.contains(k));
    _wanted = next;
    if (pruned) notifyListeners();
    if (_activeKey != null && !keys.contains(_activeKey)) {
      session.stopLibraryThumbnail().ignore();
    }
    _enabled = enabled;
    if (!enabled) {
      stop().ignore();
      return;
    }
    if (_work != null ||
        _timer != null ||
        session.isBusy ||
        next.every((job) => _attempted.contains(key(job)))) {
      return;
    }
    _timer = Timer(const Duration(milliseconds: 250), () {
      _timer = null;
      if (_enabled && !_disposed && !session.isBusy) {
        _work = _run().whenComplete(() {
          _work = null;
          if (!_disposed) notifyListeners();
        });
      }
    });
  }

  Future<void> _run() async {
    final epoch = session.thumbnailEpoch;
    for (final job in List<JobRecord>.of(_wanted)) {
      final identity = key(job);
      bool current() =>
          !_disposed &&
          _enabled &&
          session.thumbnailEpoch == epoch &&
          _wanted.any((j) => key(j) == identity);
      if (!current() || session.isBusy) break;
      if (!_attempted.add(identity)) continue;
      _activeKey = identity;
      final bytes = await session.libraryThumbnail(job, current);
      _activeKey = null;
      if (!current()) break;
      if (bytes != null) _images[identity] = bytes;
      if (!_disposed) notifyListeners();
      // Yield between rows; every request reacquires the owner independently.
      await Future<void>.value();
    }
  }

  Future<void> stop() async {
    _enabled = false;
    for (final bytes in _images.values) {
      MemoryImage(bytes).evict().ignore();
    }
    _images.clear();
    _attempted.clear();
    _timer?.cancel();
    _timer = null;
    if (_work != null) {
      await session.stopLibraryThumbnail();
      await _work;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    stop().ignore();
    _images.clear();
    super.dispose();
  }
}
