import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../platform/file_types.dart';
import 'diagnostic_report.dart';

enum DiagnosticState {
  prepared,
  choosing,
  writing,
  saved,
  handedOff,
  canceled,
  failed,
  interrupted,
}

class DiagnosticRecord {
  const DiagnosticRecord(
    this.id,
    this.kind,
    this.bytes,
    this.sha256, {
    this.state = DiagnosticState.prepared,
    this.error,
    this.cleanupPending = false,
  });
  final String id, sha256;
  final ExportKind kind;
  final int bytes;
  final DiagnosticState state;
  final FileActionError? error;
  final bool cleanupPending;
  bool get active => [
    DiagnosticState.prepared,
    DiagnosticState.choosing,
    DiagnosticState.writing,
  ].contains(state);
  DiagnosticRecord withState(
    DiagnosticState state, {
    FileActionError? error,
    bool cleanupPending = false,
  }) => DiagnosticRecord(
    id,
    kind,
    bytes,
    sha256,
    state: state,
    error: error,
    cleanupPending: cleanupPending,
  );
  Map<String, Object?> toJson() => {
    'schemaVersion': 1,
    'id': id,
    'kind': kind.name,
    'bytes': bytes,
    'sha256': sha256,
    'state': state.name,
    'error': error?.name,
    'cleanupPending': cleanupPending,
  };
  factory DiagnosticRecord.fromJson(Map<String, dynamic> value) {
    if (value['schemaVersion'] != 1 ||
        value['bytes'] is! int ||
        value['bytes'] < 1 ||
        value['bytes'] > DiagnosticReport.maxBytes ||
        value['sha256'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(value['sha256'])) {
      throw const FormatException('Invalid report receipt');
    }
    return DiagnosticRecord(
      value['id'] as String,
      ExportKind.values.byName(value['kind'] as String),
      value['bytes'] as int,
      value['sha256'] as String,
      state: DiagnosticState.values.byName(value['state'] as String),
      error: value['error'] == null
          ? null
          : FileActionError.values.byName(value['error'] as String),
      cleanupPending: value['cleanupPending'] == true,
    );
  }
}

class DiagnosticStore {
  DiagnosticStore(Directory support)
    : root = Directory(p.join(support.path, 'diagnostics'));
  final Directory root;
  static String id(String value) {
    if (!RegExp(r'^[a-z0-9-]{8,100}$').hasMatch(value)) {
      throw const FormatException('Invalid report identifier');
    }
    return value;
  }

  Directory directory(String value) =>
      Directory(p.join(root.path, 'report-${id(value)}'));
  File source(DiagnosticRecord record) =>
      File(p.join(directory(record.id).path, 'diagnostics.json'));
  Future<void> _regular(String path, FileSystemEntityType type) async {
    if (await FileSystemEntity.type(path, followLinks: false) != type) {
      throw const FormatException('Report unavailable');
    }
  }

  Future<void> initialize() async {
    if (await FileSystemEntity.type(root.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      await root.create(recursive: true);
    }
    await _regular(root.path, FileSystemEntityType.directory);
  }

  Future<DiagnosticRecord> create(String reviewed, ExportKind kind) async {
    final bytes = DiagnosticReport.reviewedBytes(reviewed);
    await initialize();
    final random = Random.secure();
    final value =
        '${DateTime.now().microsecondsSinceEpoch}-${List.generate(8, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
    final record = DiagnosticRecord(
      value,
      kind,
      bytes.length,
      sha256.convert(bytes).toString(),
    );
    final pending = await Directory(p.join(root.path, 'pending-$value'))
        .create();
    try {
      await File(p.join(pending.path, 'diagnostics.json'))
          .writeAsBytes(bytes, flush: true);
      await File(p.join(pending.path, 'report.json'))
          .writeAsString(jsonEncode(record.toJson()), flush: true);
      await pending.rename(directory(value).path);
      return record;
    } catch (_) {
      if (await pending.exists()) await pending.delete(recursive: true);
      rethrow;
    }
  }

  Future<DiagnosticRecord> load(String value) async {
    await initialize();
    final dir = directory(value);
    await _regular(dir.path, FileSystemEntityType.directory);
    final metadata = File(p.join(dir.path, 'report.json'));
    await _regular(metadata.path, FileSystemEntityType.file);
    if (await metadata.length() > 16384) {
      throw const FormatException('Report metadata exceeds budget');
    }
    final record = DiagnosticRecord.fromJson(
      jsonDecode(await metadata.readAsString()) as Map<String, dynamic>,
    );
    if (record.id != value) {
      throw const FormatException('Report identity changed');
    }
    await _regular(source(record).path, FileSystemEntityType.file);
    if (await source(record).length() != record.bytes ||
        sha256.convert(await source(record).readAsBytes()).toString() !=
            record.sha256) {
      throw const FormatException('Reviewed report changed');
    }
    return record;
  }

  Future<void> save(DiagnosticRecord record) async {
    final old = await load(record.id);
    if (record.kind != old.kind ||
        record.bytes != old.bytes ||
        record.sha256 != old.sha256) {
      throw const FormatException('Immutable report changed');
    }
    final target = File(p.join(directory(record.id).path, 'report.json'));
    final temp = File('${target.path}.tmp');
    if (await FileSystemEntity.type(temp.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const FormatException('Linked report metadata');
    }
    await temp.writeAsString(jsonEncode(record.toJson()), flush: true);
    await temp.rename(target.path);
  }

  final warnings = <String>[];
  Future<List<DiagnosticRecord>> recover() async {
    await initialize();
    warnings.clear();
    final records = <DiagnosticRecord>[];
    await for (final entry in root.list(followLinks: false)) {
      if (entry is! Directory ||
          !p.basename(entry.path).startsWith('report-')) {
        continue;
      }
      try {
        var record = await load(p.basename(entry.path).substring(7));
        if (record.active) {
          record = record.withState(DiagnosticState.interrupted);
          await save(record);
        }
        records.add(record);
      } catch (_) {
        warnings.add(
          'An earlier report could not be recovered. Its private files were retained.',
        );
      }
    }
    records.sort((a, b) => b.id.compareTo(a.id));
    return records;
  }
}
