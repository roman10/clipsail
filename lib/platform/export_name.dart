/// A single safe filename, never an access path. The UI displays the exact
/// normalized value before the user opens a system destination picker.
abstract final class ExportName {
  static String normalize(String raw, String extension) {
    if (!const {'mp4', 'mp3', 'm4a', 'wav'}.contains(extension)) {
      throw ArgumentError.value(extension, 'extension');
    }
    var stem = raw.trim().replaceFirst(
      RegExp(r'\.(mp4|mov|mp3|m4a|wav)$', caseSensitive: false),
      '',
    );
    stem = stem.replaceAll(RegExp(r'[^A-Za-z0-9.-]+'), '-');
    stem = stem.replaceAll(RegExp(r'^[.-]+|[.-]+$'), '');
    if (stem.length > 120) stem = stem.substring(0, 120);
    stem = stem.replaceAll(RegExp(r'[.-]+$'), '');
    if (stem.isEmpty) stem = 'Converted';
    return '$stem.$extension';
  }
}
