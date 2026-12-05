import 'dart:io';
import 'dart:typed_data';

import 'media_types.dart';

/// Parse ISO BMFF box boundaries, never search arbitrary user metadata for words.
/// The moov metadata budget prevents a crafted file from allocating unbounded RAM.
Future<bool> isProtectedIsoMedia(File input) async {
  final file = await input.open();
  try {
    final length = await file.length();
    var offset = 0;
    while (offset + 8 <= length) {
      await file.setPosition(offset);
      final head = await file.read(16);
      if (head.length < 8) return false;
      final data = ByteData.sublistView(head);
      var size = data.getUint32(0);
      var header = 8;
      if (size == 1) {
        if (head.length < 16) return false;
        size = data.getUint64(8);
        header = 16;
      }
      if (size == 0) size = length - offset;
      if (size < header || offset + size > length) return false;
      final type = String.fromCharCodes(head.sublist(4, 8));
      if (type == 'pssh') return true;
      if (type == 'moov') {
        if (size > 16 * 1024 * 1024) {
          throw const MediaFailure(MediaError.unsupportedProfile);
        }
        await file.setPosition(offset + header);
        if (_protectedBoxes(await file.read(size - header))) return true;
      }
      offset += size;
    }
    return false;
  } finally {
    await file.close();
  }
}

bool _protectedBoxes(Uint8List bytes, [int depth = 0]) {
  if (depth > 16) throw const MediaFailure(MediaError.invalidMedia);
  var offset = 0;
  final data = ByteData.sublistView(bytes);
  while (offset + 8 <= bytes.length) {
    var size = data.getUint32(offset);
    var header = 8;
    if (size == 1) {
      if (offset + 16 > bytes.length) return false;
      size = data.getUint64(offset + 8);
      header = 16;
    }
    if (size == 0) size = bytes.length - offset;
    if (size < header || offset + size > bytes.length) return false;
    final type = String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
    if (['encv', 'enca', 'drms', 'drmi', 'pssh', 'tenc'].contains(type)) {
      return true;
    }
    final extra = type == 'stsd' ? 8 : 0;
    if ([
          'trak',
          'mdia',
          'minf',
          'stbl',
          'sinf',
          'schi',
          'stsd',
        ].contains(type) &&
        size >= header + extra &&
        _protectedBoxes(
          Uint8List.sublistView(bytes, offset + header + extra, offset + size),
          depth + 1,
        )) {
      return true;
    }
    offset += size;
  }
  return false;
}
