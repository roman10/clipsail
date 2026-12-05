import 'dart:math';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../diagnostics/startup_timing.dart';
import 'input_store.dart';
import 'input_types.dart';

class InputController extends ChangeNotifier {
  InputController(this.store, this.platform);
  final InputStore store;
  final InputPlatform platform;
  final _entries = <StagedInput>[];
  List<StagedInput> get entries => List.unmodifiable(_entries);
  final warnings = <String>[];
  String? _attempt;
  bool _initializing = false;
  bool get isBusy => _attempt != null || _initializing;
  InputProgress progress = const InputProgress(InputPhase.choosing, 0, null);
  Future<void> initialize() async {
    if (isBusy) throw const InputFailure(InputError.busy);
    _initializing = true;
    try {
      final recovered = await startupTiming.phase(
        StartupStage.nativeInputRecovery, platform.recover,
      );
      _entries.clear();
      warnings.clear();
      if (recovered.interrupted > 0) {
        warnings.add(
          'An earlier import was interrupted. Select that media again; no import was restarted.',
        );
      }
      if (recovered.retainedWarnings > 0) {
        warnings.add(
          'Some import metadata could not be recovered. Its files were retained.',
        );
      }
      await startupTiming.phase(StartupStage.dartInputValidation, () async {
        for (final attempt in recovered.attempts) {
          try {
            final input = await store.read(attempt);
            _entries.add(input);
            startupTiming.verified(StartupStage.dartInputValidation, input.bytes);
          } catch (_) {
            warnings.add(
              'An imported copy failed its integrity check. Its files were retained.',
            );
          }
        }
      });
      _entries.sort((a, b) => b.attempt.compareTo(a.attempt));
    } finally {
      _initializing = false;
      notifyListeners();
    }
  }

  Future<StagedInput?> acquire(InputKind kind) async {
    if (isBusy) throw const InputFailure(InputError.busy);
    final attempt =
        '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32).toRadixString(16)}';
    _attempt = attempt;
    progress = const InputProgress(InputPhase.choosing, 0, null);
    notifyListeners();
    try {
      final staged = await platform.acquire(
        attempt: attempt,
        kind: kind,
        onProgress: (p) {
          progress = p;
          notifyListeners();
        },
      );
      if (!staged) return null;
      // A native success callback is insufficient without a committed receipt
      // and an independently matching private file.
      final input = await store.read(attempt);
      if (input.kind != kind) {
        throw const InputFailure(InputError.verificationFailed);
      }
      _entries.insert(0, input);
      return input;
    } on FormatException {
      throw const InputFailure(InputError.verificationFailed);
    } on FileSystemException {
      throw const InputFailure(InputError.verificationFailed);
    } finally {
      _attempt = null;
      notifyListeners();
    }
  }

  Future<void> cancel() async {
    final attempt = _attempt;
    if (attempt != null) await platform.cancel(attempt);
  }
}
