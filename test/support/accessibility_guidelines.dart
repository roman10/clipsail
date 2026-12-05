import 'dart:ui' as ui;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

/// Keeps Flutter's disabled-control exemption for effective merged semantics.
///
/// The pinned SDK checks the outer node's flags before reading merged data. A
/// MergeSemantics boundary can have unspecified outer flags while its effective
/// data is explicitly disabled. Only that explicit state is exempt; enabled and
/// unspecified controls retain Flutter's original contrast thresholds.
class EnabledTextContrastGuideline extends MinimumTextContrastGuideline {
  const EnabledTextContrastGuideline();

  @override
  bool shouldSkipNode(SemanticsData data) =>
      super.shouldSkipNode(data) ||
      data.flagsCollection.isEnabled == ui.Tristate.isFalse;
}

const enabledTextContrastGuideline = EnabledTextContrastGuideline();
