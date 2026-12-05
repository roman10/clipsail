import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:standard_message_codec/standard_message_codec.dart';

/// Removes only lab fixtures from an owned, generated Flutter asset bundle.
/// Re-encodes the manifest with the same codec used by Flutter's asset builder.
int prepareReleaseAssets(Directory root) {
  if (root.uri.pathSegments.where((p) => p.isNotEmpty).lastOrNull !=
          'flutter_assets' ||
      FileSystemEntity.typeSync(root.path, followLinks: false) !=
          FileSystemEntityType.directory) {
    throw const FormatException(
      'Expected a generated flutter_assets directory',
    );
  }
  final file = File('${root.path}/AssetManifest.bin');
  if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw const FormatException('Expected a regular asset manifest');
  }
  const codec = StandardMessageCodec();
  final manifest = codec.decodeMessage(
    ByteData.sublistView(file.readAsBytesSync()),
  );
  if (manifest is! Map || manifest.keys.any((key) => key is! String)) {
    throw const FormatException('Unexpected Flutter asset manifest');
  }
  bool fixture(String name) => name.startsWith('assets/fixtures/');
  final filtered = <String, Object?>{
    for (final entry in manifest.entries)
      if (!fixture(entry.key as String)) entry.key as String: entry.value,
  };
  final fixtures = Directory('${root.path}/assets/fixtures');
  final type = FileSystemEntity.typeSync(fixtures.path, followLinks: false);
  if (type != FileSystemEntityType.notFound) {
    if (type != FileSystemEntityType.directory ||
        fixtures
            .listSync(recursive: true, followLinks: false)
            .any(
              (entry) =>
                  FileSystemEntity.typeSync(entry.path, followLinks: false) ==
                  FileSystemEntityType.link,
            )) {
      throw const FormatException('Unexpected linked fixture layout');
    }
  }
  final legacy = File('${root.path}/AssetManifest.json');
  final legacyType = FileSystemEntity.typeSync(legacy.path, followLinks: false);
  Map<String, dynamic>? legacyValues;
  if (legacyType != FileSystemEntityType.notFound) {
    if (legacyType != FileSystemEntityType.file) {
      throw const FormatException('Unexpected legacy asset manifest');
    }
    legacyValues =
        jsonDecode(legacy.readAsStringSync()) as Map<String, dynamic>;
    legacyValues.removeWhere((key, _) => fixture(key));
  }
  final encoded = codec.encodeMessage(filtered)!;
  file.writeAsBytesSync(
    encoded.buffer.asUint8List(encoded.offsetInBytes, encoded.lengthInBytes),
    flush: true,
  );
  if (legacyValues != null) {
    legacy.writeAsStringSync(jsonEncode(legacyValues), flush: true);
  }
  if (type == FileSystemEntityType.directory) {
    fixtures.deleteSync(recursive: true);
  }
  return manifest.length - filtered.length;
}

void main(List<String> args) {
  if (args.length != 1) {
    throw const FormatException('Pass one generated flutter_assets directory');
  }
  final removed = prepareReleaseAssets(Directory(args.single));
  stdout.writeln(
    'ClipSail store assets: removed $removed lab fixture entries.',
  );
}
