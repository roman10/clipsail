import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../app/feature_policy.dart';
import '../jobs/job_record.dart';
import '../jobs/compression_preset.dart';
import 'saved_preset.dart';

class PresetCatalog {
  PresetCatalog(this.revision, Iterable<SavedPreset> presets)
    : presets = List.unmodifiable(presets);
  final int revision;
  final List<SavedPreset> presets;
}

/// Atomic catalog replacement. A failed read/write never becomes an empty
/// catalog or changes the caller's existing immutable preset/snapshot.
class PresetStore {
  PresetStore(
    this.root, {
    required this.policy,
    this.writeTemporary,
    this.admitPaidWork,
  });
  final Directory root;
  final FeaturePolicy policy;
  final Future<void> Function(File, String)? writeTemporary;
  final Future<void> Function()? admitPaidWork;
  static final _writesByRoot = <String, Future<void>>{};
  File get catalogFile => File(p.join(root.path, 'presets.json'));
  static const maximumPresets = 100;
  static const maximumBytes = 1024 * 1024;

  Future<void> _safeRoot() async {
    final path = p.normalize(root.absolute.path);
    var current = p.rootPrefix(path);
    for (final part in p.split(path).skip(1)) {
      current = p.join(current, part);
      final type = await FileSystemEntity.type(current, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.directory) {
        throw const FormatException('Unsafe preset directory');
      }
    }
    await root.create(recursive: true);
  }

  Future<PresetCatalog> load() async {
    await _safeRoot();
    final type = await FileSystemEntity.type(
      catalogFile.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      return PresetCatalog(0, const []);
    }
    if (type != FileSystemEntityType.file ||
        await catalogFile.length() > maximumBytes) {
      throw const FormatException('Unsafe preset catalog');
    }
    final json =
        jsonDecode(await catalogFile.readAsString()) as Map<String, dynamic>;
    if (json['schemaVersion'] != 1 ||
        json.keys.toSet().difference({
          'schemaVersion',
          'revision',
          'presets',
        }).isNotEmpty ||
        json['revision'] is! int ||
        (json['revision'] as int) < 0 ||
        json['presets'] is! List ||
        (json['presets'] as List).length > maximumPresets) {
      throw const FormatException('Unsupported preset catalog');
    }
    final presets = (json['presets'] as List)
        .map((v) => SavedPreset.fromJson(v as Map<String, dynamic>))
        .toList();
    if (presets.map((p) => p.id).toSet().length != presets.length) {
      throw const FormatException('Duplicate preset identity');
    }
    return PresetCatalog(json['revision'] as int, presets);
  }

  Future<SavedPreset> create(
    String name,
    JobRequest request, {
    CompressionPreset? quality,
  }) => _mutate((items) {
    if (items.length >= maximumPresets) {
      throw StateError('Preset limit reached');
    }
    final random = DateTime.now().microsecondsSinceEpoch;
    var id = 'preset-$random';
    while (items.any((p) => p.id == id)) {
      id = '${id}_';
    }
    final preset = SavedPreset.fromReviewed(
      id: id,
      name: name,
      request: request,
      quality: quality,
    );
    items.add(preset);
    return preset;
  });

  Future<SavedPreset> rename(SavedPreset reviewed, String name) =>
      _replace(reviewed, name: name);
  Future<SavedPreset> update(
    SavedPreset reviewed,
    JobRequest request, {
    CompressionPreset? quality,
  }) => _replace(
    reviewed,
    request: request,
    quality: quality,
    replaceQuality: true,
  );
  Future<SavedPreset> duplicate(SavedPreset reviewed, String name) =>
      create(name, reviewed.request, quality: reviewed.quality);

  Future<SavedPreset> _replace(
    SavedPreset reviewed, {
    String? name,
    JobRequest? request,
    CompressionPreset? quality,
    bool replaceQuality = false,
  }) => _mutate((items) {
    final index = _current(items, reviewed);
    final next = SavedPreset.fromReviewed(
      id: reviewed.id,
      name: name ?? reviewed.name,
      version: reviewed.version + 1,
      request: request ?? reviewed.request,
      quality: replaceQuality ? quality : reviewed.quality,
    );
    items[index] = next;
    return next;
  });

  Future<void> delete(SavedPreset reviewed) => _mutate((items) {
    items.removeAt(_current(items, reviewed));
  });

  int _current(List<SavedPreset> items, SavedPreset reviewed) {
    if (reviewed.builtIn || reviewed.id.startsWith('builtin-')) {
      throw StateError('Built-in presets are protected');
    }
    final index = items.indexWhere((p) => p.id == reviewed.id);
    if (index < 0 ||
        items[index].version != reviewed.version ||
        jsonEncode(items[index].toJson()) != jsonEncode(reviewed.toJson())) {
      throw StateError('Preset changed; review the current version');
    }
    return index;
  }

  Future<T> _mutate<T>(T Function(List<SavedPreset>) change) {
    final key = p.normalize(root.absolute.path);
    final work = (_writesByRoot[key] ?? Future<void>.value()).then((_) async {
      if (policy.requiresStoreRefresh && admitPaidWork == null) {
        throw const FeatureUnavailable();
      }
      await admitPaidWork?.call();
      policy.require(AppFeature.savedPresets);
      final current = await load();
      final items = current.presets.toList();
      final result = change(items);
      final text = jsonEncode({
        'schemaVersion': 1,
        'revision': current.revision + 1,
        'presets': items.map((p) => p.toJson()).toList(),
      });
      if (utf8.encode(text).length > maximumBytes) {
        throw StateError('Preset catalog is too large');
      }
      final temporary = await root.createTemp('pending-presets-');
      var committed = false;
      try {
        final file = File(p.join(temporary.path, 'presets.json'));
        if (writeTemporary == null) {
          await file.writeAsString(text, flush: true);
        } else {
          await writeTemporary!(file, text);
        }
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
                FileSystemEntityType.file ||
            await file.length() != utf8.encode(text).length ||
            await file.readAsString() != text) {
          throw const FormatException(
            'Preset write did not match reviewed settings',
          );
        }
        // Recheck before rename so an unexpected link is never followed/replaced.
        final type = await FileSystemEntity.type(
          catalogFile.path,
          followLinks: false,
        );
        if (type != FileSystemEntityType.notFound &&
            type != FileSystemEntityType.file) {
          throw const FormatException('Unsafe preset catalog');
        }
        await file.rename(catalogFile.path);
        committed = true;
      } finally {
        try {
          if (await temporary.exists()) await temporary.delete(recursive: true);
        } catch (_) {
          // A committed catalog remains authoritative if empty staging cleanup fails.
          if (!committed) rethrow;
        }
      }
      return result;
    });
    _writesByRoot[key] = work.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return work;
  }
}
