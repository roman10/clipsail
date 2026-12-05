import 'dart:math' as math;

import '../../media/media_engine.dart';

class TargetSizeInputFailure implements Exception {
  const TargetSizeInputFailure(this.message);
  final String message;
}

/// Decimal MB to exact whole bytes. Never round a requested cap upward.
abstract final class TargetSize {
  static const maximumBytes = 9007199254740991;
  static int parse(String raw) {
    final text = raw.trim();
    if (text.length > 22 ||
        !RegExp(r'^(?:\d+(?:\.\d{0,6})?|\.\d{1,6})$').hasMatch(text)) {
      throw const TargetSizeInputFailure(
        'Enter a positive size in MB, using a decimal point and up to six decimal places.',
      );
    }
    final pieces = text.split('.');
    final whole = int.tryParse(pieces.first.isEmpty ? '0' : pieces.first);
    final fraction = int.parse(
      (pieces.length == 1 ? '' : pieces[1]).padRight(6, '0'),
    );
    // Keep exact arithmetic across supported Dart runtimes; no binary doubles.
    if (whole == null || whole > 9007199254) {
      throw const TargetSizeInputFailure(
        'This size is too large. Choose a smaller limit.',
      );
    }
    final bytes = whole * 1000000 + fraction;
    if (bytes <= 0 || bytes > maximumBytes) {
      throw const TargetSizeInputFailure(
        'Enter a positive, representable size in MB.',
      );
    }
    return bytes;
  }

  static int minimumBytes(Duration duration, int audioBitrate) {
    if (duration <= Duration.zero) {
      throw const MediaFailure(MediaError.invalidMedia);
    }
    final content =
        ((VideoPlan.minimumVideoBitrate + audioBitrate) /
                8000000 *
                duration.inMicroseconds)
            .ceil();
    if (content > maximumBytes - VideoPlan.reserveFor(maximumBytes)) {
      throw const TargetSizeInputFailure(
        'This recording is too long for a representable size limit. Choose another file.',
      );
    }
    var cap = math.max(content + 16384, (content / .97).ceil());
    while (cap - VideoPlan.reserveFor(cap) < content) {
      cap++;
    }
    return cap;
  }

  static String mb(int bytes) {
    final fraction = (bytes % 1000000)
        .toString()
        .padLeft(6, '0')
        .replaceFirst(RegExp(r'0+$'), '');
    return '${bytes ~/ 1000000}${fraction.isEmpty ? '' : '.$fraction'}';
  }
}
