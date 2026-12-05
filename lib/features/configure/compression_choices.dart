import 'package:flutter/material.dart';

import '../../jobs/compression_preset.dart';
import '../../shared/native_ui_ids.dart';
import '../../shared/media_labels.dart';
import 'choice_list.dart';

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

  String? _estimate(CompressionPreset preset) =>
      estimates[preset] == null ? null : '≈ ${mediaSize(estimates[preset]!)}';

  @override
  Widget build(BuildContext context) => ChoiceList<CompressionPreset>(
    header: 'Quality',
    selected: value,
    identifierFor: inputAttempt == null
        ? null
        : (preset) => NativeUiIds.inputQuality(inputAttempt!, preset.name),
    onChanged: onChanged,
    items: [
      for (final preset in CompressionPreset.values)
        ChoiceItem(
          value: preset,
          title: preset.label,
          description: preset.description,
          detail: _estimate(preset),
        ),
    ],
  );
}
