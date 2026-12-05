import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Opt-in diagnostic only. No paths, identifiers, media facts or error bodies.
enum StartupStage {
  startup,
  supportRoot,
  retentionRecovery,
  trashRecovery,
  inputs,
  nativeInputRecovery,
  dartInputValidation,
  jobs,
  queue,
  finalRetention,
  temporaryInventory,
}

class StartupTiming {
  StartupTiming({
    required bool debugBuild,
    required bool optedIn,
    required void Function(String) emit,
    int Function()? microseconds,
  }) : enabled = debugBuild && optedIn,
       // Keep the named public sink while storing it privately; `this._emit`
       // would change the constructor API and expose the private field name.
       // ignore: prefer_initializing_formals
       _emit = emit,
       _microseconds = microseconds ?? (() => _clock.elapsedMicroseconds);

  static final _clock = Stopwatch()..start();
  final bool enabled;
  final void Function(String) _emit;
  final int Function() _microseconds;
  final _active = <StartupStage>{};
  final _counts = <StartupStage, (int, int)>{};
  static const eventLimit = 64;
  int _events = 0;

  bool active(StartupStage stage) => enabled && _active.contains(stage);

  /// Disabled path returns the original future without another async wrapper.
  Future<T> phase<T>(StartupStage stage, Future<T> Function() work) {
    if (!enabled ||
        (stage != StartupStage.startup && !active(StartupStage.startup)) ||
        _active.contains(stage)) {
      return work();
    }
    return _observe(stage, work);
  }

  /// Called only after an existing successful verification; adds no I/O.
  void verified(StartupStage stage, int bytes) {
    if (!active(stage) || bytes < 0) return;
    final old = _counts[stage] ?? (0, 0);
    _counts[stage] = (old.$1 + 1, old.$2 + bytes);
  }

  int? _now() {
    try {
      return _microseconds();
    } catch (_) {
      return null;
    }
  }

  void _record(StartupStage stage, String event, int? begin) {
    if (_events >= eventLimit) return;
    _events++;
    final now = _now();
    final count = _counts[stage] ?? (0, 0);
    try {
      _emit(jsonEncode({
        'version': 1,
        'clock': 'dart-monotonic-us',
        'stage': stage.name,
        'event': event,
        'atUs': now,
        'elapsedUs': begin == null || now == null ? null : now - begin,
        'verifiedItems': count.$1,
        'verifiedBytes': count.$2,
      }));
    } catch (_) {
      // Observation must not change work, completion or the original error.
    }
  }

  Future<T> _observe<T>(StartupStage stage, Future<T> Function() work) async {
    _active.add(stage);
    _counts[stage] = (0, 0);
    final begin = _now();
    _record(stage, 'begin', begin);
    try {
      final value = await work();
      _record(stage, 'end', begin);
      return value;
    } catch (_) {
      _record(stage, 'error', begin);
      rethrow;
    } finally {
      _active.remove(stage);
    }
  }
}

const startupTimingOptIn = bool.fromEnvironment(
  'CLIPSAIL_DEBUG_STARTUP_TIMING',
);
final startupTiming = StartupTiming(
  debugBuild: kDebugMode,
  optedIn: startupTimingOptIn,
  emit: (line) => debugPrint('CLIPSAIL_STARTUP $line'),
);
