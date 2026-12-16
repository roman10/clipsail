import 'package:flutter/material.dart';

abstract final class AppTheme {
  static ThemeData forBrightness(Brightness brightness) {
    // Midnight from the app icon (assets/branding/icon.svg). Fidelity keeps
    // the palette close to that navy instead of drifting to a generic blue.
    final seeded = ColorScheme.fromSeed(
      seedColor: const Color(0xff283659),
      brightness: brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
    );
    // Fidelity leaves onSecondaryContainer and onPrimaryContainer at about
    // 4.5:1, which made the selected choice card and tonal buttons look
    // disabled next to ~16:1 unselected text. Pin both to at least 7:1.
    final light = brightness == Brightness.light;
    final scheme = seeded.copyWith(
      onSecondaryContainer: light
          ? const Color(0xff161b2c)
          : const Color(0xffeef0ff),
      onPrimaryContainer: const Color(0xffe1e6ff),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarTheme(backgroundColor: scheme.surface),
      extensions: [
        brightness == Brightness.light
            ? ClipSailColors.light
            : ClipSailColors.dark,
      ],
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 52),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      ),
      // Material's default disabled label is onSurface at 38% (2.35:1 light,
      // 3.04:1 dark), below WCAG AA for text. Raise it to 65% (5.2:1 light,
      // 6.6:1 dark); disabled stays distinct from the primary-coloured enabled
      // label and the semantics enabled flag is unchanged.
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          disabledForegroundColor: scheme.onSurface.withValues(alpha: .65),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
    );
  }
}

/// Brand colours outside the Material scheme. Coral from the icon marks Pro
/// only (owner decision, 17 October 2026); it is never an action or status.
/// Amber is the separate caution pair for outcomes that are usable but need
/// attention, such as a result over its size limit or an uncertain save.
@immutable
class ClipSailColors extends ThemeExtension<ClipSailColors> {
  const ClipSailColors({
    required this.proContainer,
    required this.onProContainer,
    required this.cautionContainer,
    required this.onCautionContainer,
    required this.caution,
  });

  final Color proContainer, onProContainer;

  /// Amber caution banner fill, its text and icon, and a marker line that
  /// reads against both the banner and the neutral surface.
  final Color cautionContainer, onCautionContainer, caution;

  static const light = ClipSailColors(
    proContainer: Color(0xffffdbce),
    onProContainer: Color(0xff7f2b01),
    cautionContainer: Color(0xffffe8b5),
    onCautionContainer: Color(0xff4d3300),
    caution: Color(0xff9a5b00),
  );
  static const dark = ClipSailColors(
    proContainer: Color(0xff7f2b01),
    onProContainer: Color(0xffffdbce),
    cautionContainer: Color(0xff5c3d00),
    onCautionContainer: Color(0xffffe8b5),
    caution: Color(0xffffb951),
  );

  static ClipSailColors of(BuildContext context) =>
      Theme.of(context).extension<ClipSailColors>() ??
      (Theme.of(context).brightness == Brightness.light ? light : dark);

  @override
  ClipSailColors copyWith({
    Color? proContainer,
    Color? onProContainer,
    Color? cautionContainer,
    Color? onCautionContainer,
    Color? caution,
  }) => ClipSailColors(
    proContainer: proContainer ?? this.proContainer,
    onProContainer: onProContainer ?? this.onProContainer,
    cautionContainer: cautionContainer ?? this.cautionContainer,
    onCautionContainer: onCautionContainer ?? this.onCautionContainer,
    caution: caution ?? this.caution,
  );

  @override
  ClipSailColors lerp(ClipSailColors? other, double t) => other == null
      ? this
      : ClipSailColors(
          proContainer: Color.lerp(proContainer, other.proContainer, t)!,
          onProContainer: Color.lerp(onProContainer, other.onProContainer, t)!,
          cautionContainer: Color.lerp(
            cautionContainer,
            other.cautionContainer,
            t,
          )!,
          onCautionContainer: Color.lerp(
            onCautionContainer,
            other.onCautionContainer,
            t,
          )!,
          caution: Color.lerp(caution, other.caution, t)!,
        );
}
