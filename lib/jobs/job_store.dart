import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../diagnostics/startup_timing.dart';
import '../media/media_engine.dart';
import '../media/result_artifact.dart';
import 'job_record.dart';
import 'compression_preset.dart';
import 'result_deletion_store.dart';

class JobStore {
  JobStore(this.root);
  final Directory root;
  final warnings = <String>[];
  Directory get recordsDirectory => Directory(p.join(root.path, 'jobs'));
  Directory outputDirectory(String id) =>
      Directory(p.join(root.path, 'results', _id(id)));

  /// Product target attempts have separate durable run namespaces. Old strict
  /// lab jobs and ordinary conversions keep their original artifact layout.
  Directory runOutputDirectory(JobRecord record) =>
      record.request.videoSettings?.retainOversized == true
      ? Directory(
          p.join(outputDirectory(record.id).path, 'run-${record.runCount}'),
        )
      : outputDirectory(record.id);

  List<Directory> _artifactDirectories(JobRecord record) {
    final base = outputDirectory(record.id),
        current = runOutputDirectory(record);
    return [base, if (current.path != base.path) current];
  }

  static String _id(String id) {
    if (!RegExp(r'^[a-z0-9-]{8,100}$').hasMatch(id)) {
      throw const FormatException('Invalid job identifier');
    }
    return id;
  }

  String relative(String path) {
    final normalized = p.normalize(p.absolute(path));
    final base = p.normalize(p.absolute(root.path));
    if (!p.isWithin(base, normalized)) {
      throw const FormatException('Path outside application workspace');
    }
    return p.relative(normalized, from: base);
  }

  /// Persisted paths are private references, never routine diagnostic fields.
  File file(String relativePath) {
    if (p.isAbsolute(relativePath)) {
      throw const FormatException('Expected relative application path');
    }
    final resolved = p.normalize(p.join(root.path, relativePath));
    relative(resolved);
    return File(resolved);
  }

  Future<void> initialize() async {
    await root.create(recursive: true);
    await _owned(recordsDirectory.path);
    await recordsDirectory.create(recursive: true);
  }

  Future<void> _owned(String path) async {
    final components = p.split(relative(path));
    var current = root.path;
    for (final component in components) {
      current = p.join(current, component);
      if (await FileSystemEntity.type(current, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const FormatException('Linked workspace paths are not supported');
      }
    }
  }

  Future<JobRecord> create(
    File input,
    JobRequest request, {
    CompressionPreset? compressionPreset,
    JobSnapshots? snapshots,
  }) async {
    if (snapshots != null) JobSnapshots.fromJson(snapshots.toJson());
    await initialize();
    final inputPath = relative(input.path);
    await _owned(input.path);
    if (await FileSystemEntity.type(input.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FileSystemException('Staged input unavailable');
    }
    final random = Random.secure();
    final id =
        '${DateTime.now().microsecondsSinceEpoch}-${List.generate(8, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
    final now = DateTime.now().toUtc();
    final record = JobRecord(
      id: id,
      createdAt: now,
      updatedAt: now,
      request: request,
      compressionPreset: compressionPreset,
      snapshots: snapshots,
      inputPath: inputPath,
      sourceBytes: await input.length(),
      sourceSha256: await fileSha256(input),
    );
    await save(record);
    return record;
  }

  File _recordFile(String id) =>
      File(p.join(recordsDirectory.path, '${_id(id)}.json'));
  Future<JobRecord> load(String id) async {
    final source = _recordFile(id);
    await _owned(source.path);
    if (await source.length() > 65536) {
      throw const FormatException('Job record exceeds metadata budget');
    }
    return JobRecord.fromJson(
      jsonDecode(await source.readAsString()) as Map<String, dynamic>,
    );
  }

  Future<void> save(JobRecord record) async {
    JobRequest.fromJson(record.request.toJson());
    if (record.snapshots != null) {
      JobSnapshots.fromJson(record.snapshots!.toJson());
    }
    final destination = _recordFile(record.id);
    await _owned(destination.path);
    await _owned('${destination.path}.tmp');
    if (await destination.exists()) {
      final previous = await load(record.id);
      if (record.revision != previous.revision + 1 ||
          jsonEncode(record.snapshots?.toJson()) !=
              jsonEncode(previous.snapshots?.toJson()) ||
          jsonEncode(record.request.toJson()) !=
              jsonEncode(previous.request.toJson()) ||
          record.inputPath != previous.inputPath ||
          record.sourceSha256 != previous.sourceSha256 ||
          record.sourceBytes != previous.sourceBytes) {
        throw StateError('Stale revision or changed immutable request');
      }
    } else if (record.revision != 0) {
      throw StateError('Missing previous job revision');
    }
    final temporary = File('${destination.path}.tmp');
    try {
      await temporary.writeAsString(jsonEncode(record.toJson()), flush: true);
      await temporary.rename(destination.path);
    } catch (_) {
      // Unpublished metadata cannot authorize work. Preserve the previous
      // revision and original error; cleanup is retried during idle recovery.
      try {
        if (await FileSystemEntity.type(temporary.path, followLinks: false) ==
            FileSystemEntityType.file) {
          await temporary.delete();
        }
      } catch (_) {
        /* Retain remaining private material for recovery. */
      }
      rethrow;
    }
  }

  Future<List<JobRecord>> recover() async {
    await initialize();
    warnings.clear();
    final records = <JobRecord>[];
    // A request must be committed before processing starts. A lost temporary
    // revision never wins over a committed record or result receipt.
    await for (final entry in recordsDirectory.list(followLinks: false)) {
      if (!RegExp(r'^[a-z0-9-]{8,100}\.json\.tmp$')
          .hasMatch(p.basename(entry.path))) {
        continue;
      }
      try {
        await _owned(entry.path);
        if (await FileSystemEntity.type(entry.path, followLinks: false) !=
            FileSystemEntityType.file) {
          throw const FormatException('Unrecognized temporary metadata');
        }
        await File(entry.path).delete();
      } catch (_) {
        warnings.add(
          'Unpublished job metadata could not be cleared. Its files were retained.',
        );
      }
    }
    await for (final entity in recordsDirectory.list()) {
      if (entity is! File || p.extension(entity.path) != '.json') continue;
      try {
        final id = p.basenameWithoutExtension(entity.path);
        final record = await load(id);
        if (record.id != id) {
          throw const FormatException('Job identity mismatch');
        }
        file(record.inputPath);
        if (record.resultPath != null) file(record.resultPath!);
        records.add(await recoverRecord(record));
      } catch (_) {
        // Preserve unreadable records and outputs for explicit repair/export.
        warnings.add(
          'A saved job could not be recovered. Its files were retained.',
        );
      }
    }
    records.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return records;
  }

  /// Optional cancellation-aware verification preserves the default hash path.
  /// [check] also runs after caught invalid receipts so cancellation propagates.
  Future<ResultArtifact?> artifact(
    JobRecord record, {
    Future<String> Function(File)? hashFile,
    void Function()? check,
  }) async =>
      record.state == JobState.deleted ||
          await deletions.read(record.id) != null
      ? null
      : _findArtifact(
          record,
          ArtifactDisposition.completed,
          hashFile: hashFile,
          check: check,
        );
  Future<ResultArtifact?> oversizedArtifact(JobRecord record) async =>
      record.state == JobState.deleted ||
          await deletions.read(record.id) != null
      ? null
      : _findArtifact(record, ArtifactDisposition.oversized);

  Future<ResultArtifact?> _findArtifact(
    JobRecord record,
    ArtifactDisposition disposition, {
    Future<String> Function(File)? hashFile,
    void Function()? check,
  }) async {
    final valid = <ResultArtifact>[];
    final directories = disposition == ArtifactDisposition.oversized
        ? [runOutputDirectory(record)]
        : _artifactDirectories(record);
    if (disposition == ArtifactDisposition.oversized &&
        record.request.videoSettings?.retainOversized != true) {
      return null;
    }
    for (final output in directories) {
      check?.call();
      await _owned(output.path);
      if (!await output.exists()) continue;
      await for (final entry in output.list(followLinks: false)) {
        check?.call();
        if (entry is! Directory ||
            !p.basename(entry.path).startsWith('result-')) {
          continue;
        }
        try {
          final receipt = await ResultArtifact.read(
            entry,
            disposition: disposition,
            hashFile: hashFile,
          );
          startupTiming.verified(StartupStage.jobs, receipt.result.bytes);
          check?.call();
          if (receipt.sourceSha256 == record.sourceSha256 &&
              receipt.sourceBytes == record.sourceBytes &&
              jsonEncode(receipt.request) ==
                  jsonEncode(record.request.toJson())) {
            valid.add(receipt);
          }
        } catch (_) {
          check?.call();
          /* Invalid receipts cannot establish completion or an alternative. */
        }
      }
    }
    check?.call();
    if (valid.length > 1) {
      throw StateError('Ambiguous result artifacts require explicit recovery');
    }
    return valid.firstOrNull;
  }

  ResultDeletionStore get deletions => ResultDeletionStore(root);

  Future<JobRecord> recoverRecord(JobRecord record) async {
    if (await deletions.read(record.id) case final authorization?) {
      final before = authorization.record;
      final sameOriginal =
          jsonEncode(before.toJson()) == jsonEncode(record.toJson());
      Map<String, Object?> retainedFacts(JobRecord value) => value.toJson()
        ..removeWhere(
          (key, _) => {
            'state',
            'revision',
            'updatedAt',
            'historyRemoved',
            'resultDeletionPending',
            'resultPath',
            'resultSha256',
            'resultBytes',
            'oversizedPath',
            'oversizedBytes',
            'error',
          }.contains(key),
        );
      final sameDeleted =
          record.state == JobState.deleted &&
          record.revision >= before.revision &&
          record.error == null &&
          record.resultPath == null &&
          record.resultSha256 == null &&
          record.oversizedPath == null &&
          record.resultBytes == (before.resultBytes ?? before.oversizedBytes) &&
          jsonEncode(retainedFacts(record)) ==
              jsonEncode(retainedFacts(before));
      if (!sameOriginal && !sameDeleted) {
        throw StateError('Deletion cannot overwrite a changed durable record');
      }
      final pending = !await deletions.drain(authorization);
      if (pending) {
        warnings.add(
          'An explicitly deleted result still has private cleanup pending. Its remaining files were retained.',
        );
      }
      if (record.state == JobState.deleted &&
          record.resultDeletionPending == pending) {
        return record;
      }
      final next = record.update(
        state: JobState.deleted,
        clearResultReference: true,
        clearOversized: true,
        clearError: true,
        resultDeletionPending: pending,
        resultBytes: record.resultBytes ?? record.oversizedBytes,
      );
      return _persistRecovery(record, next);
    }
    if (record.state == JobState.deleted) {
      // A missing/corrupt authorization never permits a new deletion or result
      // resurrection. Preserve bytes for explicit storage review.
      warnings.add(
        'A deleted result has no readable deletion authorization. Its remaining files were retained.',
      );
      return record;
    }
    final receipt = await artifact(record);
    var next = record;
    if (receipt != null) {
      final result = receipt.result;
      if (record.state != JobState.completed ||
          record.resultSha256 != receipt.resultSha256 ||
          record.resultPath != relative(result.file.path)) {
        next = completed(record, receipt);
      }
    } else if (await oversizedArtifact(record) case final candidate?) {
      final path = relative(candidate.result.file.path);
      if (record.state != JobState.failed ||
          record.error != MediaError.targetUnreachable ||
          record.oversizedPath != path ||
          record.oversizedBytes != candidate.result.bytes ||
          record.encodeAttempts != candidate.result.attempts) {
        next = record.update(
          state: JobState.failed,
          error: MediaError.targetUnreachable,
          oversizedPath: path,
          oversizedBytes: candidate.result.bytes,
          encodeAttempts: candidate.result.attempts,
        );
      }
    } else if (record.oversizedPath != null) {
      next = record.update(
        clearOversized: true,
        state: JobState.failed,
        error: MediaError.validationFailed,
      );
    } else if (record.isActive || record.state == JobState.completed) {
      next = record.update(
        state: record.isActive ? JobState.interrupted : JobState.failed,
        error: record.isActive ? null : MediaError.validationFailed,
        clearError: record.isActive,
      );
    }
    if ([
      ExportState.choosing,
      ExportState.writing,
    ].contains(next.exportState)) {
      // The external write may have succeeded before process death. Never retry
      // automatically: preserve its attempt reference and ask the user to check.
      next = next.update(exportState: ExportState.interrupted);
    }
    // Reclaim unpublished output before allocating recovery metadata. On a
    // full volume the partial copy may be the only space we can safely free.
    for (final output in _artifactDirectories(record)) {
      await _owned(output.path);
      if (!await output.exists()) continue;
      await for (final entry in output.list(followLinks: false)) {
        if (entry is Directory &&
            p.basename(entry.path).startsWith('pending-')) {
          await entry.delete(recursive: true);
        }
      }
    }
    if (identical(next, record)) return record;
    // Multiple derived recovery changes form one durable revision.
    return _persistRecovery(
      record,
      JobRecord.fromJson(next.toJson()..['revision'] = record.revision + 1),
    );
  }

  Future<JobRecord> _persistRecovery(JobRecord record, JobRecord next) async {
    try {
      await save(next);
      return next;
    } on FileSystemException {
      final durable = await load(record.id);
      if (jsonEncode(durable.toJson()) == jsonEncode(next.toJson())) {
        return next;
      }
      if (jsonEncode(durable.toJson()) != jsonEncode(record.toJson())) rethrow;
      warnings.add(
        'A saved job recovery update could not be stored. Its private files were retained.',
      );
      return JobRecord.fromJson(next.toJson()..['revision'] = record.revision);
    }
  }

  JobRecord completed(JobRecord record, ResultArtifact receipt) =>
      record.update(
        state: JobState.completed,
        clearOversized: true,
        clearError: true,
        resultPath: relative(receipt.result.file.path),
        resultBytes: receipt.result.bytes,
        resultSha256: receipt.resultSha256,
        actual: receipt.result.media,
        encodeAttempts: receipt.result.attempts,
        encoder: receipt.result.encoder,
        elapsedMs: receipt.result.elapsed.inMilliseconds,
      );
}
