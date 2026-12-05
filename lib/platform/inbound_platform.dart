import 'package:flutter/services.dart';

import '../inputs/input_types.dart';
import '../inputs/batch_input_platform.dart';

/// Provider handles remain native and temporary. Only a committed private input
/// attempt is exposed to the app; even that receipt must be independently read.
class InboundDelivery {
  const InboundDelivery({
    required this.id,
    required this.status,
    required this.count,
    this.attempt,
    this.error,
    this.names = const [],
  });
  final String id, status;

  /// Optional provider display names, index-aligned with the shared items.
  final List<String?> names;
  final int count;
  final String? attempt;
  final InputError? error;
  bool get needsChoice => status == 'choosing';
  bool get isStaged => status == 'staged' && attempt != null;

  static InboundDelivery fromMap(Map<Object?, Object?> value) {
    final id = value['id'];
    final status = value['status'];
    final count = value['count'];
    final attempt = value['attempt'];
    if (id is! String ||
        !RegExp(r'^[A-Za-z0-9-]{1,120}$').hasMatch(id) ||
        status is! String ||
        !const {
          'choosing',
          'waiting',
          'importing',
          'staged',
          'failed',
        }.contains(status) ||
        count is! int ||
        count < 0 ||
        count > 32 ||
        (status != 'failed' && count == 0) ||
        (status == 'choosing' && count < 2) ||
        (status == 'staged' && attempt == null) ||
        (attempt != null &&
            (attempt is! String ||
                !RegExp(r'^[A-Za-z0-9-]{8,120}$').hasMatch(attempt)))) {
      throw const FormatException('Invalid shared media handoff');
    }
    final rawNames = value['names'];
    final names = rawNames is List
        ? [
            for (final n in rawNames.take(32))
              n is String && n.trim().isNotEmpty ? n : null,
          ]
        : const <String?>[];
    return InboundDelivery(
      names: names,
      id: id,
      status: status,
      count: count,
      attempt: attempt as String?,
      error: InputError.values
          .where((e) => e.name == value['error'])
          .firstOrNull,
    );
  }
}

class MethodInboundPlatform {
  static const _channel = MethodChannel('video_converter/input_platform');
  static final _events = const EventChannel('video_converter/inbound_events')
      .receiveBroadcastStream();
  Stream<void> get changes => _events.map((_) {});

  Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException catch (error) {
      throw InputFailure(
        InputError.values.where((e) => e.name == error.code).firstOrNull ??
            InputError.failed,
      );
    }
  }

  Future<List<InboundDelivery>> list() async {
    final values = await _call<List<Object?>>('inboundList') ?? const [];
    return values
        .map(
          (value) =>
              InboundDelivery.fromMap((value as Map).cast<Object?, Object?>()),
        )
        .toList(growable: false);
  }

  /// Only this choice is opened/imported. Other provider handles are released.
  Future<void> choose(String id, int index) =>
      _call<void>('inboundChoose', {'id': id, 'index': index});

  Future<BatchInputResult> acquireMany({
    required String id,
    required String batchId,
    required int limit,
    required void Function(InputProgress) onProgress,
  }) => MethodBatchInputPlatform().acquireInbound(
    deliveryId: id,
    batchId: batchId,
    limit: limit,
    onProgress: onProgress,
  );

  Future<void> cancelMany(String batchId) =>
      MethodBatchInputPlatform().cancel(batchId);

  /// Does not delete any committed input, result, or original provider file.
  Future<void> dismiss(String id) => _call<void>('inboundDismiss', {'id': id});
}
