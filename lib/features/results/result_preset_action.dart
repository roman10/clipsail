import 'package:flutter/material.dart';

import '../../app/feature_policy.dart';
import '../../jobs/job_record.dart';
import '../../profiles/presets_page.dart';
import '../../profiles/saved_preset.dart';
import 'result_controller.dart';
import '../../l10n/app_strings.dart';
import '../../shared/native_ui_ids.dart';

/// Save requested settings from the verified receipt, without pretending the
/// completed output is an input. Applying later still uses PresetResolver.
class ResultPresetAction extends StatelessWidget {
  const ResultPresetAction({super.key, required this.controller});
  final ResultController controller;

  bool get _supported {
    if (controller.oversized ||
        controller.artifact == null ||
        !controller.session.features.allows(AppFeature.savedPresets)) {
      return false;
    }
    try {
      SavedPreset.fromReviewed(
        id: 'preset-result-review',
        name: 'My preset',
        request: JobRequest.fromJson(controller.artifact!.request),
        quality: controller.job?.compressionPreset,
      );
      return true;
    } on FormatException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_supported) return const SizedBox.shrink();
    return ListTile(
      enabled: !controller.actionsBlocked,
      onTap: controller.actionsBlocked
          ? null
          : () async {
              if (!context.mounted ||
                  ModalRoute.of(context)?.isCurrent != true) {
                return;
              }
              await controller.reviewSettings((request, quality) async {
                if (!context.mounted ||
                    ModalRoute.of(context)?.isCurrent != true) {
                  return;
                }
                await Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => PresetsPage(
                      store: controller.session.presetStore,
                      reviewedRequest: request,
                      reviewedQuality: quality,
                      operation: request.operation,
                      startWithSave: true,
                    ),
                  ),
                );
              });
            },
      leading: const Icon(Icons.bookmark_add_outlined),
      title: Text(context.tr('Save as preset')),
      trailing: const Icon(Icons.chevron_right),
    ).nativeUiId(NativeUiIds.job(controller.jobId, 'save-preset'));
  }
}
