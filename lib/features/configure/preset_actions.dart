import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/converter_session.dart';
import '../../app/feature_policy.dart';
import '../../jobs/job_record.dart';
import '../../jobs/compression_preset.dart';
import '../../media/media_engine.dart';
import '../../profiles/preset_resolver.dart';
import '../../profiles/preset_review_page.dart';
import '../../profiles/presets_page.dart';

Future<PresetResolution?> showPresetManager(
  BuildContext context, {
  required ConverterSession session,
  JobRequest? reviewedRequest,
  SelectedSource? reviewedSource,
  CompressionPreset? quality,
  bool save = false,
}) async {
  final source = reviewedSource ?? session.source;
  if (source == null ||
      !identical(source, session.source) ||
      session.isBusy ||
      !session.features.allows(AppFeature.savedPresets) ||
      save && reviewedRequest == null) {
    return null;
  }
  return Navigator.of(context).push<PresetResolution>(
    MaterialPageRoute(
      builder: (managerContext) => PresetsPage(
        store: session.presetStore,
        reviewedRequest: reviewedRequest,
        reviewedQuality: quality,
        operation: reviewedRequest?.operation,
        startWithSave: save,
        onUse: (preset) async {
          if (session.isBusy) throw const MediaFailure(MediaError.busy);
          if (!identical(source, session.source) ||
              !session.features.allows(AppFeature.savedPresets)) {
            throw const MediaFailure(MediaError.inputUnavailable);
          }
          EngineInfo? capabilities;
          await session.withAppTools(() async {
            capabilities = await session.engine.initialize();
          });
          if (!managerContext.mounted ||
              capabilities == null ||
              session.isBusy ||
              !identical(source, session.source)) {
            return;
          }
          final resolution = PresetResolver(session.features).resolve(
            preset: preset,
            source: source,
            capabilities: capabilities!,
            encoder: Platform.isAndroid
                ? VideoEncoder.mediaCodec
                : VideoEncoder.videoToolbox,
          );
          final applied = await Navigator.of(managerContext).push<bool>(
            MaterialPageRoute(
              builder: (reviewContext) => PresetReviewPage(
                resolution: resolution,
                onApply: (_) async {
                  if (session.isBusy ||
                      !identical(source, session.source) ||
                      !session.features.allows(AppFeature.savedPresets)) {
                    throw const MediaFailure(MediaError.inputUnavailable);
                  }
                  Navigator.of(reviewContext).pop(true);
                },
              ),
            ),
          );
          if (applied == true && managerContext.mounted) {
            Navigator.of(managerContext).pop(resolution);
          }
        },
      ),
    ),
  );
}
