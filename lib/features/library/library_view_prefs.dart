import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'library_model.dart';

/// How the Library list is presented: sort, layout and media-type filter.
/// "Needs attention" is a temporary review mode and is never remembered.
class LibraryViewPrefs {
  const LibraryViewPrefs({
    this.sort = LibrarySort.newest,
    this.layout = LibraryLayout.list,
    this.filter = LibraryFilter.all,
  });

  final LibrarySort sort;
  final LibraryLayout layout;
  final LibraryFilter filter;

  LibraryViewPrefs copyWith({
    LibrarySort? sort,
    LibraryLayout? layout,
    LibraryFilter? filter,
  }) => LibraryViewPrefs(
    sort: sort ?? this.sort,
    layout: layout ?? this.layout,
    filter: filter ?? this.filter,
  );

  Map<String, String> toJson() => {
    'sort': sort.name,
    'layout': layout.name,
    'filter':
        (filter == LibraryFilter.attention ? LibraryFilter.all : filter).name,
  };

  static T _pick<T extends Enum>(List<T> values, Object? name, T fallback) =>
      values.where((value) => value.name == name).firstOrNull ?? fallback;

  factory LibraryViewPrefs.fromJson(Object? json) {
    if (json is! Map) return const LibraryViewPrefs();
    final filter = _pick(
      LibraryFilter.values,
      json['filter'],
      LibraryFilter.all,
    );
    return LibraryViewPrefs(
      sort: _pick(LibrarySort.values, json['sort'], LibrarySort.newest),
      layout: _pick(LibraryLayout.values, json['layout'], LibraryLayout.list),
      filter: filter == LibraryFilter.attention ? LibraryFilter.all : filter,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LibraryViewPrefs &&
      other.sort == sort &&
      other.layout == layout &&
      other.filter == filter;

  @override
  int get hashCode => Object.hash(sort, layout, filter);
}

/// A small JSON file in the app support directory, like the language setting.
/// Reading or writing never throws: the Library falls back to its defaults.
class LibraryViewPreferenceStore {
  const LibraryViewPreferenceStore(this.file);

  static Future<LibraryViewPreferenceStore?> open() async {
    try {
      final directory = await getApplicationSupportDirectory();
      return LibraryViewPreferenceStore(
        File(p.join(directory.path, 'library-view.json')),
      );
    } catch (_) {
      return null;
    }
  }

  final File file;

  Future<LibraryViewPrefs> read() async {
    try {
      return LibraryViewPrefs.fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      return const LibraryViewPrefs();
    }
  }

  Future<void> write(LibraryViewPrefs prefs) async {
    try {
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(jsonEncode(prefs.toJson()), flush: true);
      await temporary.rename(file.path);
    } catch (_) {
      // The view still works for this launch; it just is not remembered.
    }
  }
}
