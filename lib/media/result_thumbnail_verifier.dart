import 'dart:io';

import 'package:crypto/crypto.dart';

/// Request-local only; caller must hold the application owner. A native read
/// invalidates the memo. No persisted stat-only trust replaces a full hash.
class ResultThumbnailVerifier {
  ResultThumbnailVerifier({
    required this.check,
    this.deadline = const Duration(seconds: 5),
  });
  final void Function() check;
  final Duration deadline;
  final _clock = Stopwatch()..start();
  final _memo = <String, ({FileStat stat, String hash})>{};
  static const chunkBytes = 64 * 1024;
  int bytesRead = 0, fullHashes = 0;

  void checkCurrent() {
    check();
    if (_clock.elapsed >= deadline) {
      throw const FormatException('Thumbnail deadline reached');
    }
  }

  bool _same(FileStat a, FileStat b) =>
      a.type == FileSystemEntityType.file &&
      b.type == FileSystemEntityType.file &&
      a.size == b.size &&
      a.modified == b.modified &&
      a.changed == b.changed &&
      a.mode == b.mode;

  /// Every request hashes at least once. Repeated receipt checks inside the
  /// same owner may reuse that hash only while the filesystem fingerprint stays
  /// unchanged. A changed fingerprint causes a fresh cancellable full hash.
  Future<String> hash(File file) async {
    checkCurrent();
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException('Linked thumbnail source');
    }
    final before = await file.stat();
    checkCurrent();
    final memo = _memo[file.path];
    if (memo != null && _same(before, memo.stat)) return memo.hash;
    final output = _DigestSink();
    final digest = sha256.startChunkedConversion(output);
    final handle = await file.open();
    var count = 0;
    fullHashes++;
    try {
      while (true) {
        checkCurrent();
        final chunk = await handle.read(chunkBytes);
        bytesRead += chunk.length;
        count += chunk.length;
        checkCurrent();
        if (chunk.isEmpty) break;
        digest.add(chunk);
      }
    } finally {
      await handle.close();
      digest.close();
    }
    checkCurrent();
    final after = await file.stat();
    if (!_same(before, after) ||
        count != before.size ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const FormatException(
        'Thumbnail source changed during verification',
      );
    }
    checkCurrent();
    final hash = output.value!.toString();
    if (_memo.length >= 8) _memo.remove(_memo.keys.first);
    _memo[file.path] = (stat: after, hash: hash);
    return hash;
  }

  void nativeReadCompleted() => _memo.clear();
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
