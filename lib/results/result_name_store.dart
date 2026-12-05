import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../platform/export_name.dart';

/// A user-facing name bound to one verified artifact. Renaming never moves a
/// receipt-backed file, changes an original, or changes an external saved copy.
class ResultName {
  const ResultName({
    required this.jobId,
    required this.resultSha256,
    required this.name,
    required this.extension,
    required this.revision,
  });
  final String jobId, resultSha256, name, extension;
  final int revision;
  Map<String, Object?> toJson() => {
    'schemaVersion': 1,
    'jobId': jobId,
    'resultSha256': resultSha256,
    'name': name,
    'extension': extension,
    'revision': revision,
  };
  factory ResultName.fromJson(Map<String, dynamic> json) {
    const keys = {
      'schemaVersion',
      'jobId',
      'resultSha256',
      'name',
      'extension',
      'revision',
    };
    if (json.keys.toSet().difference(keys).isNotEmpty ||
        !keys.every(json.containsKey) ||
        json['schemaVersion'] != 1 ||
        json['jobId'] is! String ||
        json['resultSha256'] is! String ||
        json['name'] is! String ||
        json['extension'] is! String ||
        json['revision'] is! int ||
        (json['revision'] as int) < 1) {
      throw const FormatException('Invalid result name record');
    }
    ResultNameStore.validateIdentity(
      json['jobId'] as String,
      json['resultSha256'] as String,
    );
    final name = json['name'] as String,
        extension = json['extension'] as String;
    if (ExportName.normalize(name, extension) != name) {
      throw const FormatException('Result name is not normalized');
    }
    return ResultName(
      jobId: json['jobId'] as String,
      resultSha256: json['resultSha256'] as String,
      name: name,
      extension: extension,
      revision: json['revision'] as int,
    );
  }
}

class ResultNameStore {
  ResultNameStore(this.privateRoot);
  final Directory privateRoot;
  int _generation = 0;
  int get generation => _generation;
  static final _mutations = <String, Future<void>>{};
  Directory get directory => Directory('${privateRoot.path}/result-names');
  static void validateIdentity(String id, String sha) {
    if (!RegExp(r'^[A-Za-z0-9_-]{8,120}$').hasMatch(id) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha)) {
      throw const FormatException('Invalid result identity');
    }
  }

  Future<void> _checkDirectory({bool create = false}) async {
    if (await FileSystemEntity.type(privateRoot.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FileSystemException('Private workspace unavailable');
    }
    var kind = await FileSystemEntity.type(directory.path, followLinks: false);
    if (kind == FileSystemEntityType.notFound && create) {
      await directory.create();
      kind = await FileSystemEntity.type(directory.path, followLinks: false);
    }
    if (kind != FileSystemEntityType.notFound &&
        kind != FileSystemEntityType.directory) {
      throw const FileSystemException('Unexpected result-name directory');
    }
  }

  Future<ResultName?> _read(String id) async {
    await _checkDirectory();
    final file = File('${directory.path}/$id.json');
    final kind = await FileSystemEntity.type(file.path, followLinks: false);
    if (kind == FileSystemEntityType.notFound) return null;
    if (kind != FileSystemEntityType.file || await file.length() > 8192) {
      throw const FormatException('Unexpected result-name record');
    }
    final record = ResultName.fromJson(
      jsonDecode(await file.readAsString()) as Map<String, dynamic>,
    );
    if (record.jobId != id) {
      throw const FormatException('Result-name identity mismatch');
    }
    return record;
  }

  Future<ResultName?> read(String id, String resultSha256) async {
    validateIdentity(id, resultSha256);
    final record = await _read(id);
    // A retry can publish another artifact for the same job. An old alias must
    // not silently name those different bytes.
    return record?.resultSha256 == resultSha256 ? record : null;
  }

  Future<int?> revisionFor(String id) async {
    validateIdentity(id, List.filled(64, '0').join());
    return (await _read(id))?.revision;
  }

  Future<T> _exclusive<T>(Future<T> Function() action) async {
    final key = directory.absolute.path;
    final previous = _mutations[key] ?? Future<void>.value();
    final result = previous.then((_) => action());
    final tail = result.then<void>((_) {}, onError: (Object _) {});
    _mutations[key] = tail;
    try {
      return await result;
    } finally {
      if (identical(_mutations[key], tail)) _mutations.remove(key);
    }
  }

  /// Caller verifies the current completed artifact under its application lease
  /// and shows this exact normalized name before committing the user action.
  Future<ResultName> rename({
    required String jobId,
    required String resultSha256,
    required String reviewedName,
    required String extension,
    required int? expectedRevision,
  }) => _exclusive(() async {
    validateIdentity(jobId, resultSha256);
    if (ExportName.normalize(reviewedName, extension) != reviewedName) {
      throw const FormatException('Review the normalized name before saving');
    }
    await _checkDirectory(create: true);
    final old = await _read(jobId);
    if (old?.revision != expectedRevision) {
      throw StateError('Result name changed; review again');
    }
    final record = ResultName(
      jobId: jobId,
      resultSha256: resultSha256,
      name: reviewedName,
      extension: extension,
      revision: (old?.revision ?? 0) + 1,
    );
    final temporary = File(
      '${directory.path}/pending-${Random.secure().nextInt(1 << 32).toRadixString(16)}.json',
    );
    var ownsTemporary = false;
    try {
      await temporary.create(exclusive: true);
      ownsTemporary = true;
      await temporary.writeAsString(
        jsonEncode(record.toJson()),
        mode: FileMode.writeOnly,
        flush: true,
      );
      await _checkDirectory();
      final current = await _read(jobId);
      if (current?.revision != expectedRevision) {
        throw StateError('Result name changed; review again');
      }
      await temporary.rename('${directory.path}/$jobId.json');
      _generation++;
      return record;
    } finally {
      if (ownsTemporary &&
          await FileSystemEntity.type(temporary.path, followLinks: false) ==
              FileSystemEntityType.file) {
        await temporary.delete();
      }
    }
  });
}
