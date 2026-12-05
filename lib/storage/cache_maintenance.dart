import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../inputs/input_store.dart';
import '../jobs/job_record.dart';
import '../jobs/job_store.dart';

class CacheCandidate {
  const CacheCandidate(this.path, this.bytes, this.fingerprint, this.label);
  final String path, fingerprint, label;
  final int bytes;
}

class CacheInventory {
  const CacheInventory(
    this.bytes,
    this.candidates,
    this.warnings, {
    this.categories = const {},
  });
  final int bytes;
  final List<CacheCandidate> candidates;
  final List<String> warnings;
  final Map<String, int> categories;
  int get reclaimableBytes => candidates.fold(0, (n, c) => n + c.bytes);
}

class CacheCleanupResult {
  const CacheCleanupResult(this.removed, this.bytes, this.skipped);
  final int removed, bytes, skipped;
}

/// Private-cache maintenance only. No provider methods, result eviction, quota
/// eviction, or journal removal. Call while the application operation owner is
/// idle and lease every selected input, even if it has no saved job yet.
class CacheMaintenance {
  CacheMaintenance(
    this.root, {
    required this.isBusy,
    required this.selectedInputs,
  });
  final Directory root;
  final bool Function() isBusy;
  final Iterable<String> Function() selectedInputs;
  bool _running = false;
  static final _id = RegExp(r'^[a-zA-Z0-9-]{8,120}$');
  static final _generated = RegExp(r'^(?:video|tone)-[a-zA-Z0-9_-]+$');
  // Dart Directory.createTemp uses a six-character suffix, unlike persisted
  // operation identifiers. Keep these two naming contracts separate.
  static final _pendingConversion = RegExp(r'^pending-[a-zA-Z0-9_-]{6,120}$');
  Directory get trash => Directory(p.join(root.path, 'maintenance-trash'));

  Future<T> _exclusive<T>(Future<T> Function() operation) async {
    if (_running || isBusy()) throw StateError('Storage maintenance is busy');
    _running = true;
    try {
      await _regular(root.path, FileSystemEntityType.directory);
      return await operation();
    } finally {
      _running = false;
    }
  }

  Future<void> _owned(String path) async {
    var current = root.path;
    for (final part in p.split(_relative(path))) {
      current = p.join(current, part);
      if (await FileSystemEntity.type(current, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const FormatException('Linked private storage retained');
      }
    }
  }

  Future<void> _regular(String path, FileSystemEntityType type) async {
    if (p.normalize(p.absolute(path)) != p.normalize(p.absolute(root.path))) {
      await _owned(path);
    }
    if (await FileSystemEntity.type(path, followLinks: false) != type) {
      throw const FormatException('Unrecognized private storage');
    }
  }

  String _relative(String value) {
    final absolute = p.normalize(p.absolute(value));
    final base = p.normalize(p.absolute(root.path));
    if (!p.isWithin(base, absolute)) {
      throw const FormatException('Reference outside private storage');
    }
    return p.relative(absolute, from: base);
  }

  Future<List<FileSystemEntity>> _entries(String relative) async {
    final dir = Directory(p.join(root.path, relative));
    final type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return [];
    await _regular(dir.path, FileSystemEntityType.directory);
    return dir.list(followLinks: false).toList();
  }

  /// The digest includes structure and full contents, never follows links, and
  /// never treats a corrupt/changed tree as safe to remove.
  Future<({int bytes, String hash})> _tree(Directory directory) async {
    await _regular(directory.path, FileSystemEntityType.directory);
    final nodes = await directory
        .list(recursive: true, followLinks: false)
        .toList();
    nodes.sort((a, b) => a.path.compareTo(b.path));
    var bytes = 0;
    final facts = <Object>[];
    for (final node in nodes) {
      final type = await FileSystemEntity.type(node.path, followLinks: false);
      final name = p.relative(node.path, from: directory.path);
      if (type == FileSystemEntityType.directory) {
        facts.add(['directory', name]);
      } else if (type == FileSystemEntityType.file) {
        final file = File(node.path);
        final size = await file.length();
        final hash = (await sha256.bind(file.openRead()).first).toString();
        if (await file.length() != size) {
          throw const FormatException('Cache changed');
        }
        bytes += size;
        facts.add(['file', name, size, hash]);
      } else {
        throw const FormatException('Linked or changing cache retained');
      }
    }
    return (
      bytes: bytes,
      hash: sha256.convert(utf8.encode(jsonEncode(facts))).toString(),
    );
  }

  Future<Map<String, dynamic>> _json(File file, int budget) async {
    await _regular(file.path, FileSystemEntityType.file);
    if (await file.length() > budget) {
      throw const FormatException('Metadata exceeds budget');
    }
    return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  }

  bool _intersects(String a, String b) =>
      a == b || p.isWithin(a, b) || p.isWithin(b, a);

  Future<Set<String>> _references() async {
    final references = <String>{};
    for (final selected in selectedInputs()) {
      references.add(_relative(selected));
    }
    final store = JobStore(root);
    for (final entry in await _entries('jobs')) {
      if (entry is! File || p.extension(entry.path) != '.json') {
        throw const FormatException('Uncommitted or unreadable job');
      }
      final id = p.basenameWithoutExtension(entry.path);
      final record = await store.load(id);
      if (record.id != id) throw const FormatException('Job identity mismatch');
      for (final ref in [
        record.inputPath,
        if (record.resultPath != null) record.resultPath!,
      ]) {
        final normalized = _relative(store.file(ref).path);
        if (normalized != ref) {
          throw const FormatException('Noncanonical job reference');
        }
        references.add(normalized);
      }
      if (record.isActive ||
          [
            ExportState.choosing,
            ExportState.writing,
          ].contains(record.exportState)) {
        throw const FormatException('Active work retained');
      }
    }
    return references;
  }

  Future<CacheInventory> inventory() => _exclusive(_inventory);
  Future<CacheInventory> _inventory({
    Set<String>? only,
    bool measure = true,
  }) async {
    final warnings = <String>[];
    var references = <String>{};
    var referencesKnown = true;
    try {
      references = await _references();
    } catch (_) {
      referencesKnown = false;
      warnings.add(
        'Some job or selection references could not be checked. Temporary copies were retained.',
      );
    }
    final candidates = <CacheCandidate>[];
    var total = 0;
    final categories = <String, int>{};
    // Count managed bytes without following any links. A damaged tree does not
    // prevent reporting the other categories, but its size is explicitly partial.
    if (measure) {
      for (final name in [
        'inputs',
        'results',
        'diagnostics',
        'result-thumbnails-v1',
        'jobs',
        'input-attempts',
        'export-journal',
        'maintenance-trash',
        'result-deletions',
        'result-deletion-trash',
        'input-retention',
        'input-retention-trash',
      ]) {
        final dir = Directory(p.join(root.path, name));
        if (await FileSystemEntity.type(dir.path, followLinks: false) ==
            FileSystemEntityType.notFound) {
          continue;
        }
        final category = switch (name) {
          'inputs' => 'Staged inputs',
          'results' => 'Results and conversion work',
          'diagnostics' => 'Support reports',
          'result-thumbnails-v1' => 'Library previews',
          'maintenance-trash' ||
          'result-deletion-trash' ||
          'input-retention-trash' => 'Cleanup in progress',
          _ => 'Job records and recovery data',
        };
        try {
          await _regular(dir.path, FileSystemEntityType.directory);
          await for (final node in dir.list(
            recursive: true,
            followLinks: false,
          )) {
            if (node is File) {
              await _regular(node.path, FileSystemEntityType.file);
              final bytes = await node.length();
              total += bytes;
              categories.update(
                category,
                (value) => value + bytes,
                ifAbsent: () => bytes,
              );
            } else if (node is! Directory) {
              throw const FormatException('Linked storage retained');
            }
          }
        } catch (_) {
          warnings.add(
            'Some managed storage could not be measured safely. The usage total is partial.',
          );
        }
      }
    }
    Future<void> add(Directory directory, String label) async {
      if (!referencesKnown) return;
      try {
        final relative = _relative(directory.path);
        if (only != null && !only.contains(relative)) return;
        if (references.any((ref) => _intersects(ref, relative))) return;
        final snapshot = await _tree(directory);
        candidates.add(
          CacheCandidate(relative, snapshot.bytes, snapshot.hash, label),
        );
      } catch (_) {
        warnings.add('An unrecognized or damaged temporary copy was retained.');
      }
    }

    if (referencesKnown) {
      for (final entry in await _safeEntries('inputs', warnings)) {
        if (entry is! Directory) continue;
        final name = p.basename(entry.path);
        final relative = _relative(entry.path);
        if (only != null && !only.contains(relative) ||
            references.any((ref) => _intersects(ref, relative))) {
          continue;
        }
        if (_generated.hasMatch(name)) {
          await add(entry, 'Unused generated input');
        } else if (name.startsWith('import-') &&
            _id.hasMatch(name.substring(7))) {
          try {
            final attempt = name.substring(7);
            final input = await InputStore(root).read(attempt);
            await _inputRecord(attempt, input.kind.name);
            await add(entry, 'Unused imported copy');
          } catch (_) {
            warnings.add(
              'An imported copy with incomplete metadata was retained.',
            );
          }
        }
      }
      // JobStore already removes abandoned conversion pending directories on
      // startup. Explicit cleanup can also collect them while the lab is idle.
      for (final job in await _safeEntries('results', warnings)) {
        if (job is! Directory || !_id.hasMatch(p.basename(job.path))) continue;
        for (final entry in await _safeEntries(_relative(job.path), warnings)) {
          if (entry is Directory &&
              _pendingConversion.hasMatch(p.basename(entry.path))) {
            await add(entry, 'Abandoned conversion work');
          }
        }
      }
    }
    for (final entry in await _safeEntries('diagnostics', warnings)) {
      if (entry is Directory &&
          p.basename(entry.path).startsWith('pending-') &&
          _id.hasMatch(p.basename(entry.path).substring(8))) {
        await add(entry, 'Unpublished diagnostic work');
      }
    }
    candidates.sort((a, b) => a.path.compareTo(b.path));
    return CacheInventory(
      total,
      List.unmodifiable(candidates),
      List.unmodifiable(warnings.toSet()),
      categories: Map.unmodifiable(categories),
    );
  }

  Future<List<FileSystemEntity>> _safeEntries(
    String name,
    List<String> warnings,
  ) async {
    try {
      return await _entries(name);
    } catch (_) {
      warnings.add('An unrecognized storage directory was retained.');
      return [];
    }
  }

  Future<void> _inputRecord(String attempt, String kind) async {
    final value = await _json(
      File(p.join(root.path, 'input-attempts', '$attempt.json')),
      4096,
    );
    if (value['schemaVersion'] != 1 ||
        value['attempt'] != attempt ||
        value['kind'] != kind ||
        value['phase'] != 'staged') {
      throw const FormatException('Input attempt is not terminal');
    }
    // A pending native metadata write means this import is not idle.
    if (await FileSystemEntity.type(
          p.join(root.path, 'input-attempts', '$attempt.json.tmp'),
          followLinks: false,
        ) !=
        FileSystemEntityType.notFound) {
      throw const FormatException('Input metadata is changing');
    }
  }

  /// Revalidate current references and full bytes before committing each user's
  /// reviewed selection to deletion. Newly eligible entries are never added.
  Future<bool> _oldTemporary(CacheCandidate candidate, DateTime cutoff) async {
    if (!candidate.path.startsWith('results/') &&
        !candidate.path.startsWith('diagnostics/')) {
      return false;
    }
    try {
      final directory = Directory(p.join(root.path, candidate.path));
      await _regular(directory.path, FileSystemEntityType.directory);
      if ((await directory.stat()).modified.isAfter(cutoff)) return false;
      await for (final entry in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        final type = await FileSystemEntity.type(
          entry.path,
          followLinks: false,
        );
        if (!{
              FileSystemEntityType.file,
              FileSystemEntityType.directory,
            }.contains(type) ||
            (await entry.stat()).modified.isAfter(cutoff)) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<CacheCleanupResult> expireTemporary(DateTime now) async {
    final cutoff = now.toUtc().subtract(const Duration(hours: 24));
    final reviewed = <CacheCandidate>[];
    for (final candidate in (await inventory()).candidates) {
      if (await _oldTemporary(candidate, cutoff)) reviewed.add(candidate);
    }
    return clean(reviewed, temporaryCutoff: cutoff);
  }

  Future<CacheCleanupResult> clean(
    List<CacheCandidate> reviewed, {
    DateTime? temporaryCutoff,
  }) => _exclusive(() async {
    var removed = 0, bytes = 0, skipped = 0;
    await trash.create();
    await _regular(trash.path, FileSystemEntityType.directory);
    for (final candidate in reviewed) {
      if (isBusy()) throw StateError('Storage maintenance is busy');
      if (temporaryCutoff != null &&
          !await _oldTemporary(candidate, temporaryCutoff)) {
        skipped++;
        continue;
      }
      final current = (await _inventory(
        only: {candidate.path},
        measure: false,
      )).candidates.where((c) => c.path == candidate.path).firstOrNull;
      if (current == null ||
          current.fingerprint != candidate.fingerprint ||
          current.bytes != candidate.bytes) {
        skipped++;
        continue;
      }
      if (isBusy()) throw StateError('Storage maintenance is busy');
      if (selectedInputs().any(
        (path) => _intersects(_relative(path), candidate.path),
      )) {
        skipped++;
        continue;
      }
      final token = base64Url
          .encode(utf8.encode(candidate.path))
          .replaceAll('=', '');
      final destination = Directory(p.join(trash.path, token));
      if (await FileSystemEntity.type(destination.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        skipped++;
        continue;
      }
      await Directory(p.join(root.path, candidate.path))
          .rename(destination.path);
      await afterQuarantine(candidate.path);
      if (await _drain(destination)) {
        removed++;
        bytes += candidate.bytes;
      } else {
        skipped++;
      }
    }
    return CacheCleanupResult(removed, bytes, skipped);
  });

  /// Injection point for real-filesystem interruption tests. Production has no
  /// hold, delay or alternate cleanup behavior.
  Future<void> afterQuarantine(String relative) async {}

  /// Completes only previously committed private deletions. Run before native
  /// input/job recovery. Original/provider files and export journals are untouched.
  Future<int> recoverTrash() => _exclusive(() async {
    var retained = 0;
    for (final entry in await _entries('maintenance-trash')) {
      if (entry is! Directory || !await _drain(entry)) retained++;
    }
    return retained;
  });

  Future<bool> _drain(Directory directory) async {
    try {
      final token = p.basename(directory.path);
      final relative = utf8.decode(
        base64Url.decode(base64Url.normalize(token)),
      );
      if (base64Url.encode(utf8.encode(relative)).replaceAll('=', '') !=
          token) {
        return false;
      }
      final parts = p.split(relative);
      final input = parts.length == 2 && parts[0] == 'inputs';
      final imported =
          input &&
          parts[1].startsWith('import-') &&
          _id.hasMatch(parts[1].substring(7));
      final generated = input && _generated.hasMatch(parts[1]);
      final diagnostic =
          parts.length == 2 &&
          parts[0] == 'diagnostics' &&
          parts[1].startsWith('pending-') &&
          _id.hasMatch(parts[1].substring(8));
      final pending =
          parts.length == 3 &&
          parts[0] == 'results' &&
          _id.hasMatch(parts[1]) &&
          _pendingConversion.hasMatch(parts[2]);
      if (!imported && !generated && !diagnostic && !pending) return false;
      if (await FileSystemEntity.type(
            p.join(root.path, relative),
            followLinks: false,
          ) !=
          FileSystemEntityType.notFound) {
        return false;
      }
      if (input || pending) {
        final references = await _references();
        if (references.any((ref) => _intersects(ref, relative))) return false;
      }
      await _tree(directory); // Reject links before recursive deletion.
      if (imported) {
        final attempt = parts[1].substring(7);
        final record = File(
          p.join(root.path, 'input-attempts', '$attempt.json'),
        );
        await _owned(record.path);
        if (await FileSystemEntity.type(
              '${record.path}.tmp',
              followLinks: false,
            ) !=
            FileSystemEntityType.notFound) {
          return false;
        }
        // The record may already have been removed before interruption. It is
        // metadata for this verified private import, never a provider reference.
        if (await FileSystemEntity.type(record.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          final receipt = await _json(
            File(p.join(directory.path, 'input.json')),
            4096,
          );
          if (receipt['schemaVersion'] != 1 ||
              receipt['attempt'] != attempt ||
              receipt['file'] != 'source.media' ||
              !['files', 'photos'].contains(receipt['kind'])) {
            return false;
          }
          await _inputRecord(attempt, receipt['kind'] as String);
          await record.delete();
        }
      }
      await directory.delete(recursive: true);
      return true;
    } catch (_) {
      return false;
    }
  }
}
