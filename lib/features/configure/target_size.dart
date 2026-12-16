import 'dart:math' as math;

import '../../l10n/number_style.dart';
import '../../media/media_engine.dart';

class TargetSizeInputFailure implements Exception {
  const TargetSizeInputFailure(this.message);
  final String message;
}

/// Decimal MB to exact whole bytes. Never round a requested cap upward.
///
/// Entry accepts exactly one decimal separator, either '.' or ',', whatever
/// the app or device language, so "5.2" and "5,2" are the same size. Grouping
/// separators are never accepted: "1,234.5" and "1.234,5" are rejected. A
/// lone separator with a missing whole part (".5", ",5") or fraction ("5,")
/// is accepted like the existing "." forms. Note "1,234" is therefore 1.234 MB,
/// not 1234 MB.
abstract final class TargetSize {
  static const maximumBytes = 9007199254740991;
  static int parse(String raw) {
    final text = raw.trim();
    if (text.length > 22 ||
        !RegExp(r'^(?:\d+(?:[.,]\d{0,6})?|[.,]\d{1,6})$').hasMatch(text)) {
      throw const TargetSizeInputFailure(
        'Enter a positive size in MB, with up to six decimal places.',
      );
    }
    final pieces = text.replaceFirst(',', '.').split('.');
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

  /// [mb] for a text field, written with the app language's separator.
  static String field(int bytes, NumberStyle numbers) =>
      numbers.decimal(mb(bytes));
}
