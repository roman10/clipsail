import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/legal/supplemental_licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('main registration adds each platform notice once', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      registerSupplementalLicenses();
      registerSupplementalLicenses();
      final entries = await LicenseRegistry.licenses.toList();
      final native = entries.where(
        (entry) => entry.packages.contains('FFmpegKitNext native libraries'),
      );
      expect(native, hasLength(1));
      expect(
        native.single.paragraphs.map((p) => p.text).join('\n'),
        contains('GNU LESSER GENERAL PUBLIC LICENSE'),
      );
      expect(
        entries.where(
          (entry) => entry.packages.contains('CPU-features native support'),
        ),
        hasLength(1),
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
