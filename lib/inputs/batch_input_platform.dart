import 'package:flutter/services.dart';

import 'input_store.dart';
import 'input_types.dart';

enum BatchInputStatus { staged, failed, canceled }

class BatchInputEntry {
  const BatchInputEntry({
    required this.index,
    required this.status,
    this.attempt,
    this.error,
  });
  final int index;
  final BatchInputStatus status;
  final String? attempt;
  final InputError? error;
}

class BatchInputResult {
  const BatchInputResult(this.entries, {this.canceled = false});
  final List<BatchInputEntry> entries;
  final bool canceled;

  factory BatchInputResult.fromMap(Map<Object?, Object?> value, int limit) {
    final raw = value['entries'];
    if (raw is! List || raw.length > limit || value['canceled'] is! bool) {
      throw const FormatException('Invalid batch acquisition result');
    }
    final entries = <BatchInputEntry>[];
    final attempts = <String>{};
    for (final item in raw) {
      if (item is! Map || item['index'] != entries.length) {
        throw const FormatException('Invalid batch acquisition order');
      }
      final status = BatchInputStatus.values
          .where((status) => status.name == item['status'])
          .firstOrNull;
      final attempt = item['attempt'];
      if (status == null ||
          (status == BatchInputStatus.staged && attempt is! String) ||
          (attempt != null && attempt is! String)) {
        throw const FormatException('Invalid batch acquisition receipt');
      }
      if (attempt is String) {
        InputStore.identifier(attempt);
        if (!attempts.add(attempt)) {
          throw const FormatException('Duplicate batch acquisition receipt');
        }
      }
      entries.add(
        BatchInputEntry(
          index: entries.length,
          status: status,
          attempt: attempt as String?,
          error: InputError.values
              .where((error) => error.name == item['error'])
              .firstOrNull,
        ),
      );
    }
    return BatchInputResult(
      List.unmodifiable(entries),
      canceled: value['canceled'] as bool,
    );
  }
}

abstract interface class BatchInputPlatform {
  /// Acquires only the items explicitly selected in the system picker. Each
  /// staged result has its own independently verified private input receipt.
  /// Cancellation returns already committed successes plus failed/canceled
  /// rows; it never rolls back an earlier receipt or opens remaining items.
  Future<BatchInputResult> acquire({
    required String batchId,
    required InputKind kind,
    required int limit,
    required void Function(InputProgress) onProgress,
  });
  Future<void> cancel(String batchId);
}

class MethodBatchInputPlatform implements BatchInputPlatform {
  static const _methods = MethodChannel('video_converter/input_platform');
  static final _events = const EventChannel('video_converter/input_events')
      .receiveBroadcastStream();

  Future<T?> _call<T>(String method, Map<String, Object?> args) async {
    try {
      return await _methods.invokeMethod<T>(method, args);
    } on PlatformException catch (error) {
      throw InputFailure(
        InputError.values
                .where((value) => value.name == error.code)
                .firstOrNull ??
            InputError.failed,
      );
    } on MissingPluginException {
      throw const InputFailure(InputError.unavailable);
    }
  }

  @override
  Future<BatchInputResult> acquire({
    required String batchId,
    required InputKind kind,
    required int limit,
    required void Function(InputProgress) onProgress,
  }) async {
    return _acquire(
      'acquireMany',
      {'kind': kind.name},
      batchId,
      limit,
      onProgress,
    );
  }

  /// Explicitly consume a live Android share; never opens a picker or retries it.
  Future<BatchInputResult> acquireInbound({
    required String deliveryId,
    required String batchId,
    required int limit,
    required void Function(InputProgress) onProgress,
  }) => _acquire(
    'inboundAcquireMany',
    {'id': deliveryId},
    batchId,
    limit,
    onProgress,
  );

  Future<BatchInputResult> _acquire(
    String method,
    Map<String, Object?> selection,
    String batchId,
    int limit,
    void Function(InputProgress) onProgress,
  ) async {
    InputStore.identifier(batchId);
    if (limit < 1 || limit > 20) {
      throw ArgumentError.value(
        limit,
        'limit',
        'Choose between 1 and 20 files',
      );
    }
    final subscription = _events.listen((dynamic event) {
      if (event is! Map || event['batch'] != batchId) return;
      final phase = InputPhase.values
          .where((phase) => phase.name == event['phase'])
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
      final result = await _call<Map<Object?, Object?>>(method, {
        'batch': batchId,
        ...selection,
        'limit': limit,
      });
      if (result == null) {
        throw const FormatException('Missing batch acquisition result');
      }
      return BatchInputResult.fromMap(result, limit);
    } finally {
      await subscription.cancel();
    }
  }

  @override
  Future<void> cancel(String batchId) =>
      _call<void>('cancelInput', {'attempt': batchId});
}
