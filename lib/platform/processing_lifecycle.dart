import 'dart:async';

import 'package:flutter/services.dart';

import '../media/media_types.dart';

enum ProcessingPolicy { foregroundService, continuedProcessing, foregroundOnly }

enum ProcessingStop { interrupted, canceled }

/// A user-started processing lease. It never owns provider acquisition/export
/// or authorizes restarting a persisted job after process death.
abstract interface class ProcessingLifecycle {
  Future<ProcessingPolicy> begin(
    String token,
    void Function(ProcessingStop) stop,
  );
  void progress(String token, double fraction, MediaStage stage);
  Future<ProcessingStop?> stopReason(String token);
  Future<void> finish(String token, {required bool success});
}

class NativeProcessingLifecycle implements ProcessingLifecycle {
  NativeProcessingLifecycle({MethodChannel? channel})
    : _channel =
          channel ??
          const MethodChannel('video_converter/processing_lifecycle') {
    _channel.setMethodCallHandler(_event);
  }
  final MethodChannel _channel;
  String? _token;
  void Function(ProcessingStop)? _stop;
  Future<void> _updates = Future.value();
  int _percent = -1;
  MediaStage? _stage;
  bool _stopped = false;
  ProcessingStop? _reason;
  Future<dynamic> _event(MethodCall call) async {
    final args = call.arguments;
    if (call.method != 'stop' || args is! Map || args['token'] != _token) {
      return;
    }
    final reason = args['reason'];
    if (reason != 'interrupted' && reason != 'canceled') return;
    _stopped = true;
    _reason = reason == 'canceled'
        ? ProcessingStop.canceled
        : ProcessingStop.interrupted;
    _stop?.call(
      reason == 'canceled'
          ? ProcessingStop.canceled
          : ProcessingStop.interrupted,
    );
  }

  Future<ProcessingPolicy> policy() async => ProcessingPolicy.values.byName(
    (await _channel.invokeMethod<String>('policy'))!,
  );

  @override
  Future<ProcessingPolicy> begin(
    String token,
    void Function(ProcessingStop) stop,
  ) async {
    if (_token != null) throw const MediaFailure(MediaError.busy);
    _token = token;
    _stop = stop;
    _percent = -1;
    _stage = null;
    _stopped = false;
    _reason = null;
    _updates = Future.value();
    try {
      final value = await _channel
          .invokeMethod<String>('begin', {'token': token})
          .timeout(const Duration(seconds: 10));
      return ProcessingPolicy.values.byName(value!);
    } catch (_) {
      // finish is idempotent and also abandons a pending native request.
      await finish(token, success: false);
      throw const MediaFailure(MediaError.lifecycleUnavailable);
    }
  }

  @override
  void progress(String token, double fraction, MediaStage stage) {
    if (token != _token || !fraction.isFinite) return;
    final percent = (fraction.clamp(0, .99) * 100).floor().clamp(
      _percent < 0 ? 0 : _percent,
      99,
    );
    if (percent == _percent && stage == _stage) return;
    _percent = percent;
    _stage = stage;
    _updates = _updates.then((_) async {
      if (_token != token || _stopped) return;
      try {
        await _channel
            .invokeMethod<void>('progress', {
              'token': token,
              'percent': percent,
              'stage': stage.name,
            })
            .timeout(const Duration(seconds: 2));
      } catch (_) {
        if (_token == token) {
          _stopped = true;
          _stop?.call(ProcessingStop.interrupted);
        }
      }
    });
  }

  @override
  Future<ProcessingStop?> stopReason(String token) async {
    if (_token != token) return null;
    try {
      final reason = await _channel
          .invokeMethod<String>('stopReason', {'token': token})
          .timeout(const Duration(seconds: 2));
      if (reason == 'interrupted') return ProcessingStop.interrupted;
      if (reason == 'canceled') return ProcessingStop.canceled;
    } catch (_) {
      /* The received event is still valid private evidence. */
    }
    return _reason;
  }

  @override
  Future<void> finish(String token, {required bool success}) async {
    if (_token != token) return;
    await _updates;
    try {
      // Retrying release is safe: it is token-bound and cannot start media or
      // provider work. Never turn a committed result into failure on release.
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          await _channel
              .invokeMethod<void>('finish', {
                'token': token,
                'success': success,
              })
              .timeout(const Duration(seconds: 2));
          break;
        } catch (_) {
          /* Native OS expiry remains a terminal release path. */
        }
      }
    } finally {
      if (_token == token) {
        _token = null;
        _stop = null;
      }
    }
  }
}
