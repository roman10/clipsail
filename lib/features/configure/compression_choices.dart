import 'package:flutter/material.dart';

import '../../jobs/compression_preset.dart';
import '../../shared/native_ui_ids.dart';
import '../../shared/media_labels.dart';
import 'choice_list.dart';
import '../../l10n/app_strings.dart';

class CompressionChoices extends StatelessWidget {
  const CompressionChoices({
    super.key,
    required this.value,
    required this.onChanged,
    this.estimates = const {},
    this.inputAttempt,
  });
  final String? inputAttempt;
  final CompressionPreset? value;
  final ValueChanged<CompressionPreset>? onChanged;

  /// Estimated output bytes per quality level, from the plans Start would run.
  /// A level without an estimate shows none.
  final Map<CompressionPreset, int> estimates;

  /// Rows have little room, so they show only the lower bound as "From".
  /// The Setup bar below carries the full range.
  String? _estimate(BuildContext context, CompressionPreset preset) =>
      estimates[preset] == null
      ? null
      : context.tr('From {0}', [
          mediaSize(estimates[preset]!, context.numbers),
        ]);

  @override
  Widget build(BuildContext context) => ChoiceList<CompressionPreset>(
    header: context.tr('Quality'),
    selected: value,
    identifierFor: inputAttempt == null
        ? null
        : (preset) => NativeUiIds.inputQuality(inputAttempt!, preset.name),
    onChanged: onChanged,
    items: [
      for (final preset in CompressionPreset.values)
        ChoiceItem(
          value: preset,
          title: context.tr(preset.label),
          description: context.tr(preset.description),
          badge: preset.recommended ? ChoiceBadge.recommended : null,
          detail: _estimate(context, preset),
        ),
    ],
  );
}
