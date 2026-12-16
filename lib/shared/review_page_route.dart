import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// Keep the existing flat navigator and replacement/return contracts.
PageRoute<T> reviewPageRoute<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => Theme.of(context).platform == TargetPlatform.iOS
    ? ReviewSheetRoute<T>(builder: builder)
    : MaterialPageRoute<T>(builder: builder);

bool isReviewSheet(BuildContext context) =>
    ModalRoute.of(context) is ReviewSheetRoute;

/// Use one dismissal predicate for PopScope and live iOS gesture decisions.
/// The closure reads the existing owner even before its next widget rebuild.
class ReviewPopScope<T> extends StatefulWidget {
  const ReviewPopScope({
    super.key,
    required this.canPop,
    required this.child,
    this.onBlocked,
  });

  final bool Function() canPop;

  /// Called when a back request was rejected by [canPop].
  final VoidCallback? onBlocked;
  final Widget child;

  @override
  State<ReviewPopScope<T>> createState() => _ReviewPopScopeState<T>();
}

class _ReviewPopScopeState<T> extends State<ReviewPopScope<T>> {
  ReviewSheetRoute<dynamic>? _route;
  bool _liveGuard() => widget.canPop();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final sheet = route is ReviewSheetRoute<dynamic> ? route : null;
    if (!identical(_route, sheet)) {
      _route?._guards.remove(_liveGuard);
      _route = sheet;
      _route?._guards.add(_liveGuard);
    }
  }

  @override
  void deactivate() {
    // Descendant PopScope disposal can ask the route for popDisposition.
    // Its context-reading live predicate must already be detached then.
    _route?._guards.remove(_liveGuard);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _route?._guards.add(_liveGuard);
  }

  @override
  Widget build(BuildContext context) => PopScope<T>(
    canPop: widget.canPop(),
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) widget.onBlocked?.call();
    },
    child: widget.child,
  );

  @override
  void dispose() {
    _route?._guards.remove(_liveGuard);
    super.dispose();
  }
}

/// The pinned SDK's drag controller animates out even after a rejected pop.
/// Keep that controller disabled; the local gesture restores a rejected sheet.
class ReviewSheetRoute<T> extends CupertinoSheetRoute<T> {
  ReviewSheetRoute({required WidgetBuilder builder})
    : super(
        enableDrag: false,
        scrollableBuilder: (context, _) => builder(context),
      );

  final _guards = <bool Function()>{};
  _ReviewSheetGesture? _gesture;
  bool _pointerActive = false;
  bool _acceptedPop = false;
  bool _disposed = false;

  @override
  RoutePopDisposition get popDisposition => _guards.any((guard) => !guard())
      ? RoutePopDisposition.doNotPop
      : super.popDisposition;

  @override
  bool didPop(T? result) {
    if (popDisposition == RoutePopDisposition.doNotPop) {
      onPopInvokedWithResult(false, result);
      return false;
    }
    final accepted = super.didPop(result);
    if (accepted) {
      _acceptedPop = true;
    }
    return accepted;
  }

  bool get _canDismiss =>
      !_disposed &&
      !_acceptedPop &&
      isActive &&
      isCurrent &&
      !willHandlePopInternally &&
      popDisposition == RoutePopDisposition.pop;

  void _beginDrag() {
    if (!_canDismiss ||
        controller?.isCompleted != true ||
        _gesture != null ||
        navigator!.userGestureInProgress) {
      return;
    }
    _gesture = _ReviewSheetGesture(navigator!);
    _pointerActive = true;
  }

  void _finish(_ReviewSheetGesture gesture) {
    gesture.finish();
    if (identical(_gesture, gesture)) {
      _gesture = null;
    }
  }

  void _restore(_ReviewSheetGesture gesture) {
    _pointerActive = false;
    if (_disposed) {
      _finish(gesture);
    } else if (_acceptedPop || !isActive) {
      unawaited(completed.whenComplete(() => _finish(gesture)));
    } else {
      controller!
          .animateTo(
            1,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
          )
          .whenCompleteOrCancel(() => _finish(gesture));
    }
  }

  void _updateDrag(double delta, double height) {
    final gesture = _gesture;
    if (!_pointerActive || gesture == null) {
      return;
    }
    if (!_canDismiss) {
      _restore(gesture);
      return;
    }
    controller!.value -= delta / height;
  }

  Future<void> _endDrag(
    double velocity,
    double height, {
    bool canceled = false,
  }) async {
    final gesture = _gesture;
    if (!_pointerActive || gesture == null) {
      return;
    }
    _pointerActive = false;
    final normalizedVelocity = velocity / height;
    final dismiss =
        !canceled &&
        _canDismiss &&
        (normalizedVelocity.abs() >= 2
            ? normalizedVelocity > 0
            : controller!.value <= 0.52);
    if (!dismiss) {
      _restore(gesture);
      return;
    }
    try {
      // Rechecks live guards after willPop's asynchronous boundary. A handled
      // rejection is not dismissal, and must restore the visible current route.
      await navigator!.maybePop<T>();
    } finally {
      _restore(gesture);
    }
  }

  @override
  Widget buildContent(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final height = constraints.maxHeight;
      return GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: (_) {
          if (height.isFinite && height > 0) {
            _beginDrag();
          }
        },
        onVerticalDragUpdate: (details) {
          if (height.isFinite && height > 0) {
            _updateDrag(details.primaryDelta ?? 0, height);
          }
        },
        onVerticalDragEnd: (details) {
          if (height.isFinite && height > 0) {
            unawaited(_endDrag(details.velocity.pixelsPerSecond.dy, height));
          }
        },
        onVerticalDragCancel: () =>
            unawaited(_endDrag(0, height, canceled: true)),
        child: super.buildContent(context),
      );
    },
  );

  @override
  void dispose() {
    _disposed = true;
    final gesture = _gesture;
    if (gesture != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _finish(gesture));
    }
    super.dispose();
  }
}

class _ReviewSheetGesture {
  _ReviewSheetGesture(this.navigator) {
    navigator.didStartUserGesture();
  }

  final NavigatorState navigator;
  bool _finished = false;

  void finish() {
    if (_finished) {
      return;
    }
    _finished = true;
    if (navigator.mounted) {
      navigator.didStopUserGesture();
    }
  }
}
