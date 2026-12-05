import 'package:flutter/material.dart';

import '../../media/media_edits.dart';
import '../media_edit_labels.dart';

class MediaEditSummary extends StatelessWidget {
  const MediaEditSummary({super.key, required this.edits});
  final MediaEdits edits;

  @override
  Widget build(BuildContext context) {
    final labels = mediaEditLabels(edits);
    if (labels.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Edits',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          for (final label in labels) Text(label),
        ],
      ),
    );
  }
}
