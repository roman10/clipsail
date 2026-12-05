import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool _registered = false;

/// Supplement Flutter's generated engine/package notices with native inputs.
void registerSupplementalLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() => supplementalLicenses(defaultTargetPlatform));
}

Stream<LicenseEntry> supplementalLicenses(TargetPlatform platform) async* {
  final catalog = jsonDecode(
    await rootBundle.loadString('assets/licenses/supplemental_notices.json'),
  ) as Map<String, dynamic>;
  if (catalog['schemaVersion'] != 1) {
    throw const FormatException('Unsupported license catalog version');
  }
  for (final value in catalog['entries'] as List<dynamic>) {
    final entry = value as Map<String, dynamic>;
    if (!(entry['platforms'] as List<dynamic>).contains(
      platform.name.toLowerCase(),
    )) {
      continue;
    }
    yield LicenseEntryWithLineBreaks([
      entry['package'] as String,
    ], entry['text'] as String);
  }
}
