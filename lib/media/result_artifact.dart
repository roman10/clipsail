import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'media_types.dart';

Future<String> fileSha256(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

enum ArtifactDisposition { completed, oversized }

/// A receipt is written only after probe, byte-count and complete decode checks.
/// Publishing the directory is the commit point. A process restart can recover
/// this result even if the separate job record was not updated yet.
class ResultArtifact {
  const ResultArtifact({
    required this.result,
    required this.request,
    required this.sourceBytes,
    required this.sourceSha256,
    required this.resultSha256,
    this.disposition = ArtifactDisposition.completed,
  });
  final ConversionResult result;
  final ArtifactDisposition disposition;
  final Map<String, dynamic> request;
  final int sourceBytes;
  final String sourceSha256, resultSha256;
  static const receiptName = 'artifact.json';

  static Future<ConversionResult> publish({
    required Directory pending,
    required File file,
    required File source,
    required Map<String, dynamic> request,
    required MediaInfo media,
    required int bytes,
    required int attempts,
    required String encoder,
    required Duration elapsed,
    required void Function() checkCanceled,
    ArtifactDisposition disposition = ArtifactDisposition.completed,
  }) async {
    _validateDisposition(request, bytes, disposition);
    final receipt = {
      'schemaVersion': 1,
      if (disposition == ArtifactDisposition.oversized)
        'disposition': disposition.name,
      'request': request,
      'sourceBytes': await source.length(),
      'sourceSha256': await fileSha256(source),
      'file': p.basename(file.path),
      'bytes': bytes,
      'sha256': await fileSha256(file),
      'actual': media.toJson(),
      'attempts': attempts,
      'encoder': encoder,
      'elapsedMs': elapsed.inMilliseconds,
    };
    await File(p.join(pending.path, _receipt(disposition)))
        .writeAsString(jsonEncode(receipt), flush: true);
    checkCanceled();
    final suffix = p.basename(pending.path).substring('pending-'.length);
    final published = await pending.rename(
      p.join(pending.parent.path, 'result-$suffix'),
    );
    // A late cancellation must not delete an already committed result.
    return ConversionResult(
      file: File(p.join(published.path, p.basename(file.path))),
      media: media,
      bytes: bytes,
      attempts: attempts,
      encoder: encoder,
      elapsed: elapsed,
    );
  }

  static String _receipt(ArtifactDisposition disposition) =>
      disposition == ArtifactDisposition.oversized
      ? 'oversized.json'
      : receiptName;

  static void _validateDisposition(
    Map<String, dynamic> request,
    int bytes,
    ArtifactDisposition disposition,
  ) {
    final settings = request['videoSettings'];
    final cap = settings is Map ? settings['targetBytes'] : null;
    if (disposition == ArtifactDisposition.oversized) {
      if (request['operation'] != 'video' ||
          cap is! int ||
          cap <= 0 ||
          bytes <= cap ||
          settings['retainOversized'] != true) {
        throw const FormatException('Invalid oversized alternative');
      }
    } else if (cap != null && (cap is! int || cap <= 0 || bytes > cap)) {
      throw const FormatException('Result does not meet its size limit');
    }
  }

  static Future<Map<String, dynamic>> _readReceipt(File file) async {
    final handle = await file.open();
    try {
      // Enforce the metadata budget on the opened stream as well as its stat:
      // a concurrent growth after the length check cannot allocate unboundedly.
      final bytes = await handle.read(65537);
      if (bytes.length > 65536 || (await handle.read(1)).isNotEmpty) {
        throw const FormatException('Invalid artifact receipt');
      }
      return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } finally {
      await handle.close();
    }
  }

  /// [hashFile] must verify full file SHA-256 (or throw); thumbnail callers use
  /// a cancellable reader and an exclusive-owner, unchanged-fingerprint memo.
  static Future<ResultArtifact> read(
    Directory directory, {
    ArtifactDisposition disposition = ArtifactDisposition.completed,
    Future<String> Function(File)? hashFile,
  }) async {
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FormatException('Invalid artifact directory');
    }
    final receiptFile = File(p.join(directory.path, _receipt(disposition)));
    if (await FileSystemEntity.type(receiptFile.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await receiptFile.length() > 65536) {
      throw const FormatException('Invalid artifact receipt');
    }
    final j = await _readReceipt(receiptFile);
    if (j['schemaVersion'] != 1 ||
        j['bytes'] is! int ||
        (j['bytes'] as int) <= 0 ||
        ![
          'result.mp4',
          'result.mp3',
          'result.m4a',
          'result.wav',
        ].contains(j['file'])) {
      throw const FormatException('Unsupported artifact receipt');
    }
    if ((j['disposition'] ?? 'completed') != disposition.name) {
      throw const FormatException('Unexpected artifact disposition');
    }
    _validateDisposition(
      j['request'] as Map<String, dynamic>,
      j['bytes'] as int,
      disposition,
    );
    final file = File(p.join(directory.path, j['file'] as String));
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != j['bytes'] ||
        await (hashFile ?? fileSha256)(file) != j['sha256']) {
      throw const FormatException('Artifact integrity check failed');
    }
    return ResultArtifact(
      disposition: disposition,
      result: ConversionResult(
        file: file,
        media: MediaInfo.fromProbe(j['actual'] as Map<String, dynamic>),
        bytes: j['bytes'] as int,
        attempts: j['attempts'] as int,
        encoder: j['encoder'] as String,
        elapsed: Duration(milliseconds: j['elapsedMs'] as int),
      ),
      request: j['request'] as Map<String, dynamic>,
      sourceBytes: j['sourceBytes'] as int,
      sourceSha256: j['sourceSha256'] as String,
      resultSha256: j['sha256'] as String,
    );
  }
}
