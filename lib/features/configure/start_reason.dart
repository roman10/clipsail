import 'package:flutter/widgets.dart';

import '../../app/converter_session.dart';
import '../../l10n/app_strings.dart';

/// Why a setup page's Start is unavailable, or null when it is not blocked by
/// the session (or is already starting, whose label says "Starting…").
///
/// Only the session's real owner states are named: a conversion or queue run,
/// an import, Setup's own preview frames, and any other app task that holds
/// the operation owner (for example a save or storage check).
String? startDisabledReason(
  BuildContext context,
  ConverterSession session, {
  required bool starting,
}) {
  if (starting || !session.isBusy) return null;
  if (session.isConverting || session.queue.isRunning) {
    return context.tr('You can start when the current conversion finishes.');
  }
  if (session.isAcquiring) {
    return context.tr('You can start when the file import finishes.');
  }
  if (session.isPreparingPreview) {
    return context.tr('You can start when the preview thumbnails are ready.');
  }
  return context.tr('You can start when the current task finishes.');
}
