import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../inputs/input_store.dart';
import '../jobs/job_record.dart';
import '../jobs/job_store.dart';
import '../media/result_artifact.dart';

class InputRetentionStatus {
  const InputRetentionStatus(this.expiresAt, {this.expired = false});
  final DateTime expiresAt;
  final bool expired;
}

class RetentionSweep {
  const RetentionSweep(this.expired, this.retained);
  final int expired, retained;
}

/// Approved input expiry only. The caller holds the app operation lease.
/// No provider access, result deletion, job mutation or export replay occurs.
class InputRetentionStore {
  InputRetentionStore(
    this.root, {
    required this.isBusy,
    required this.selectedInputs,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;
  final Directory root;
  final bool Function() isBusy;
  final Iterable<String> Function() selectedInputs;
  final DateTime Function() clock;
  static const lifetime = Duration(days: 7);
  static final _id = RegExp(r'^[A-Za-z0-9-]{8,120}$');
  bool _running = false;

  String _identifier(String attempt) {
    if (!_id.hasMatch(attempt)) {
      throw const FormatException('Invalid retention identity');
    }
    return attempt;
  }

  File _ledger(String id) =>
      File(p.join(root.path, 'input-retention', '${_identifier(id)}.json'));
  Directory _input(String id) =>
      Directory(p.join(root.path, 'inputs', 'import-${_identifier(id)}'));
  Directory _trash(String id) =>
      Directory(p.join(root.path, 'input-retention-trash', _identifier(id)));
  File _attempt(String id) =>
      File(p.join(root.path, 'input-attempts', '${_identifier(id)}.json'));

  Future<T> _exclusive<T>(
    Future<T> Function() operation, {
    bool registration = false,
  }) async {
    if (_running || (!registration && isBusy())) {
      throw StateError('Retention is busy');
    }
    _running = true;
    try {
      return await operation();
    } finally {
      _running = false;
    }
  }

  Future<FileSystemEntityType> _type(String path) async {
    final base = p.normalize(p.absolute(root.path)),
        target = p.normalize(p.absolute(path));
    if (!p.isWithin(base, target) && base != target) {
      throw const FormatException('Nonprivate retention path');
    }
    if (await FileSystemEntity.type(base, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FormatException('Invalid private root');
    }
    var current = base;
    for (final part in p.split(p.relative(target, from: base))) {
      if (part == '.') continue;
      current = p.join(current, part);
      if (await FileSystemEntity.type(current, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const FormatException('Linked retention storage');
      }
    }
    return FileSystemEntity.type(target, followLinks: false);
  }

  Future<Map<String, dynamic>> _json(File file) async {
    if (await _type(file.path) != FileSystemEntityType.file ||
        await file.length() > 65536) {
      throw const FormatException('Invalid retention metadata');
    }
    return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  }

  Future<List<FileSystemEntity>> _entries(String name) async {
    final directory = Directory(p.join(root.path, name));
    final type = await _type(directory.path);
    if (type == FileSystemEntityType.notFound) return [];
    if (type != FileSystemEntityType.directory) {
      throw const FormatException('Invalid retention tree');
    }
    return directory.list(followLinks: false).toList();
  }

  Future<Map<String, dynamic>?> _read(String id) async {
    final file = _ledger(id);
    if (await _type(file.path) == FileSystemEntityType.notFound) return null;
    final value = await _json(file);
    final started = DateTime.parse(value['startedAt'] as String),
        expires = DateTime.parse(value['expiresAt'] as String);
    if (value['schemaVersion'] != 1 ||
        value['attempt'] != id ||
        value['bytes'] is! int ||
        (value['bytes'] as int) <= 0 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch('${value['sha256']}') ||
        expires.isBefore(started.add(lifetime)) ||
        value['expired'] is! bool) {
      throw const FormatException('Invalid retention ledger');
    }
    if (value['expired'] == true) {
      if (value['quarantined'] is! bool ||
          DateTime.parse(value['authorizedAt'] as String).isBefore(expires)) {
        throw const FormatException('Invalid expiry phase');
      }
      final manifest = value['manifest'] as Map<String, dynamic>;
      if (manifest.length != 2 ||
          !manifest.containsKey('input.json') ||
          !manifest.containsKey('source.media')) {
        throw const FormatException('Invalid input expiry authorization');
      }
      for (final fact in manifest.values) {
        if (fact is! Map ||
            fact['bytes'] is! int ||
            (fact['bytes'] as int) <= 0 ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch('${fact['sha256']}')) {
          throw const FormatException('Invalid expiry manifest');
        }
      }
      if (manifest['source.media']['bytes'] != value['bytes'] ||
          manifest['source.media']['sha256'] != value['sha256']) {
        throw const FormatException('Expiry source mismatch');
      }
      final attempt = value['nativeAttempt'] as Map<String, dynamic>;
      if (attempt['schemaVersion'] != 1 ||
          attempt['attempt'] != id ||
          attempt['phase'] != 'staged' ||
          !['files', 'photos'].contains(attempt['kind'])) {
        throw const FormatException('Invalid expiry attempt');
      }
    }
    return value;
  }

  Future<void> _write(String id, Map<String, dynamic> value) async {
    final file = _ledger(id), pending = File('${_ledger(id).path}.tmp');
    await _type(file.parent.path);
    await file.parent.create(recursive: true);
    if (!{
      FileSystemEntityType.file,
      FileSystemEntityType.notFound,
    }.contains(await _type(pending.path))) {
      throw const FormatException('Invalid retention pending metadata');
    }
    // A .tmp never grants permission to remove bytes.
    await pending.writeAsString(jsonEncode(value), flush: true);
    await pending.rename(file.path);
  }

  Future<InputRetentionStatus?> status(String attempt) async {
    final value = await _read(attempt);
    return value == null
        ? null
        : InputRetentionStatus(
            DateTime.parse(value['expiresAt'] as String),
            expired: value['expired'] == true,
          );
  }

  /// Read-only thumbnail authority. Does not register/renew retention or drain
  /// expiry; a caller must hold its owner and check this deadline at each read.
  Future<InputRetentionStatus> verifyIdentity(
    String attempt, {
    required int bytes,
    required String sha256,
  }) async {
    final value = await _read(attempt);
    if (value == null ||
        value['expired'] != false ||
        value['bytes'] != bytes ||
        value['sha256'] != sha256) {
      throw const FormatException('Retained input identity unavailable');
    }
    return InputRetentionStatus(DateTime.parse(value['expiresAt'] as String));
  }

  Future<void> track(StagedInput input) => _exclusive(() async {
    final existing = await _read(input.attempt);
    if (existing != null) {
      if (existing['bytes'] != input.bytes ||
          existing['sha256'] != input.sha256 ||
          existing['expired'] == true) {
        throw const FormatException('Retained input identity changed');
      }
      return;
    }
    final verified = await InputStore(root).read(input.attempt);
    if (verified.sha256 != input.sha256 || verified.bytes != input.bytes) {
      throw const FormatException('Input changed');
    }
    final now = clock().toUtc();
    await _write(input.attempt, {
      'schemaVersion': 1,
      'attempt': input.attempt,
      'bytes': input.bytes,
      'sha256': input.sha256,
      'startedAt': now.toIso8601String(),
      'expiresAt': now.add(lifetime).toIso8601String(),
      'expired': false,
    });
  }, registration: true);

  Future<List<JobRecord>> _jobs() async {
    final jobs = <JobRecord>[];
    for (final entry in await _entries('jobs')) {
      if (entry is! File || p.extension(entry.path) != '.json') {
        throw const FormatException('Unpublished job retained');
      }
      final id = p.basenameWithoutExtension(entry.path),
          job = await JobStore(root)
              .load(p.basenameWithoutExtension(entry.path));
      if (job.id != id) throw const FormatException('Job identity mismatch');
      for (final ref in [
        job.inputPath,
        job.resultPath,
        job.oversizedPath,
      ].whereType<String>()) {
        if (ref.isEmpty ||
            ref == '.' ||
            p.isAbsolute(ref) ||
            p.normalize(ref) != ref ||
            ref.startsWith('../')) {
          throw const FormatException('Unknown ownership');
        }
      }
      if (job.isActive ||
          {
            ExportState.choosing,
            ExportState.writing,
          }.contains(job.exportState)) {
        throw const FormatException('Active work retained');
      }
      jobs.add(job);
    }
    return jobs;
  }

  Future<bool> _protected(String id, List<JobRecord> jobs) async {
    final source = 'inputs/import-$id';
    bool intersects(String ref) =>
        ref == source || p.isWithin(source, ref) || p.isWithin(ref, source);
    for (final selected in selectedInputs()) {
      final absolute = p.normalize(p.absolute(selected));
      if (!p.isWithin(p.normalize(p.absolute(root.path)), absolute)) {
        throw const FormatException('Unknown selection');
      }
      if (intersects(p.relative(absolute, from: root.path))) return true;
    }
    final owners = jobs
        .where(
          (job) =>
              intersects(job.inputPath) ||
              [
                job.resultPath,
                job.oversizedPath,
              ].whereType<String>().any(intersects),
        )
        .toList();
    if (owners.any(
      (job) =>
          job.inputPath != '$source/source.media' ||
          [
            job.resultPath,
            job.oversizedPath,
          ].whereType<String>().any(intersects) ||
          clock().toUtc().isBefore(job.createdAt.toUtc().add(lifetime)),
    )) {
      return true;
    }
    if (owners.any(
      (job) =>
          job.exportCleanupPending ||
          {
            ExportState.interrupted,
            ExportState.choosing,
            ExportState.writing,
          }.contains(job.exportState),
    )) {
      return true;
    }
    // Inspect every historical journal, not just a job's latest save attempt.
    for (final entry in await _entries('export-journal')) {
      final journal = await _json(File(entry.path));
      final ref = journal['source'];
      if (ref is! String ||
          !(ref.startsWith('results/') || ref.startsWith('diagnostics/')) ||
          ref.isEmpty ||
          p.isAbsolute(ref) ||
          p.normalize(ref) != ref ||
          ref.startsWith('../')) {
        throw const FormatException('Unknown export ownership');
      }
      final related =
          intersects(ref) ||
          owners.any((job) => p.isWithin('results/${job.id}', ref));
      if (related &&
          (journal['cleanupPending'] == true ||
              !{
                'verified',
                'confirmed',
                'canceled',
              }.contains(journal['phase']))) {
        return true;
      }
    }
    return false;
  }

  Future<Map<String, dynamic>> _tree(Directory directory) async {
    if (await _type(directory.path) != FileSystemEntityType.directory) {
      throw const FormatException('Invalid input tree');
    }
    final result = <String, dynamic>{};
    await for (final entry in directory.list(followLinks: false)) {
      final name = p.basename(entry.path);
      if (!{'source.media', 'input.json'}.contains(name) ||
          await _type(entry.path) != FileSystemEntityType.file) {
        throw const FormatException('Unknown input retained');
      }
      final file = File(entry.path), bytes = await File(entry.path).length();
      result[name] = {'bytes': bytes, 'sha256': await fileSha256(file)};
      if (await file.length() != bytes) {
        throw const FormatException('Changing input');
      }
    }
    return result;
  }

  bool _same(Object? a, Object? b) {
    if (a is Map && b is Map) {
      return a.length == b.length &&
          a.keys.every((key) => b.containsKey(key) && _same(a[key], b[key]));
    }
    if (a is List && b is List) {
      return a.length == b.length &&
          List.generate(a.length, (i) => i).every((i) => _same(a[i], b[i]));
    }
    return a == b;
  }

  Future<Map<String, dynamic>> _native(String id) async {
    final file = _attempt(id);
    if (await _type('${file.path}.tmp') != FileSystemEntityType.notFound) {
      throw const FormatException('Import changing');
    }
    final value = await _json(file);
    if (value['schemaVersion'] != 1 ||
        value['attempt'] != id ||
        value['phase'] != 'staged' ||
        !{'files', 'photos'}.contains(value['kind'])) {
      throw const FormatException('Import not idle');
    }
    return value;
  }

  Future<bool> _drain(String id, Map<String, dynamic> authorization) async {
    try {
      if (isBusy() ||
          await _protected(id, await _jobs()) ||
          !_same(await _read(id), authorization)) {
        return false;
      }
      final source = _input(id), trash = _trash(id);
      final sourceType = await _type(source.path),
          trashType = await _type(trash.path);
      if (sourceType != FileSystemEntityType.notFound) {
        // Once moved, this authorization can never delete a recreated source.
        if (authorization['quarantined'] == true) return false;
        if (trashType != FileSystemEntityType.notFound ||
            !_same(await _tree(source), authorization['manifest']) ||
            !_same(await _native(id), authorization['nativeAttempt'])) {
          return false;
        }
        await _type(trash.parent.path);
        await trash.parent.create(recursive: true);
        await source.rename(trash.path);
        authorization = {...authorization, 'quarantined': true};
        await _write(id, authorization);
        await afterQuarantine(id);
      }
      if (await _type(trash.path) != FileSystemEntityType.notFound) {
        if (authorization['quarantined'] != true) {
          authorization = {...authorization, 'quarantined': true};
          await _write(id, authorization);
        }
        if (isBusy() ||
            await _protected(id, await _jobs()) ||
            !_same(await _read(id), authorization)) {
          return false;
        }
        final remaining = await _tree(trash),
            expected = authorization['manifest'] as Map<String, dynamic>;
        if (remaining.entries.any((e) => !_same(e.value, expected[e.key]))) {
          return false;
        }
        final native = _attempt(id);
        if (await _type('${native.path}.tmp') !=
            FileSystemEntityType.notFound) {
          return false;
        }
        if (await _type(native.path) != FileSystemEntityType.notFound) {
          if (!_same(await _native(id), authorization['nativeAttempt'])) {
            return false;
          }
          await native.delete();
        }
        for (final name in remaining.keys) {
          final file = File(p.join(trash.path, name));
          if (await _type(file.path) != FileSystemEntityType.file ||
              await fileSha256(file) != expected[name]['sha256']) {
            return false;
          }
          await file.delete();
        }
        if (!await trash.list(followLinks: false).isEmpty) return false;
        await trash.delete();
      }
      return await _type(_attempt(id).path) == FileSystemEntityType.notFound;
    } catch (_) {
      return false;
    }
  }

  /// Test-only interruption points; production adds no delay or alternate policy.
  Future<void> afterAuthorization(String attempt) async {}
  Future<void> afterQuarantine(String attempt) async {}

  Future<RetentionSweep> recover() => _exclusive(() async {
    var expired = 0, retained = 0;
    for (final entry in await _entries('input-retention')) {
      if (entry is! File || !entry.path.endsWith('.json')) {
        retained++;
        continue;
      }
      try {
        final id = p.basenameWithoutExtension(entry.path),
            value = await _read(p.basenameWithoutExtension(entry.path));
        if (value?['expired'] == true) {
          if (await _drain(id, value!)) {
            expired++;
          } else {
            retained++;
          }
        }
      } catch (_) {
        retained++;
      }
    }
    return RetentionSweep(expired, retained);
  });

  Future<RetentionSweep> sweep() => _exclusive(() async {
    var expired = 0, retained = 0;
    final jobs = await _jobs();
    for (final entry in await _entries('input-retention')) {
      if (entry is! File || !entry.path.endsWith('.json')) {
        retained++;
        continue;
      }
      try {
        final id = p.basenameWithoutExtension(entry.path);
        var value = (await _read(id))!;
        if (value['expired'] == true) {
          if (await _drain(id, value)) {
            expired++;
          } else {
            retained++;
          }
          continue;
        }
        var deadline = DateTime.parse(value['expiresAt'] as String);
        final path = 'inputs/import-$id/source.media';
        for (final job in jobs.where((job) => job.inputPath == path)) {
          final protection = job.createdAt.toUtc().add(lifetime);
          if (protection.isAfter(deadline)) deadline = protection;
        }
        if (deadline.isAfter(DateTime.parse(value['expiresAt'] as String))) {
          value = {...value, 'expiresAt': deadline.toIso8601String()};
          await _write(id, value);
        }
        if (clock().toUtc().isBefore(deadline) || await _protected(id, jobs)) {
          continue;
        }
        final input = await InputStore(root).read(id);
        if (input.sha256 != value['sha256'] || input.bytes != value['bytes']) {
          throw const FormatException('Input identity changed');
        }
        final manifest = await _tree(_input(id));
        if (manifest.length != 2) {
          throw const FormatException('Incomplete input');
        }
        final native = await _native(id);
        if (native['kind'] != input.kind.name) {
          throw const FormatException('Import kind changed');
        }
        // Re-read ownership immediately before committing expiry.
        if (isBusy() || await _protected(id, await _jobs())) continue;
        value = {
          ...value,
          'expired': true,
          'authorizedAt': clock().toUtc().toIso8601String(),
          'quarantined': false,
          'manifest': manifest,
          'nativeAttempt': native,
        };
        await _write(id, value);
        await afterAuthorization(id);
        if (await _drain(id, value)) {
          expired++;
        } else {
          retained++;
        }
      } catch (_) {
        retained++;
      }
    }
    return RetentionSweep(expired, retained);
  });
}

String inputRetentionMessage(InputRetentionStatus status) {
  if (status.expired) {
    return 'The staged input has expired. Select the original file again from Library to start a new job. Completed results and external copies are unchanged.';
  }
  final local = status.expiresAt.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  final date =
      '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  return 'This input copy is eligible for cleanup after $date (local time). Restarting may then require selecting the original again. Active selections and uncertain saves stay protected.';
}
