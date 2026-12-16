import 'package:flutter/material.dart';

/// A wrapping settings target that remains usable at large text sizes.
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    required this.icon,
    required this.title,
    this.subtitle,
    this.value,
    this.onTap,
    this.leading,
    this.trailingIcon = Icons.chevron_right,
    super.key,
  });

  final IconData icon;
  final String title;
  final String? subtitle, value;
  final VoidCallback? onTap;
  final Widget? leading;
  final IconData? trailingIcon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = onTap == null
        ? colors.onSurface.withValues(alpha: .65)
        : colors.onSurface;
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final titleStyle = theme.textTheme.titleSmall?.copyWith(
                  color: foreground,
                );
                final valueStyle = theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                );
                final scaler = MediaQuery.textScalerOf(context);
                final direction = Directionality.of(context);
                double width(String text, TextStyle? style) {
                  final painter = TextPainter(
                    text: TextSpan(text: text, style: style),
                    textDirection: direction,
                    textScaler: scaler,
                  )..layout();
                  final result = painter.width;
                  painter.dispose();
                  return result;
                }

                final fixed =
                    (leading == null ? 22 : 0) +
                    12 +
                    (trailingIcon == null ? 0 : 28);
                final available = constraints.maxWidth - fixed;
                // A long unbreakable word (for example a German compound)
                // would otherwise be split mid-word beside the value. Move
                // the value under the title when that word cannot fit.
                var longest = 0.0;
                for (final word in title.split(RegExp(r'\s+'))) {
                  final w = width(word, titleStyle);
                  if (w > longest) longest = w;
                }
                final stackValue =
                    value != null &&
                    longest + 8 + width(value!, valueStyle) > available;
                final valueText = value == null
                    ? null
                    : Text(value!, style: valueStyle);
                return Row(
                  children: [
                    leading ?? Icon(icon, color: foreground, size: 22),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: titleStyle),
                          if (subtitle != null) ...[
                            const SizedBox(height: 4),
                            Text(
                              subtitle!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: foreground,
                              ),
                            ),
                          ],
                          if (stackValue && valueText != null) ...[
                            const SizedBox(height: 4),
                            valueText,
                          ],
                        ],
                      ),
                    ),
                    if (!stackValue && valueText != null) ...[
                      const SizedBox(width: 8),
                      valueText,
                    ],
                    if (trailingIcon != null) ...[
                      const SizedBox(width: 8),
                      Icon(trailingIcon, color: foreground, size: 20),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
