import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../shared/route_visibility.dart';
import '../../storage/result_thumbnail_store.dart';
import '../thumbnails/job_thumbnail_cache.dart';
import 'card_surface.dart';

/// Queue previews of source (and finished) media. Keys bind immutable
/// job/source/result identity, never queue position, so a running encode can
/// keep showing a finished preview; it never starts reads (session busy).
class QueueThumbnailController extends JobThumbnailCache {
  QueueThumbnailController(super.session);

  @override
  String key(JobRecord job) => jsonEncode([
    job.id,
    job.inputPath,
    job.sourceBytes,
    job.sourceSha256,
    job.request.toJson(),
    if (job.state == JobState.completed)
      [job.resultPath, job.resultBytes, job.resultSha256, job.actual?.toJson()],
  ]);

  @override
  bool eligible(JobRecord job) => session.queueThumbnailEligible(job);

  @override
  Future<Uint8List?> fetch(JobRecord job, bool Function() current) =>
      session.queueThumbnail(job, current);
}

/// The Queue tab remains mounted in IndexedStack. New reads need the tab
/// active, the app in the foreground, the route in front and the row in the
/// actual clipped viewport. Hiding only pauses; finished previews stay until
/// the app is backgrounded or the system reports memory pressure.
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
    if (!foreground) controller.stop().ignore();
    schedule();
  }

  @override
  void didHaveMemoryPressure() {
    controller.stop().ignore();
    schedule();
  }

  void schedule() {
    if (pending || !mounted) return;
    pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      pending = false;
      if (!mounted) return;
      final enabled = widget.active && foreground && routeOnScreen(context);
      // A popup keeps previews shown but must not start native work.
      final inFront = routeInFront(context);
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
          // Measure in the scroll viewport's own space: a route transition
          // moves the whole page (Android slides it off screen while a page
          // pops), which must not read as rows scrolling away and prune them.
          final bounds = MatrixUtils.transformRect(
            box.getTransformTo(scroll),
            Offset.zero & box.size,
          );
          if ((Offset.zero & scroll.size).overlaps(bounds)) {
            visible.add(row.widget.job);
          }
        }
      }
      controller.update(
        visible,
        enabled: enabled,
        readable: pointers.isEmpty && !scrolling && inFront,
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
    if (!widget.active || !foreground || !routeOnScreen(context)) {
      controller.update([], enabled: false);
    }
    schedule();
    return _QueueThumbnailOwner(
      state: this,
      child: Listener(
        onPointerDown: (event) {
          pointers.add(event.pointer);
          controller.pause().ignore();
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
              controller.pause().ignore();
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
