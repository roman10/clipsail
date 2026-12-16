import 'dart:async';
import 'dart:io';

import '../media/media_types.dart';

/// Estimates are admission headroom, not an encoder size promise or a quota.
/// The staged source is already on disk; correction deletes the old candidate
/// before creating another. Leave metadata headroom and recheck actual space.
class StorageBudget {
  static const reserveBytes = 16 * 1024 * 1024;

  /// Multiple of the planned payload reserved before an audio conversion.
  /// Audio encoders honour the requested bitrate.
  static const audioPayloadFactor = 2;

  /// Multiple reserved before a video conversion. Phone hardware encoders
  /// treat the bitrate as a soft target; retained measurements reach 2.62x the
  /// estimate (about 2.7x the bare payload), so two times could under-reserve.
  static const videoPayloadFactor = 3;

  static int conversionBytes(
    Duration duration,
    int bitrate, {
    int payloadFactor = audioPayloadFactor,
  }) {
    if (duration.inMicroseconds <= 0 || bitrate <= 0) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    final payload =
        (BigInt.from(duration.inMicroseconds) * BigInt.from(bitrate) +
            BigInt.from(7999999)) ~/
        BigInt.from(8000000);
    final required =
        payload * BigInt.from(payloadFactor) +
        BigInt.from(2 * 1024 * 1024 + reserveBytes);
    if (required > BigInt.from(0x7fffffffffffffff)) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    return required.toInt();
  }

  static void require(int available, int required) {
    if (available < 0) throw const MediaFailure(MediaError.storageUnavailable);
    if (available < required) {
      throw const MediaFailure(MediaError.insufficientStorage);
    }
  }
}

/// Serial checks while native work runs. Draining the last check before returning
/// prevents a late storage cancellation from targeting validation or another job.
class StorageWatch {
  StorageWatch({
    required this.available,
    required this.cancel,
    this.interval = const Duration(milliseconds: 250),
  });
  final Future<int> Function() available;
  final Future<void> Function() cancel;
  final Duration interval;
  Timer? _timer;
  Future<void>? _polling;
  bool _closed = false;
  MediaError? failure;
  Future<void> check() async {
    if (_closed || failure != null) return;
    try {
      StorageBudget.require(await available(), StorageBudget.reserveBytes);
    } catch (error) {
      failure = error is MediaFailure
          ? error.code
          : MediaError.storageUnavailable;
      try {
        await cancel();
      } catch (_) {
        /* Await native completion; never publish. */
      }
    }
  }

  void start() {
    _timer = Timer.periodic(interval, (_) {
      if (_polling != null || _closed || failure != null) return;
      _polling = check().whenComplete(() => _polling = null);
    });
  }

  Future<void> close() async {
    _closed = true;
    _timer?.cancel();
    await _polling;
  }
}

bool isDiskFull(Object error) =>
    error is FileSystemException && error.osError?.errorCode == 28;
