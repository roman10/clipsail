import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'queue_record.dart';

/// One committed queue. Unpublished temporary files never become authority.
class QueueStore {
  QueueStore(this.root);
  final Directory root;
  Future<void> _writes = Future.value();
  File get _file => File('${root.path}/queue.json');
  Future<void> _checkRoot() async {
    final path = p.normalize(root.absolute.path);
    var current = p.rootPrefix(path);
    for (final component in p.split(path).skip(1)) {
      current = p.join(current, component);
      final type = await FileSystemEntity.type(current, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.directory) {
        throw const FormatException('Unsafe queue directory');
      }
    }
    await root.create(recursive: true);
  }

  Future<QueueRecord?> load() async {
    await _checkRoot();
    final type = await FileSystemEntity.type(_file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file || await _file.length() > 65536) {
      throw const FormatException('Unsafe queue record');
    }
    return QueueRecord.fromJson(
      jsonDecode(await _file.readAsString()) as Map<String, dynamic>,
    );
  }

  Future<void> save(QueueRecord next, {required int? expectedRevision}) {
    final work = _writes.then((_) async {
      QueueRecord.fromJson(next.toJson());
      final previous = await load();
      if (previous?.revision != expectedRevision ||
          next.revision !=
              (expectedRevision == null ? 0 : expectedRevision + 1)) {
        throw StateError('Stale queue revision');
      }
      final temporary = await root.createTemp('pending-queue-');
      try {
        final file = File('${temporary.path}/queue.json');
        await file.writeAsString(jsonEncode(next.toJson()), flush: true);
        await file.rename(_file.path);
      } finally {
        if (await temporary.exists()) await temporary.delete(recursive: true);
      }
    });
    _writes = work.catchError((Object _) {});
    return work;
  }

  /// Removes only the committed queue record, after the same revision check as
  /// a save. Jobs, results, inputs and export journals live elsewhere.
  Future<void> clear({required int expectedRevision}) {
    final work = _writes.then((_) async {
      final previous = await load();
      if (previous == null) return;
      if (previous.revision != expectedRevision) {
        throw StateError('Stale queue revision');
      }
      await _file.delete();
    });
    _writes = work.catchError((Object _) {});
    return work;
  }
}
