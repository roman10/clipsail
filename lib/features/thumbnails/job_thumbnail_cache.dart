import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../storage/result_thumbnail_store.dart';

/// Bounded, per-screen memory of optional job previews, generated one row at
/// a time through the session's exclusive (preemptible) native owner.
///
/// Showing and generating are separate:
/// - [image] serves finished previews whenever the job is still [eligible]
///   under the same [key]. Hiding the screen (tab, route, popup) only pauses;
///   it never drops finished previews, so returning shows them at once.
/// - [update] with `enabled` and `readable` lets new work start (after a short
///   settle delay) for the visible rows it is given; it also prunes previews
///   for rows no longer wanted.
/// - [stop] drops everything (backgrounding, memory pressure, dispose).
abstract class JobThumbnailCache extends ChangeNotifier {
  JobThumbnailCache(this.session);
  final ConverterSession session;

  final _images = <String, Uint8List>{};
  final _attempted = <String>{};
  List<JobRecord> _wanted = const [];
  Timer? _timer;
  Future<void>? _work;
  String? _active;
  bool _enabled = false, _disposed = false;

  /// Immutable identity of the pixels a job would show.
  String key(JobRecord job);

  /// Whether [job] may show or generate a preview now.
  bool eligible(JobRecord job);

  /// Generates one preview; must give up when [current] turns false.
  @protected
  Future<Uint8List?> fetch(JobRecord job, bool Function() current);

  Uint8List? image(JobRecord job) => eligible(job) ? _images[key(job)] : null;

  /// [jobs] are the rows currently on screen. A disabled caller (hidden) only
  /// pauses; [readable] false (scrolling, finger down, a route in front)
  /// keeps the visible window but starts no native work.
  void update(
    List<JobRecord> jobs, {
    required bool enabled,
    bool readable = true,
  }) {
    if (_disposed) return;
    if (!enabled) {
      // A hidden caller reports no visible rows; pruning against that would
      // drop every finished preview. Stale entries never render (see [image]).
      pause().ignore();
      return;
    }
    final next = jobs
        .where(eligible)
        .take(ResultThumbnailStore.maximumEntries)
        .toList();
    final keys = next.map(key).toSet();
    var pruned = false;
    _images.removeWhere((k, bytes) {
      if (keys.contains(k)) return false;
      _evict(bytes);
      pruned = true;
      return true;
    });
    _attempted.removeWhere((k) => !keys.contains(k));
    _wanted = next;
    if (pruned) notifyListeners();
    if (_active != null && !keys.contains(_active)) {
      session.stopLibraryThumbnail().ignore();
    }
    if (!readable) {
      pause().ignore();
      return;
    }
    _enabled = true;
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
          _wanted.any((j) => key(j) == identity) &&
          eligible(job);
      if (!current() || session.isBusy) break;
      if (!_attempted.add(identity)) continue;
      _active = identity;
      final bytes = await fetch(job, current);
      _active = null;
      if (!current()) {
        // Preempted (pause, Start, a review), not failed: let a later run
        // retry this row instead of leaving it on the type icon.
        _attempted.remove(identity);
        break;
      }
      if (bytes != null) _images[identity] = bytes;
      if (!_disposed) notifyListeners();
      // Yield between rows; every request reacquires the owner independently.
      await Future<void>.value();
    }
  }

  /// Cancels pending and in-flight native work but keeps finished previews.
  /// Completes once the native work has actually drained.
  Future<void> pause() async {
    _enabled = false;
    _timer?.cancel();
    _timer = null;
    // Done before awaiting: the in-flight result is discarded (`_enabled` is
    // false), and a run started by a later enable must keep its own marks.
    _attempted.removeWhere((k) => !_images.containsKey(k));
    if (_work != null) {
      await session.stopLibraryThumbnail();
      await _work;
    }
  }

  /// Drops every finished preview, then pauses work.
  Future<void> stop() {
    _enabled = false;
    final dropped = _images.isNotEmpty;
    for (final bytes in _images.values) {
      _evict(bytes);
    }
    _images.clear();
    _attempted.clear();
    if (dropped && !_disposed) notifyListeners();
    return pause();
  }

  static void _evict(Uint8List bytes) {
    final image = MemoryImage(bytes);
    image.evict().ignore();
    // Image.memory(cacheWidth:) caches under a resized key. Rows decoded at
    // another width are left to the image cache's own LRU bound.
    ResizeImage.resizeIfNeeded(
      ResultThumbnailStore.maximumEdge,
      null,
      image,
    ).evict().ignore();
  }

  @override
  void dispose() {
    _disposed = true;
    stop().ignore();
    super.dispose();
  }
}
