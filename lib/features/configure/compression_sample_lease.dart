import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../media/compression_sample.dart';
import '../../media/media_engine.dart';
import '../../platform/processing_lifecycle.dart';
import '../../storage/compression_sample_store.dart';
import '../../storage/storage_budget.dart';
import 'conversion_plan.dart';

enum CompressionSampleState {
  reviewed,
  generating,
  ready,
  canceled,
  failed,
  closed,
}

/// Whole-route owner. Native work, player handles and temporary bytes drain in
/// that order before the application operation owner can be released.
class CompressionSampleLease extends ChangeNotifier {
  CompressionSampleLease({
    required this.reviewed,
    required this.engine,
    required this.lifecycle,
    required this.store,
    required this.verify,
    required this.isForeground,
  }) : plan = CompressionSamplePlan.fromFullPlan(reviewed.video);
  final ConversionPlan reviewed;
  final CompressionSamplePlan plan;
  final MediaEngine engine;
  final ProcessingLifecycle lifecycle;
  final CompressionSampleStore store;
  final Future<File> Function() verify;
  final bool Function() isForeground;
  CompressionSampleState state = CompressionSampleState.reviewed;
  CompressionSampleOutput? output;
  MediaFailure? failure;
  ProcessingPolicy? policy;
  double progress = 0;
  MediaStage stage = MediaStage.inspecting;
  CompressionSampleHandle? _handle;
  Future<void>? _generating, _closing;
  Future<void> _canceling = Future.value();
  Future<void> Function()? _disposePlayers;
  bool _closed = false, _canceled = false, _nativeActive = false;
  String? _token;
  int _generation = 0;

  /// Register before any player initialization; cleanup awaits both disposals.
  void bindPlayerDisposal(Future<void> Function() disposePlayers) {
    if (_closed || _disposePlayers != null) throw StateError('Sample closed');
    _disposePlayers = disposePlayers;
  }

  void _check() {
    if (_closed || _canceled || !isForeground()) {
      throw const MediaFailure(MediaError.canceled);
    }
  }

  Future<void> generate() {
    // A lease produces one sample only. Retry requires a fresh explicit review.
    if (_closed || state != CompressionSampleState.reviewed) {
      return Future.value();
    }
    state = CompressionSampleState.generating;
    _generating = Future<void>.microtask(_generate);
    notifyListeners();
    return _generating!;
  }

  Future<void> _generate() async {
    var success = false;
    var admissionStarted = false;
    CompressionSampleOutput? candidate;
    final token =
        'sample-${DateTime.now().microsecondsSinceEpoch}-${++_generation}';
    _token = token;
    try {
      _check();
      await verify();
      _check();
      admissionStarted = true;
      policy = await lifecycle.begin(token, (_) {
        if (_token == token) cancel().ignore();
      });
      _check();
      final input = await verify();
      _check();
      await store.cleanAbandoned();
      _check();
      _handle = await store.create();
      _check();
      final sampleEngine = engine;
      if (sampleEngine is! CompressionSampleEngine) {
        throw const MediaFailure(MediaError.unsupportedEncoder);
      }
      _nativeActive = true;
      CompressionSampleOutput generated;
      try {
        generated = await (sampleEngine as CompressionSampleEngine)
            .generateCompressionSample(
              input: input,
              ownedDirectory: _handle!.directory,
              plan: plan,
              onProgress: (fraction) {
                if (_closed || _canceled || _token != token) return;
                progress = fraction.clamp(0, 1);
                lifecycle.progress(token, progress, stage);
                notifyListeners();
              },
              onStage: (value) {
                if (_closed || _canceled || _token != token) return;
                stage = value;
                lifecycle.progress(token, progress, stage);
                notifyListeners();
              },
            );
      } finally {
        _nativeActive = false;
        await _canceling;
      }
      _check();
      await verify();
      _check();
      if (await lifecycle.stopReason(token) != null) {
        throw const MediaFailure(MediaError.canceled);
      }
      _check();
      candidate = generated;
      success = true;
    } catch (error) {
      failure = error is MediaFailure
          ? error
          : MediaFailure(
              isDiskFull(error)
                  ? MediaError.insufficientStorage
                  : MediaError.inputUnavailable,
            );
      state = failure!.code == MediaError.canceled
          ? CompressionSampleState.canceled
          : CompressionSampleState.failed;
    } finally {
      await _canceling;
      var released = false;
      try {
        if (admissionStarted) await lifecycle.finish(token, success: success);
        released = true;
        // Unlike a committed job receipt, an ephemeral candidate has no durable
        // completion boundary. Stops during native release still win exposure.
        if (success) {
          _check();
          // Release may have awaited native callbacks. Rebind the original and
          // capabilities before allowing either player to see the candidate.
          await verify();
          _check();
          output = candidate;
          state = CompressionSampleState.ready;
        }
      } catch (error) {
        output = null;
        failure = error is MediaFailure
            ? error
            : MediaFailure(
                isDiskFull(error)
                    ? MediaError.insufficientStorage
                    : released
                    ? MediaError.inputUnavailable
                    : MediaError.lifecycleUnavailable,
              );
        state = failure!.code == MediaError.canceled
            ? CompressionSampleState.canceled
            : CompressionSampleState.failed;
      }
      if (_token == token) _token = null;
      if (!_closed) notifyListeners();
    }
  }

  Future<void> cancel() {
    _canceled = true;
    if (_nativeActive) {
      _canceling = _canceling.then((_) async {
        if (_nativeActive) {
          try {
            await engine.cancel();
          } catch (_) {
            // Still drain the active native future before releasing ownership.
          }
        }
      });
    }
    return _canceling;
  }

  void background() {
    cancel().ignore();
  }

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    await cancel();
    await _generating;
    await _canceling;
    // Never delete a sample while either platform player still holds it.
    await _disposePlayers?.call();
    await _handle?.close();
    output = null;
    state = CompressionSampleState.closed;
    super.dispose();
  }
}
