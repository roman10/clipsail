import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../l10n/app_strings.dart';

/// The coral "Pro" marker. Coral is reserved for Pro entry points.
class ProChip extends StatelessWidget {
  const ProChip({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = ClipSailColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.proContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        child: Text(
          context.tr('Pro'),
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: colors.onProContainer,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
