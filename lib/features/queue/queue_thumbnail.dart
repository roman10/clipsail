import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../storage/result_thumbnail_store.dart';
import 'card_surface.dart';

/// One viewport's memory only. Keys bind immutable job/source/result identity,
/// never queue position. A running encode can reuse pixels, never start reads.
class QueueThumbnailController extends ChangeNotifier {
  QueueThumbnailController(this.session);
  final ConverterSession session;
  final _images = <String, Uint8List>{};
  final _attempted = <String>{};
  List<JobRecord> _wanted = [];
  Timer? _timer;
  Future<void>? _work;
  String? _active;
  bool _enabled = false, _disposed = false, _readable = true;
  String key(JobRecord job) => jsonEncode([
    job.id,
    job.inputPath,
    job.sourceBytes,
    job.sourceSha256,
    job.request.toJson(),
    if (job.state == JobState.completed)
      [job.resultPath, job.resultBytes, job.resultSha256, job.actual?.toJson()],
  ]);
  Uint8List? image(JobRecord job) =>
      _enabled && session.queueThumbnailEligible(job)
      ? _images[key(job)]
      : null;

  void pause() {
    _readable = false;
    _timer?.cancel();
    _timer = null;
    if (_active != null) {
      _attempted.remove(_active);
      session.stopLibraryThumbnail().ignore();
    }
  }

  void update(
    List<JobRecord> jobs, {
    required bool enabled,
    bool readable = true,
  }) {
    if (_disposed) return;
    _enabled = enabled;
    _readable = readable;
    _wanted = enabled
        ? jobs
              .where(session.queueThumbnailEligible)
              .take(ResultThumbnailStore.maximumEntries)
              .toList()
        : [];
    final keys = _wanted.map(key).toSet();
    var pruned = false;
    _images.removeWhere((k, bytes) {
      if (keys.contains(k)) return false;
      _evict(bytes);
      pruned = true;
      return true;
    });
    _attempted.removeWhere((k) => !keys.contains(k));
    if (pruned) notifyListeners();
    if (_active != null && (!keys.contains(_active) || !enabled)) {
      session.stopLibraryThumbnail().ignore();
    }
    if (!enabled ||
        !readable ||
        session.isBusy ||
        _work != null ||
        _timer != null ||
        _wanted.every((j) => _attempted.contains(key(j)))) {
      return;
    }
    _timer = Timer(const Duration(milliseconds: 250), () {
      _timer = null;
      if (_disposed || !_enabled || !_readable || session.isBusy) return;
      _work = _run().whenComplete(() {
        _work = null;
      });
    });
  }

  Future<void> _run() async {
    final epoch = session.thumbnailEpoch;
    for (final job in List<JobRecord>.of(_wanted)) {
      final identity = key(job);
      bool current() =>
          !_disposed &&
          _enabled &&
          _readable &&
          session.thumbnailEpoch == epoch &&
          _wanted.any((j) => key(j) == identity) &&
          session.queueThumbnailEligible(job);
      if (!current() || session.isBusy) break;
      if (!_attempted.add(identity)) continue;
      _active = identity;
      final bytes = await session.queueThumbnail(job, current);
      _active = null;
      if (!current()) break;
      if (bytes != null) _images[identity] = bytes;
      if (!_disposed) notifyListeners();
    }
  }

  static void _evict(Uint8List bytes) {
    // Image.memory(cacheWidth:320) uses a resized provider/cache key.
    ResizeImage.resizeIfNeeded(
      ResultThumbnailStore.maximumEdge,
      null,
      MemoryImage(bytes),
    ).evict().ignore();
  }

  @override
  void dispose() {
    _disposed = true;
    _enabled = false;
    _timer?.cancel();
    if (_active != null) session.stopLibraryThumbnail().ignore();
    for (final bytes in _images.values) {
      _evict(bytes);
    }
    _images.clear();
    super.dispose();
  }
}

/// The Queue tab remains mounted in IndexedStack. Tab, route, lifecycle and
/// actual clipped viewport eligibility are all required, not merely mount.
class QueueThumbnailScope extends StatefulWidget {
  const QueueThumbnailScope({
    super.key,
    required this.session,
    required this.active,
    required this.child,
  });
  final ConverterSession session;
  final bool active;
  final Widget child;
  @override
  State<QueueThumbnailScope> createState() => _QueueThumbnailScopeState();
}

class _QueueThumbnailScopeState extends State<QueueThumbnailScope>
    with WidgetsBindingObserver {
  late QueueThumbnailController controller;
  final rows = <_QueueThumbnailState>{};
  bool pending = false, scrolling = false;
  final pointers = <int>{};
  bool foreground =
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    bind();
  }

  void bind() {
    controller = QueueThumbnailController(widget.session)..addListener(changed);
    widget.session.addListener(schedule);
  }

  void changed() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(QueueThumbnailScope old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session) {
      old.session.removeListener(schedule);
      controller.dispose();
      bind();
    }
    if (!widget.active) controller.update([], enabled: false);
    schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (!foreground) controller.update([], enabled: false);
    schedule();
  }

  void schedule() {
    if (pending || !mounted) return;
    pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      pending = false;
      if (!mounted) return;
      final enabled =
          widget.active &&
          foreground &&
          (ModalRoute.of(context)?.isCurrent ?? true) &&
          TickerMode.valuesOf(context).enabled;
      final visible = <JobRecord>[];
      if (enabled) {
        for (final row in rows.toList()) {
          if (!row.mounted) continue;
          final box = row.context.findRenderObject();
          final scroll = Scrollable.maybeOf(row.context)?.context
              .findRenderObject();
          if (box is! RenderBox ||
              !box.attached ||
              !box.hasSize ||
              scroll is! RenderBox ||
              !scroll.attached ||
              !scroll.hasSize) {
            continue;
          }
          final screen = Offset.zero & MediaQuery.sizeOf(context);
          final viewport = (scroll.localToGlobal(Offset.zero) & scroll.size)
              .intersect(screen);
          if (!viewport.isEmpty &&
              viewport.overlaps(box.localToGlobal(Offset.zero) & box.size)) {
            visible.add(row.widget.job);
          }
        }
      }
      controller.update(
        visible,
        enabled: enabled,
        readable: pointers.isEmpty && !scrolling,
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.session.removeListener(schedule);
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active ||
        !foreground ||
        !(ModalRoute.of(context)?.isCurrent ?? true) ||
        !TickerMode.valuesOf(context).enabled) {
      controller.update([], enabled: false);
    }
    schedule();
    return _QueueThumbnailOwner(
      state: this,
      child: Listener(
        onPointerDown: (event) {
          pointers.add(event.pointer);
          controller.pause();
        },
        onPointerUp: (event) {
          pointers.remove(event.pointer);
          schedule();
        },
        onPointerCancel: (event) {
          pointers.remove(event.pointer);
          schedule();
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: (event) {
            if (event is ScrollStartNotification) {
              scrolling = true;
              controller.pause();
            }
            if (event is ScrollEndNotification) scrolling = false;
            schedule();
            return false;
          },
          child: widget.child,
        ),
      ),
    );
  }
}

class _QueueThumbnailOwner extends InheritedWidget {
  const _QueueThumbnailOwner({required this.state, required super.child});
  final _QueueThumbnailScopeState state;
  @override
  bool updateShouldNotify(_QueueThumbnailOwner old) => true;
}

class QueueThumbnail extends StatefulWidget {
  const QueueThumbnail({
    super.key,
    required this.job,
    required this.size,
    required this.icon,
  });
  final JobRecord job;
  final double size;
  final IconData icon;
  @override
  State<QueueThumbnail> createState() => _QueueThumbnailState();
}

class _QueueThumbnailState extends State<QueueThumbnail> {
  _QueueThumbnailScopeState? owner;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = context
        .dependOnInheritedWidgetOfExactType<_QueueThumbnailOwner>()
        ?.state;
    if (owner != next) {
      owner?.rows.remove(this);
      owner = next;
      owner?.rows.add(this);
    }
    owner?.schedule();
  }

  @override
  void didUpdateWidget(QueueThumbnail old) {
    super.didUpdateWidget(old);
    owner?.schedule();
  }

  @override
  void dispose() {
    owner?.rows.remove(this);
    owner?.schedule();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = owner?.controller.image(widget.job);
    final fallback = TypeTile(icon: widget.icon, size: widget.size);
    return ExcludeSemantics(
      child: bytes == null
          ? fallback
          : ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.memory(
                bytes,
                width: widget.size,
                height: widget.size,
                fit: BoxFit.cover,
                cacheWidth: ResultThumbnailStore.maximumEdge,
                errorBuilder: (_, _, _) => fallback,
              ),
            ),
    );
  }
}
