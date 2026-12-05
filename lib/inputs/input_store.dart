import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../media/result_artifact.dart';
import 'input_types.dart';

class StagedInput {
  const StagedInput({
    required this.attempt,
    required this.kind,
    required this.file,
    required this.bytes,
    required this.sha256,
    this.displayName,
  });
  final String attempt, sha256;
  final String? displayName;

  static String? safeDisplayName(Object? value) {
    if (value is! String || value.isEmpty || value.length > 512) return null;
    final clean = value
        .replaceAll(
          RegExp(r'[\x00-\x1f\x7f/\\\u202a-\u202e\u2066-\u2069]'),
          '_',
        )
        .trim();
    return clean.isEmpty ? null : clean;
  }

  final InputKind kind;
  final File file;
  final int bytes;
}

class InputStore {
  InputStore(this.root);
  final Directory root;
  static String identifier(String id) {
    if (!RegExp(r'^[a-zA-Z0-9-]{8,120}$').hasMatch(id)) {
      throw const FormatException('Invalid input identifier');
    }
    return id;
  }

  /// A committed expiry is permanent even if cleanup is still draining or an
  /// old private source reappears. Unpublished retention metadata grants nothing.
  Future<void> assertNotExpired(String attempt) async {
    identifier(attempt);
    final directory = Directory(p.join(root.path, 'input-retention'));
    final type = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.directory) {
      throw const FormatException('Invalid retention directory');
    }
    final ledger = File(p.join(directory.path, '$attempt.json'));
    final ledgerType = await FileSystemEntity.type(
      ledger.path,
      followLinks: false,
    );
    if (ledgerType == FileSystemEntityType.notFound) return;
    if (ledgerType != FileSystemEntityType.file ||
        await ledger.length() > 65536) {
      throw const FormatException('Invalid retention metadata');
    }
    final value =
        jsonDecode(await ledger.readAsString()) as Map<String, dynamic>;
    if (value['schemaVersion'] != 1 ||
        value['attempt'] != attempt ||
        value['expired'] != false) {
      throw const FormatException('Retained input expired or unavailable');
    }
  }

  /// Optional hash callback must compute full-file SHA-256 under its caller's
  /// owner. It allows bounded cancellable verification, never stat-only trust.
  Future<StagedInput> read(
    String attempt, {
    Future<String> Function(File)? hashFile,
    void Function()? check,
  }) async {
    check?.call();
    await assertNotExpired(attempt);
    final directory = Directory(
      p.join(root.path, 'inputs', 'import-${identifier(attempt)}'),
    );
    // Do not follow links in any path before reading hashes/receipts. Native
    // staging and job references use only this private, fixed layout.
    for (final path in [p.join(root.path, 'inputs'), directory.path]) {
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const FormatException('Invalid input directory');
      }
    }
    final receipt = File(p.join(directory.path, 'input.json'));
    final source = File(p.join(directory.path, 'source.media'));
    if (await FileSystemEntity.type(receipt.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await receipt.length() > 4096 ||
        await FileSystemEntity.type(source.path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const FormatException('Invalid input receipt');
    }
    final json =
        jsonDecode(await receipt.readAsString()) as Map<String, dynamic>;
    final bytes = json['bytes'] as int;
    final hash = json['sha256'] as String;
    if (json['schemaVersion'] != 1 ||
        json['attempt'] != attempt ||
        json['file'] != 'source.media' ||
        bytes <= 0 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
        await source.length() != bytes ||
        await (hashFile ?? fileSha256)(source) != hash) {
      throw const FormatException('Input integrity check failed');
    }
    check?.call();
    return StagedInput(
      attempt: attempt,
      kind: InputKind.values.byName(json['kind'] as String),
      file: source,
      bytes: bytes,
      sha256: hash,
      displayName: StagedInput.safeDisplayName(json['displayName']),
    );
  }
}
