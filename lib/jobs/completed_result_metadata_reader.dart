import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../media/result_artifact.dart';
import '../media/media_engine.dart';
import '../platform/file_types.dart';
import 'job_record.dart';
import 'job_store.dart';

/// Reads a completed receipt without recovery, state changes or a native owner.
/// Each call fully hashes the output; no stat-only or cross-request cache exists.
class CompletedResultMetadataReader {
  const CompletedResultMetadataReader(
    this.store, {
    this.deadline = const Duration(seconds: 10),
  });
  final JobStore store;
  final Duration deadline;

  Future<ResultArtifact> read(
    JobRecord reviewed, {
    required bool Function() current,
  }) => _CompletedRead(store, reviewed, current, deadline).run();
}

class _CompletedRead {
  _CompletedRead(this.store, this.reviewed, this.current, this.deadline)
    : identity = jsonEncode(JobRecord.fromJson(reviewed.toJson()).toJson());
  final JobStore store;
  final JobRecord reviewed;
  final bool Function() current;
  final Duration deadline;
  final String identity;
  final _clock = Stopwatch()..start();
  FileActionFailure? _failure;
  FileStat? _hashedStat;
  String? _receiptHash;
  Map<String, dynamic>? _receipt;

  Never _invalid() {
    _failure = const FileActionFailure(FileActionError.invalidResult);
    throw _failure!;
  }

  void _check() {
    if (_failure != null) throw _failure!;
    if (!current()) {
      _failure = const FileActionFailure(FileActionError.busy);
      throw _failure!;
    }
    if (_clock.elapsed >= deadline) _invalid();
  }

  bool _sameStat(FileStat a, FileStat b) =>
      a.type == FileSystemEntityType.file &&
      b.type == FileSystemEntityType.file &&
      a.size == b.size &&
      a.modified == b.modified &&
      a.changed == b.changed &&
      a.mode == b.mode;

  Future<void> _regular(File file) async {
    _check();
    final relative = store.relative(file.path);
    var cursor = p.normalize(p.absolute(store.root.path));
    if (await FileSystemEntity.type(cursor, followLinks: false) !=
        FileSystemEntityType.directory) {
      _invalid();
    }
    _check();
    final parts = p.split(relative);
    for (var i = 0; i < parts.length; i++) {
      cursor = p.join(cursor, parts[i]);
      final type = await FileSystemEntity.type(cursor, followLinks: false);
      _check();
      if (type !=
          (i == parts.length - 1
              ? FileSystemEntityType.file
              : FileSystemEntityType.directory)) {
        _invalid();
      }
    }
  }

  Future<List<int>> _receiptBytes(File file) async {
    await _regular(file);
    final before = await file.stat();
    _check();
    if (before.size <= 0 || before.size > 65536) _invalid();
    final handle = await file.open();
    late List<int> bytes;
    try {
      bytes = await handle.read(65537);
      _check();
      if (bytes.length != before.size || bytes.length > 65536) _invalid();
      if ((await handle.read(1)).isNotEmpty) _invalid();
      _check();
    } finally {
      await handle.close();
    }
    await _regular(file);
    final after = await file.stat();
    _check();
    if (!_sameStat(before, after)) _invalid();
    return bytes;
  }

  Future<void> _recordCurrent() async {
    _check();
    final durable = await store.load(reviewed.id);
    _check();
    if (jsonEncode(durable.toJson()) != identity) _invalid();
    if (await store.deletions.read(reviewed.id) != null) _invalid();
    _check();
  }

  Future<String> _hash(File file) async {
    try {
      _check();
      // A second candidate must not be hidden by ignoring its read failure.
      // The sticky failure propagates through JobStore.artifact's catch/check.
      if (store.relative(file.path) != reviewed.resultPath) _invalid();
      await _regular(file);
      final receipt = File(p.join(file.parent.path, 'artifact.json'));
      final raw = await _receiptBytes(receipt);
      _receiptHash = sha256.convert(raw).toString();
      _receipt = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
      final before = await file.stat();
      _check();
      if (before.size != reviewed.resultBytes) _invalid();
      final sink = _DigestSink();
      final digest = sha256.startChunkedConversion(sink);
      final handle = await file.open();
      var count = 0;
      try {
        while (true) {
          _check();
          final chunk = await handle.read(64 * 1024);
          _check();
          count += chunk.length;
          if (count > reviewed.resultBytes!) _invalid();
          if (chunk.isEmpty) break;
          digest.add(chunk);
        }
      } finally {
        await handle.close();
        digest.close();
      }
      await _regular(file);
      final after = await file.stat();
      _check();
      if (count != before.size || !_sameStat(before, after)) _invalid();
      _hashedStat = after;
      return sink.value!.toString();
    } on FileActionFailure {
      rethrow;
    } catch (_) {
      _invalid();
    }
  }

  Future<ResultArtifact> run() async {
    try {
      _check();
      if (reviewed.state != JobState.completed ||
          reviewed.resultDeletionPending ||
          reviewed.resultPath == null ||
          reviewed.resultSha256 == null ||
          (reviewed.resultBytes ?? 0) <= 0 ||
          reviewed.actual == null) {
        _invalid();
      }
      await _recordCurrent();
      final artifact = await store.artifact(
        reviewed,
        hashFile: _hash,
        check: _check,
      );
      _check();
      if (artifact == null ||
          artifact.disposition != ArtifactDisposition.completed ||
          store.relative(artifact.result.file.path) != reviewed.resultPath ||
          artifact.resultSha256 != reviewed.resultSha256 ||
          artifact.result.bytes != reviewed.resultBytes ||
          artifact.sourceSha256 != reviewed.sourceSha256 ||
          artifact.sourceBytes != reviewed.sourceBytes ||
          jsonEncode(artifact.request) !=
              jsonEncode(reviewed.request.toJson()) ||
          jsonEncode(artifact.result.media.toJson()) !=
              jsonEncode(
                MediaInfo.fromProbe(reviewed.actual!.toJson()).toJson(),
              ) ||
          _hashedStat == null ||
          _receipt == null) {
        _invalid();
      }
      final receipt = File(
        p.join(artifact.result.file.parent.path, 'artifact.json'),
      );
      final raw = await _receiptBytes(receipt);
      if (sha256.convert(raw).toString() != _receiptHash ||
          _receipt!['schemaVersion'] != 1 ||
          (_receipt!['disposition'] ?? 'completed') != 'completed' ||
          _receipt!['file'] != p.basename(artifact.result.file.path) ||
          _receipt!['sourceSha256'] != artifact.sourceSha256 ||
          _receipt!['sourceBytes'] != artifact.sourceBytes ||
          jsonEncode(_receipt!['request']) != jsonEncode(artifact.request) ||
          _receipt!['sha256'] != artifact.resultSha256 ||
          _receipt!['bytes'] != artifact.result.bytes ||
          jsonEncode(
                MediaInfo.fromProbe(_receipt!['actual'] as Map<String, dynamic>)
                    .toJson(),
              ) !=
              jsonEncode(artifact.result.media.toJson()) ||
          _receipt!['encoder'] != artifact.result.encoder ||
          _receipt!['elapsedMs'] != artifact.result.elapsed.inMilliseconds ||
          _receipt!['attempts'] != artifact.result.attempts) {
        _invalid();
      }
      await _regular(artifact.result.file);
      final finalStat = await artifact.result.file.stat();
      _check();
      if (!_sameStat(_hashedStat!, finalStat)) _invalid();
      await _recordCurrent();
      _check();
      return artifact;
    } on FileActionFailure {
      rethrow;
    } catch (_) {
      _invalid();
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
