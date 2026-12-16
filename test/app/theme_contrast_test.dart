import 'package:video_converter/app/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _ratio(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  final hi = x > y ? x : y, lo = x > y ? y : x;
  return (hi + .05) / (lo + .05);
}

void main() {
  for (final brightness in Brightness.values) {
    test('container text reaches 7:1 in $brightness', () {
      final s = AppTheme.forBrightness(brightness).colorScheme;
      expect(
        _ratio(s.secondaryContainer, s.onSecondaryContainer),
        greaterThanOrEqualTo(7),
      );
      expect(
        _ratio(s.primaryContainer, s.onPrimaryContainer),
        greaterThanOrEqualTo(7),
      );
    });
  }
}
