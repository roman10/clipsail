import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/widgets.dart';

import 'app_strings.dart';

/// How the active app language writes decimal numbers and percentages.
///
/// A small explicit table for the supported languages (no `intl`
/// dependency). Digits stay Western Arabic everywhere and units are not
/// localized here. [english] is the default, so callers without a locale keep
/// producing the exact English strings that tests and native observers match.
class NumberStyle {
  const NumberStyle({
    this.decimalSeparator = '.',
    this.spaceBeforePercent = false,
  });

  static const english = NumberStyle();
  static const _comma = NumberStyle(decimalSeparator: ',');
  static const _commaSpacedPercent = NumberStyle(
    decimalSeparator: ',',
    spaceBeforePercent: true,
  );

  final String decimalSeparator;

  /// Whether the percent sign follows a no-break space ("50,1 %").
  final bool spaceBeforePercent;

  /// Matches the percent spacing of each language's message catalog.
  ///
  /// Latin American Spanish (`es-419`) is one catalog for regions that differ:
  /// it follows CLDR and uses a decimal point except in the regions of
  /// [_latinAmericanComma]. The region comes from [deviceLocales] (defaults to
  /// the platform's locale list): the first Spanish entry with a region, else
  /// the first entry's region. Without a known region it uses the point.
  static NumberStyle forLocale(Locale locale, {List<Locale>? deviceLocales}) {
    if (locale.languageCode == 'es' && locale.countryCode == '419') {
      final devices = deviceLocales ?? PlatformDispatcher.instance.locales;
      final region =
          devices
              .where((l) => l.languageCode == 'es' && l.countryCode != null)
              .firstOrNull
              ?.countryCode ??
          devices.firstOrNull?.countryCode;
      return _latinAmericanComma.contains(region) ? _comma : english;
    }
    return switch (locale.languageCode) {
      'fr' || 'de' => _commaSpacedPercent,
      'es' || 'pt' || 'id' => _comma,
      _ => english,
    };
  }

  /// Regions of Latin America whose CLDR Spanish data uses a decimal comma.
  static const _latinAmericanComma = {
    'AR', 'BO', 'CL', 'CO', 'CR', 'EC', 'PY', 'UY', 'VE', //
  };

  /// Replaces the decimal point of an already formatted English number.
  String decimal(String formatted) => decimalSeparator == '.'
      ? formatted
      : formatted.replaceFirst('.', decimalSeparator);

  /// A percentage such as "50.1%" or "50,1 %". [number] is English formatted.
  String percent(Object number) =>
      '${decimal('$number')}${spaceBeforePercent ? ' ' : ''}%';

  /// Fixed-precision number, e.g. `fixed(5.23, 1)` is "5,2" in German.
  String fixed(num value, int digits) => decimal(value.toStringAsFixed(digits));
}

extension NumberStyleContext on BuildContext {
  NumberStyle get numbers => AppStrings.of(this).numbers;
}
