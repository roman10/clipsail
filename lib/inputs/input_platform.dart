import 'package:flutter/services.dart';

import '../diagnostics/startup_timing.dart';
import 'input_types.dart';
export 'input_types.dart';

class MethodInputPlatform implements InputPlatform {
  static const _methods = MethodChannel('video_converter/input_platform');
  static final _events = const EventChannel('video_converter/input_events')
      .receiveBroadcastStream();
  Future<T?> _call<T>(String method, Map<String, Object?> args) async {
    try {
      return await _methods.invokeMethod<T>(method, args);
    } on PlatformException catch (error) {
      throw InputFailure(
        InputError.values.where((c) => c.name == error.code).firstOrNull ??
            InputError.failed,
      );
    } on MissingPluginException {
      throw const InputFailure(InputError.failed);
    }
  }

  @override
  Future<bool> acquire({
    required String attempt,
    required InputKind kind,
    required void Function(InputProgress) onProgress,
  }) async {
    final subscription = _events.listen((dynamic event) {
      if (event is! Map || event['attempt'] != attempt) return;
      final phase = InputPhase.values
          .where((p) => p.name == event['phase'])
          .firstOrNull;
      final bytes = event['bytes'];
      final total = event['total'];
      if (phase != null &&
          bytes is int &&
          bytes >= 0 &&
          (total == null || total is int && total > 0)) {
        onProgress(InputProgress(phase, bytes, total as int?));
      }
    }, onError: (Object _) {});
    try {
      return (await _call<bool>('acquire', {
        'attempt': attempt,
        'kind': kind.name,
      }))!;
    } finally {
      await subscription.cancel();
    }
  }

  @override
  Future<void> cancel(String attempt) =>
      _call<void>('cancelInput', {'attempt': attempt});
  @override
  Future<InputRecovery> recover() async {
    final value = (await _call<Map>('recoverInputs', {
      if (startupTiming.active(StartupStage.startup)) 'startupTiming': true,
    }))!;
    return InputRecovery(
      (value['attempts'] as List).cast<String>(),
      interrupted: value['interrupted'] as int,
      retainedWarnings: value['retainedWarnings'] as int,
    );
  }
}
