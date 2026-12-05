import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Derived-only authority: never traverses result/input/journal directories.
/// The session serializes callers. Unknown entries or links stop cache writes.
class ResultThumbnailStore {
  ResultThumbnailStore(this.support);
  final Directory support;
  static const maximumEntries = 32;
  static const maximumImageBytes = 64 * 1024;
  static const maximumEntryBytes = 96 * 1024;
  // FFmpeg -fs can overshoot by an encoded packet. Admission and recovery
  // allow headroom; only <=64 KiB images can enter the committed cache.
  static const maximumScratchBytes = 2 * 1024 * 1024;
  static const maximumEdge = 320;
  static final _digest = RegExp(r'^[a-f0-9]{64}$');
  Directory get directory =>
      Directory(p.join(support.path, 'result-thumbnails-v1'));

  Future<void> _root() async {
    if (await FileSystemEntity.type(support.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FormatException('Invalid support root');
    }
    final kind = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (kind == FileSystemEntityType.notFound) await directory.create();
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FormatException('Invalid thumbnail root');
    }
  }

  File _file(String digest, [String suffix = '.json']) {
    if (!_digest.hasMatch(digest)) {
      throw const FormatException('Invalid thumbnail identity');
    }
    return File(p.join(directory.path, '$digest$suffix'));
  }

  /// Validate a bounded JPEG before handing bytes to the image decoder.
  static void validateImage(List<int> bytes) {
    if (bytes.length < 12 ||
        bytes.length > maximumImageBytes ||
        bytes[0] != 255 ||
        bytes[1] != 216 ||
        bytes[bytes.length - 2] != 255 ||
        bytes.last != 217) {
      throw const FormatException('Invalid thumbnail image');
    }
    var offset = 2;
    while (offset + 3 < bytes.length) {
      if (bytes[offset++] != 255) break;
      while (offset < bytes.length && bytes[offset] == 255) {
        offset++;
      }
      if (offset >= bytes.length) break;
      final marker = bytes[offset++];
      if (marker == 218 || marker == 217 || marker == 0) break;
      if (offset + 1 >= bytes.length) break;
      final length = bytes[offset] * 256 + bytes[offset + 1];
      if (length < 2 || offset + length > bytes.length - 2) break;
      if ([192, 193, 194].contains(marker)) {
        if (length < 8 || bytes[offset + 2] != 8) break;
        final height = bytes[offset + 3] * 256 + bytes[offset + 4];
        final width = bytes[offset + 5] * 256 + bytes[offset + 6];
        final components = bytes[offset + 7];
        if (width < 1 ||
            height < 1 ||
            width > maximumEdge ||
            height > maximumEdge ||
            ![1, 3].contains(components) ||
            length != 8 + components * 3) {
          break;
        }
        return;
      }
      offset += length;
    }
    throw const FormatException('Unbounded thumbnail dimensions');
  }

  Future<({Uint8List image, String fingerprint})> _read(
    File file,
    String digest,
  ) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() > maximumEntryBytes) {
      throw const FormatException('Invalid cache entry');
    }
    final handle = await file.open();
    late Uint8List bytes;
    try {
      bytes = await handle.read(maximumEntryBytes + 1);
    } finally {
      await handle.close();
    }
    if (bytes.length > maximumEntryBytes) {
      throw const FormatException('Changed cache entry');
    }
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map ||
        json.length != 5 ||
        json['schemaVersion'] != 1 ||
        json['resultSha256'] != digest ||
        json['bytes'] is! int ||
        json['jpeg'] is! String ||
        json['sha256'] is! String) {
      throw const FormatException('Invalid thumbnail receipt');
    }
    final image = base64Decode(json['jpeg'] as String);
    validateImage(image);
    if (image.length != json['bytes'] ||
        sha256.convert(image).toString() != json['sha256']) {
      throw const FormatException('Changed thumbnail image');
    }
    return (image: image, fingerprint: sha256.convert(bytes).toString());
  }

  Future<Uint8List?> read(String digest) async {
    await _root();
    final file = _file(digest);
    if (await FileSystemEntity.type(file.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return null;
    }
    return (await _read(file, digest)).image;
  }

  /// Recognized scratch files cannot authorize anything; stale bounded regular
  /// files may be discarded. Anything unexpected keeps the cache read-only.
  Future<void> prepare(String digest) async {
    await _root();
    final entries =
        <({File file, String digest, String fingerprint, DateTime modified})>[];
    var observed = 0;
    await for (final node in directory.list(followLinks: false)) {
      if (++observed > maximumEntries + 2) {
        throw const FormatException('Thumbnail inventory exceeds budget');
      }
      if (node is! File ||
          await FileSystemEntity.type(node.path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw const FormatException('Unknown thumbnail storage retained');
      }
      final name = p.basename(node.path);
      final scratch = RegExp(r'^([a-f0-9]{64})(?:\.json\.tmp|\.pending\.jpg)$')
          .firstMatch(name);
      if (scratch != null &&
          await node.length() <=
              (name.endsWith('.pending.jpg')
                  ? maximumScratchBytes
                  : maximumEntryBytes)) {
        await node.delete();
        continue;
      }
      final match = RegExp(r'^([a-f0-9]{64})\.json$').firstMatch(name);
      if (match == null) {
        throw const FormatException('Unknown thumbnail storage retained');
      }
      final key = match.group(1)!;
      final record = await _read(node, key);
      entries.add((
        file: node,
        digest: key,
        fingerprint: record.fingerprint,
        modified: (await node.stat()).modified,
      ));
    }
    entries.sort((a, b) {
      final age = a.modified.compareTo(b.modified);
      return age != 0 ? age : a.digest.compareTo(b.digest);
    });
    while (entries.length >= maximumEntries &&
        !entries.any((e) => e.digest == digest)) {
      final oldest = entries.removeAt(0);
      if ((await _read(oldest.file, oldest.digest)).fingerprint !=
          oldest.fingerprint) {
        throw const FormatException('Thumbnail changed before eviction');
      }
      await oldest.file.delete();
    }
  }

  File scratch(String digest) => _file(digest, '.pending.jpg');

  Future<void> removeScratch(String digest) async {
    await _root();
    for (final suffix in ['.pending.jpg', '.json.tmp']) {
      final file = _file(digest, suffix);
      if (await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await file.delete();
      }
    }
  }

  Future<void> write(
    String digest,
    Uint8List image, {
    bool Function()? current,
  }) async {
    validateImage(image);
    await prepare(digest);
    final target = _file(digest);
    final temporary = _file(digest, '.json.tmp');
    final payload = utf8.encode(
      jsonEncode({
        'schemaVersion': 1,
        'resultSha256': digest,
        'bytes': image.length,
        'sha256': sha256.convert(image).toString(),
        'jpeg': base64Encode(image),
      }),
    );
    if (payload.length > maximumEntryBytes ||
        await FileSystemEntity.type(target.path, followLinks: false) !=
            FileSystemEntityType.notFound ||
        await FileSystemEntity.type(temporary.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw const FormatException('Thumbnail storage changed');
    }
    try {
      if (current?.call() == false) throw StateError('Thumbnail canceled');
      await temporary.writeAsBytes(payload, flush: true);
      if (current?.call() == false) throw StateError('Thumbnail canceled');
      await temporary.rename(target.path);
    } finally {
      if (await FileSystemEntity.type(temporary.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await temporary.delete();
      }
    }
  }
}
