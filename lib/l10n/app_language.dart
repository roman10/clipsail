import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

enum AppLanguage {
  english(Locale('en'), 'English'),
  spanish(Locale('es'), 'Español (España)'),
  latinAmericanSpanish(
    Locale.fromSubtags(languageCode: 'es', countryCode: '419'),
    'Español (Latinoamérica)',
  ),
  french(Locale('fr'), 'Français'),
  german(Locale('de'), 'Deutsch'),
  portuguese(Locale('pt'), 'Português'),
  indonesian(Locale('id'), 'Bahasa Indonesia'),
  hindi(Locale('hi'), 'हिन्दी'),
  japanese(Locale('ja'), '日本語'),
  korean(Locale('ko'), '한국어'),
  simplifiedChinese(
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    '简体中文',
  ),
  traditionalChinese(
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    '繁體中文',
  );

  const AppLanguage(this.locale, this.nativeName);

  final Locale locale;
  final String nativeName;

  String get tag => locale.toLanguageTag();

  static AppLanguage? fromTag(String? tag) =>
      values.where((language) => language.tag == tag).firstOrNull;

  static final supportedLocales = List<Locale>.unmodifiable(
    values.map((language) => language.locale),
  );

  /// Maps system locales onto the app's catalogs before Flutter's basic
  /// resolution picks one.
  ///
  /// Spanish: only `es` (no region) and `es-ES` use the Spain catalog
  /// ([spanish], persisted as tag `es`). Every other Spanish region (es-MX,
  /// es-AR, es-CO, es-US, es-419, ...) uses [latinAmericanSpanish].
  /// Chinese without a script is mapped to Traditional for TW/HK/MO.
  static Locale resolve(List<Locale>? preferred, Iterable<Locale> supported) =>
      basicLocaleListResolution(
        preferred?.map((locale) {
          if (locale.languageCode == 'es') {
            final region = locale.countryCode;
            return region == null || region.isEmpty || region == 'ES'
                ? spanish.locale
                : latinAmericanSpanish.locale;
          }
          if (locale.languageCode != 'zh' || locale.scriptCode != null) {
            return locale;
          }
          return const {'TW', 'HK', 'MO'}.contains(locale.countryCode)
              ? traditionalChinese.locale
              : simplifiedChinese.locale;
        }).toList(),
        supported,
      );
}

class LanguagePreference {
  const LanguagePreference(this.file);

  static Future<LanguagePreference> open() async {
    final directory = await getApplicationSupportDirectory();
    return LanguagePreference(File(p.join(directory.path, 'app-language')));
  }

  final File file;

  Future<AppLanguage?> read() async {
    try {
      return AppLanguage.fromTag((await file.readAsString()).trim());
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> write(AppLanguage? language) async {
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(language?.tag ?? 'system', flush: true);
    await temporary.rename(file.path);
  }
}
