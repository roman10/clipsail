import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Owns only recognized ephemeral samples, never inputs, jobs or publications.
class CompressionSampleStore {
  CompressionSampleStore(Directory privateRoot)
    : root = Directory(p.join(privateRoot.path, 'compression-samples'));
  final Directory root;
  static const ownerName = 'owner.json';
  static const partialName = 'sample.partial.mp4';
  static const outputName = 'sample.mp4';
  static const _names = {ownerName, partialName, outputName};

  static Future<void> _directory(Directory directory) async {
    final path = p.normalize(directory.absolute.path);
    var current = p.rootPrefix(path);
    for (final component in p.split(path).skip(1)) {
      current = p.join(current, component);
      if (await FileSystemEntity.type(current, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const FormatException('Unsafe sample directory');
      }
    }
  }

  Future<void> _prepareRoot() async {
    await _directory(root.parent);
    final type = await FileSystemEntity.type(root.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) await root.create();
    await _directory(root);
  }

  Future<CompressionSampleHandle> create() async {
    await _prepareRoot();
    final directory = await root.createTemp('sample-');
    final token = p.basename(directory.path);
    final pending = File(p.join(directory.path, 'owner.pending'));
    await pending.writeAsString(
      jsonEncode({
        'version': 1,
        'token': token,
        'files': _names.toList()..sort(),
      }),
      flush: true,
    );
    await pending.rename(p.join(directory.path, ownerName));
    await verifyOwned(directory);
    return CompressionSampleHandle._(directory);
  }

  /// Explicit preparation only. Unknown layouts are preserved, never guessed.
  Future<void> cleanAbandoned() async {
    await _prepareRoot();
    await for (final child in root.list(followLinks: false)) {
      await verifyOwned(Directory(child.path));
      await _remove(Directory(child.path));
    }
  }

  static Future<void> verifyOwned(Directory directory) async {
    await _directory(directory);
    final token = p.basename(directory.path);
    if (p.basename(directory.parent.path) != 'compression-samples' ||
        !RegExp(r'^sample-[A-Za-z0-9]+$').hasMatch(token)) {
      throw const FormatException('Unrecognized sample ownership');
    }
    final owner = File(p.join(directory.path, ownerName));
    if (await FileSystemEntity.type(owner.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await owner.length() > 1024) {
      throw const FormatException('Missing sample ownership');
    }
    final json = jsonDecode(await owner.readAsString());
    if (json is! Map ||
        json.length != 3 ||
        json['version'] != 1 ||
        json['token'] != token ||
        jsonEncode(json['files']) != jsonEncode(_names.toList()..sort())) {
      throw const FormatException('Invalid sample ownership');
    }
    await for (final child in directory.list(followLinks: false)) {
      if (!_names.contains(p.basename(child.path)) ||
          await FileSystemEntity.type(child.path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw const FormatException('Unrecognized sample contents');
      }
    }
  }

  static Future<void> _remove(Directory directory) async {
    await verifyOwned(directory);
    // No recursive deletion: every removable node has explicit authority.
    for (final name in [partialName, outputName]) {
      final file = File(p.join(directory.path, name));
      if (await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await file.delete();
      }
    }
    await File(p.join(directory.path, ownerName)).delete();
    await directory.delete();
  }
}

class CompressionSampleHandle {
  CompressionSampleHandle._(this.directory);
  final Directory directory;
  Future<void>? _closing;

  /// Caller must first drain native work and BOTH player disposals.
  Future<void> close() =>
      _closing ??= CompressionSampleStore._remove(directory);
}
