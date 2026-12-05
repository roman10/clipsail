import 'package:flutter/material.dart';

import '../../shared/review_page_route.dart';

import '../../app/converter_session.dart';
import '../../app/feature_policy.dart';
import '../../jobs/job_record.dart';
import '../processing/processing_page.dart';
import 'audio_configure_page.dart';
import 'configure_page.dart';
import 'preset_actions.dart';

/// Review a versioned preset for this exact source, then open ordinary Setup.
/// Applying settings is never conversion admission or an implicit Start.
Future<void> showSavedPresetEntry(
  BuildContext context, {
  required ConverterSession session,
  required SelectedSource reviewedSource,
}) async {
  if (session.isBusy ||
      !session.features.allows(AppFeature.savedPresets) ||
      !identical(session.source, reviewedSource)) {
    return;
  }
  final applied = await showPresetManager(
    context,
    session: session,
    reviewedSource: reviewedSource,
  );
  if (!context.mounted ||
      applied == null ||
      !applied.canApply ||
      session.isBusy ||
      !session.features.allows(AppFeature.savedPresets) ||
      !identical(session.source, reviewedSource) ||
      !identical(applied.source, reviewedSource)) {
    return;
  }
  await Navigator.of(context).push<void>(
    reviewPageRoute<void>(
      context: context,
      builder: (setupContext) =>
          applied.request!.operation == JobOperation.audio
          ? AudioConfigurePage(
              session: session,
              reviewedPreset: applied,
              onStart: (plan) =>
                  ProcessingPage.startAudio(setupContext, session, plan),
            )
          : ConfigurePage(
              session: session,
              compression: applied.preset.quality != null,
              reviewedPreset: applied,
              onStart: (plan) =>
                  ProcessingPage.start(setupContext, session, plan),
            ),
    ),
  );
}
