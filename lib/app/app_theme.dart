import 'package:flutter/material.dart';

abstract final class AppTheme {
  static ThemeData forBrightness(Brightness brightness) {
    // Midnight from the app icon (assets/branding/icon.svg). Fidelity keeps
    // the palette close to that navy instead of drifting to a generic blue.
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xff283659),
      brightness: brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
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
@immutable
class ClipSailColors extends ThemeExtension<ClipSailColors> {
  const ClipSailColors({
    required this.proContainer,
    required this.onProContainer,
  });

  final Color proContainer, onProContainer;

  static const light = ClipSailColors(
    proContainer: Color(0xffffdbce),
    onProContainer: Color(0xff7f2b01),
  );
  static const dark = ClipSailColors(
    proContainer: Color(0xff7f2b01),
    onProContainer: Color(0xffffdbce),
  );

  static ClipSailColors of(BuildContext context) =>
      Theme.of(context).extension<ClipSailColors>() ??
      (Theme.of(context).brightness == Brightness.light ? light : dark);

  @override
  ClipSailColors copyWith({Color? proContainer, Color? onProContainer}) =>
      ClipSailColors(
        proContainer: proContainer ?? this.proContainer,
        onProContainer: onProContainer ?? this.onProContainer,
      );

  @override
  ClipSailColors lerp(ClipSailColors? other, double t) => other == null
      ? this
      : ClipSailColors(
          proContainer: Color.lerp(proContainer, other.proContainer, t)!,
          onProContainer: Color.lerp(onProContainer, other.onProContainer, t)!,
        );
}
