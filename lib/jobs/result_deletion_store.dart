import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../media/result_artifact.dart';
import 'job_record.dart';

class ResultManagementFailure implements Exception {
  const ResultManagementFailure(this.message);
  final String message;
}

class ResultDeletionReview {
  const ResultDeletionReview._(
    this.recordJson,
    this._manifestJson,
    this.bytes,
    this.uncertainExports,
  );
  final String recordJson, _manifestJson;
  final int bytes;
  final bool uncertainExports;
  JobRecord get record =>
      JobRecord.fromJson(jsonDecode(recordJson) as Map<String, dynamic>);
}

/// Private result deletion only. It never calls a native provider or removes a
/// source/journal. The caller holds the application/job operation lease.
class ResultDeletionStore {
  ResultDeletionStore(this.root);
  final Directory root;
  static final _id = RegExp(r'^[a-z0-9-]{8,100}$');
  static final _run = RegExp(r'^run-[1-9][0-9]*$');
  static final _result = RegExp(r'^result-[A-Za-z0-9_-]{6,120}$');
  static const _files = {
    'artifact.json',
    'oversized.json',
    'result.mp4',
    'result.mp3',
    'result.m4a',
    'result.wav',
  };
  static const _changed = ResultManagementFailure(
    'The job or its files changed. Review them again before deleting.',
  );

  String _jobId(String id) {
    if (!_id.hasMatch(id)) {
      throw const FormatException('Invalid deletion identity');
    }
    return id;
  }

  Directory _source(String id) =>
      Directory(p.join(root.path, 'results', _jobId(id)));
  Directory _trash(String id) =>
      Directory(p.join(root.path, 'result-deletion-trash', _jobId(id)));
  File _marker(String id) =>
      File(p.join(root.path, 'result-deletions', '${_jobId(id)}.json'));

  Future<FileSystemEntityType> _type(String path) async {
    final base = p.normalize(p.absolute(root.path)),
        target = p.normalize(p.absolute(path));
    if (target != base && !p.isWithin(base, target)) {
      throw const FormatException('Nonprivate deletion path');
    }
    if (await FileSystemEntity.type(base, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FormatException('Unrecognized private root');
    }
    var current = base;
    for (final part in p.split(p.relative(target, from: base))) {
      if (part == '.') continue;
      current = p.join(current, part);
      if (await FileSystemEntity.type(current, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const FormatException('Linked deletion path retained');
      }
    }
    return FileSystemEntity.type(target, followLinks: false);
  }

  Future<Map<String, dynamic>> _json(File file, {int budget = 65536}) async {
    if (await _type(file.path) != FileSystemEntityType.file ||
        await file.length() > budget) {
      throw const FormatException('Unrecognized private metadata');
    }
    return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  }

  bool _allowed(String name, String type) {
    final parts = p.posix.split(name);
    if (p.posix.normalize(name) != name ||
        p.posix.isAbsolute(name) ||
        parts.contains('..')) {
      return false;
    }
    final offset = _run.hasMatch(parts.first) ? 1 : 0;
    if (type == 'directory') {
      return (offset == 1 && parts.length == 1) ||
          (parts.length == offset + 1 && _result.hasMatch(parts[offset]));
    }
    return type == 'file' &&
        parts.length == offset + 2 &&
        _result.hasMatch(parts[offset]) &&
        _files.contains(parts.last);
  }

  void _validateManifest(List<dynamic> entries) {
    if (entries.length > 20000) {
      throw const FormatException('Deletion manifest exceeds budget');
    }
    final seen = <String>{};
    for (final raw in entries) {
      final e = raw as Map<String, dynamic>;
      final name = e['path'] as String, type = e['type'] as String;
      if (!seen.add(name) ||
          !_allowed(name, type) ||
          type == 'file' &&
              (e['bytes'] is! int ||
                  (e['bytes'] as int) < 0 ||
                  !RegExp(r'^[a-f0-9]{64}$').hasMatch('${e['sha256']}'))) {
        throw const FormatException('Invalid deletion manifest');
      }
    }
  }

  Future<List<Map<String, dynamic>>> _tree(Directory directory) async {
    final type = await _type(directory.path);
    if (type == FileSystemEntityType.notFound) return [];
    if (type != FileSystemEntityType.directory) {
      throw const FormatException('Unrecognized output tree');
    }
    final entries = <Map<String, dynamic>>[];
    await for (final node in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      final type = await _type(node.path);
      final name = p.relative(node.path, from: directory.path);
      final kind = type == FileSystemEntityType.directory
          ? 'directory'
          : 'file';
      if (!_allowed(name, kind) ||
          ![
            FileSystemEntityType.directory,
            FileSystemEntityType.file,
          ].contains(type)) {
        throw const FormatException('Unknown output retained');
      }
      final e = <String, dynamic>{'path': name, 'type': kind};
      if (kind == 'file') {
        final file = File(node.path), bytes = await File(node.path).length();
        e.addAll({'bytes': bytes, 'sha256': await fileSha256(file)});
        if (await file.length() != bytes) throw _changed;
      }
      entries.add(e);
      if (entries.length > 20000) {
        throw const FormatException('Output review exceeds budget');
      }
    }
    entries.sort(
      (a, b) => (a['path'] as String).compareTo(b['path'] as String),
    );
    return entries;
  }

  Future<void> _references(JobRecord reviewed) async {
    final directory = Directory(p.join(root.path, 'jobs'));
    if (await _type(directory.path) != FileSystemEntityType.directory) {
      throw _changed;
    }
    final prefix = 'results/${_jobId(reviewed.id)}';
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is! File || !entry.path.endsWith('.json')) throw _changed;
      final other = JobRecord.fromJson(await _json(File(entry.path)));
      if (p.basename(entry.path) != '${other.id}.json') throw _changed;
      final sameJob = other.id == reviewed.id;
      for (final ref in [
        other.inputPath,
        if (!sameJob) other.resultPath,
        if (!sameJob) other.oversizedPath,
      ].whereType<String>()) {
        if (ref.isEmpty ||
            ref == '.' ||
            ref == '..' ||
            p.posix.isAbsolute(ref) ||
            p.posix.normalize(ref) != ref ||
            ref.startsWith('../')) {
          throw _changed;
        }
        if (ref == prefix ||
            p.posix.isWithin(prefix, ref) ||
            p.posix.isWithin(ref, prefix)) {
          throw const ResultManagementFailure(
            'Another saved job uses these files. They were retained.',
          );
        }
      }
    }
  }

  Future<bool> _uncertain(JobRecord record) async {
    final unresolvedCurrent =
        record.exportCleanupPending ||
        [
          ExportState.interrupted,
          ExportState.choosing,
          ExportState.writing,
        ].contains(record.exportState);
    var uncertain = unresolvedCurrent;
    final dir = Directory(p.join(root.path, 'export-journal'));
    if (await _type(dir.path) == FileSystemEntityType.notFound) {
      return uncertain;
    }
    if (await _type(dir.path) != FileSystemEntityType.directory) return true;
    await for (final entry in dir.list(followLinks: false)) {
      try {
        final journal = await _json(File(entry.path), budget: 200000);
        final source = journal['source'];
        if (source is! String) {
          uncertain = true;
          continue;
        }
        if (!p.posix.isWithin('results/${record.id}', source)) continue;
        final currentVerified =
            journal['attempt'] == record.exportAttemptId &&
            record.exportState == ExportState.saved &&
            (record.exportVerified || record.exportSystemConfirmed) &&
            !record.exportCleanupPending;
        if (!currentVerified &&
            (journal['cleanupPending'] == true ||
                !{
                  'verified',
                  'confirmed',
                  'canceled',
                }.contains(journal['phase']))) {
          uncertain = true;
        }
      } catch (_) {
        uncertain = true;
      }
    }
    return uncertain;
  }

  Future<ResultDeletionReview> review(JobRecord record) async {
    if (record.isActive ||
        record.state == JobState.ready ||
        record.state == JobState.deleted) {
      throw const ResultManagementFailure(
        'Finish the current job before reviewing result deletion.',
      );
    }
    final durable = JobRecord.fromJson(
      await _json(File(p.join(root.path, 'jobs', '${_jobId(record.id)}.json'))),
    );
    if (jsonEncode(durable.toJson()) != jsonEncode(record.toJson()) ||
        await read(record.id) != null) {
      throw _changed;
    }
    await _references(record);
    final tree = await _tree(_source(record.id));
    return ResultDeletionReview._(
      jsonEncode(record.toJson()),
      jsonEncode(tree),
      tree.fold(0, (int n, e) => n + ((e['bytes'] as int?) ?? 0)),
      await _uncertain(record),
    );
  }

  /// Returns only after durable authorization. No output bytes are touched here.
  Future<void> commit(
    ResultDeletionReview reviewed, {
    bool acknowledgeUncertainExports = false,
  }) async {
    final fresh = await review(reviewed.record);
    if (fresh.recordJson != reviewed.recordJson ||
        fresh._manifestJson != reviewed._manifestJson ||
        fresh.uncertainExports != reviewed.uncertainExports) {
      throw _changed;
    }
    if (fresh.uncertainExports && !acknowledgeUncertainExports) {
      throw const ResultManagementFailure(
        'Check the uncertain external save, or explicitly acknowledge it before deleting the app result.',
      );
    }
    final destination = _marker(reviewed.record.id),
        temporary = File('${_marker(reviewed.record.id).path}.tmp');
    await _type(destination.parent.path);
    await destination.parent.create(recursive: true);
    if (await _type(destination.path) != FileSystemEntityType.notFound ||
        ![
          FileSystemEntityType.notFound,
          FileSystemEntityType.file,
        ].contains(await _type(temporary.path))) {
      throw _changed;
    }
    final payload = jsonEncode({
      'schemaVersion': 1,
      'record': jsonDecode(reviewed.recordJson),
      'manifest': jsonDecode(reviewed._manifestJson),
      'uncertainExports': reviewed.uncertainExports,
      'acknowledgedUncertainExports': acknowledgeUncertainExports,
    });
    if (utf8.encode(payload).length > 4 * 1024 * 1024) {
      throw const ResultManagementFailure(
        'This result has too many retained output entries to review safely. Files were retained.',
      );
    }
    try {
      await temporary.writeAsString(payload, flush: true);
      await temporary.rename(destination.path);
    } catch (_) {
      if (await _type(temporary.path) == FileSystemEntityType.file) {
        await temporary.delete();
      }
      rethrow;
    }
  }

  Future<ResultDeletionReview?> read(String id) async {
    final file = _marker(id);
    if (await _type(file.path) == FileSystemEntityType.notFound) return null;
    final value = await _json(file, budget: 4 * 1024 * 1024);
    if (value['schemaVersion'] != 1 ||
        value['uncertainExports'] == true &&
            value['acknowledgedUncertainExports'] != true) {
      throw const FormatException('Invalid deletion receipt');
    }
    final record = JobRecord.fromJson(value['record'] as Map<String, dynamic>);
    if (record.id != id ||
        record.isActive ||
        record.state == JobState.ready ||
        record.state == JobState.deleted) {
      throw _changed;
    }
    final entries = value['manifest'] as List<dynamic>;
    _validateManifest(entries);
    return ResultDeletionReview._(
      jsonEncode(record.toJson()),
      jsonEncode(entries),
      entries.fold(0, (int n, e) => n + (((e as Map)['bytes'] as int?) ?? 0)),
      false,
    );
  }

  /// A partial, unchanged subset in quarantine is resumable. An unknown or
  /// changed tree remains retained, and its record reports cleanup pending.
  Future<bool> drain(ResultDeletionReview authorization) async {
    final source = _source(authorization.record.id),
        trash = _trash(authorization.record.id);
    try {
      await _references(authorization.record);
      final sourceType = await _type(source.path),
          trashType = await _type(trash.path);
      if (sourceType == FileSystemEntityType.notFound &&
          trashType == FileSystemEntityType.notFound) {
        return true;
      }
      if (sourceType != FileSystemEntityType.notFound) {
        if (trashType != FileSystemEntityType.notFound ||
            jsonEncode(await _tree(source)) != authorization._manifestJson) {
          return false;
        }
        await _type(trash.parent.path);
        await trash.parent.create(recursive: true);
        await source.rename(trash.path);
      }
      final expected = {
        for (final e in jsonDecode(authorization._manifestJson) as List)
          e['path'] as String: jsonEncode(e),
      };
      final remaining = await _tree(trash);
      if (remaining.any((e) => expected[e['path']] != jsonEncode(e))) {
        return false;
      }
      for (final e in remaining.where((e) => e['type'] == 'file')) {
        final file = File(p.join(trash.path, e['path'] as String));
        if (await _type(file.path) != FileSystemEntityType.file ||
            await fileSha256(file) != e['sha256']) {
          return false;
        }
        await file.delete();
      }
      final dirs =
          remaining
              .where((e) => e['type'] == 'directory')
              .map((e) => e['path'] as String)
              .toList()
            ..sort((a, b) => b.length.compareTo(a.length));
      for (final path in dirs) {
        final directory = Directory(p.join(trash.path, path));
        if (await _type(directory.path) != FileSystemEntityType.directory ||
            !await directory.list(followLinks: false).isEmpty) {
          return false;
        }
        await directory.delete();
      }
      if (await _type(trash.path) != FileSystemEntityType.directory ||
          !await trash.list(followLinks: false).isEmpty) {
        return false;
      }
      await trash.delete();
      return true;
    } catch (_) {
      return false;
    }
  }
}
