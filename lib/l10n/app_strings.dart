import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'app_language.dart';
import 'number_style.dart';

export 'number_style.dart' show NumberStyle, NumberStyleContext;

/// Catalog keys are the English source messages. Numbered placeholders let
/// translations reorder values without translating filenames, codes or units.
class AppStrings {
  const AppStrings(this._messages, [this.numbers = NumberStyle.english]);

  final Map<String, String> _messages;

  /// Decimal and percent conventions of the language these strings serve.
  final NumberStyle numbers;

  static AppStrings of(BuildContext context) =>
      Localizations.of<AppStrings>(context, AppStrings) ?? const AppStrings({});

  static const delegate = _AppStringsDelegate();
  static final _placeholder = RegExp(r'\{(\d+)\}');
  static final _sentenceBreak = RegExp(r'(?<=[.!?])\s+');
  static final _patternCache = Expando<List<_Pattern>>('patterns');
  List<_Pattern> get _patterns => _patternCache[this] ??= _buildPatterns();

  List<_Pattern> _buildPatterns() {
    final patterns = <_Pattern>[];
    for (final entry in _messages.entries) {
      final matches = _placeholder.allMatches(entry.key).toList();
      if (matches.isEmpty) continue;
      final source = StringBuffer('^');
      final indexes = <int>[];
      var start = 0;
      for (final match in matches) {
        source.write(RegExp.escape(entry.key.substring(start, match.start)));
        // A captured value never spans a sentence break, so a multi-sentence
        // message cannot be swallowed by a one-sentence template. A trailing
        // placeholder may take the remaining sentences.
        source.write(
          match.end == entry.key.length
              ? r'([\s\S]+)'
              : r'((?:(?!\.\s)[\s\S])+?)',
        );
        indexes.add(int.parse(match[1]!));
        start = match.end;
      }
      source
        ..write(RegExp.escape(entry.key.substring(start)))
        ..write(r'$');
      final literalLength = entry.key.replaceAll(_placeholder, '').length;
      // Skip near-bare templates (for example "{0} copy"): too greedy.
      if (literalLength < 7) continue;
      patterns.add(
        _Pattern(
          RegExp(source.toString()),
          indexes,
          entry.value,
          literalLength,
        ),
      );
    }
    // Prefer the most specific template (longest literal text) first.
    patterns.sort((a, b) => b.literalLength.compareTo(a.literalLength));
    return patterns;
  }

  String _captured(String value) =>
      _messages[value] ??
      (_sentenceBreak.hasMatch(value) ? composed(value) : value);

  /// Translates text that was composed in English from values (for example a
  /// stored status such as "Cleared 3 temporary copies (1.20 MB).") by matching
  /// it against catalog keys that carry `{0}` placeholders. Captured values that
  /// are themselves catalog keys (enum-like words) are translated too. Falls
  /// back to translating each sentence on its own. Unknown text is returned
  /// unchanged, so English output is identical. Use this only for app-composed
  /// messages, never for user data such as file names.
  String composed(String text) {
    final exact = _messages[text];
    if (exact != null) return exact;
    for (final pattern in _patterns) {
      final match = pattern.regExp.firstMatch(text);
      if (match == null) continue;
      final values = <int, String>{
        for (var i = 0; i < pattern.indexes.length; i++)
          pattern.indexes[i]: _captured(match[i + 1]!),
      };
      return pattern.template.replaceAllMapped(
        _placeholder,
        (m) => values[int.parse(m[1]!)] ?? m[0]!,
      );
    }
    final sentences = text.split(_sentenceBreak);
    if (sentences.length < 2) return text;
    return sentences.map(composed).join(' ');
  }

  String message(String source, [List<Object?> values = const []]) {
    final template = _messages[source] ?? source;
    if (values.isEmpty) return template;
    return template.replaceAllMapped(_placeholder, (match) {
      final index = int.parse(match[1]!);
      return index < values.length ? values[index].toString() : match[0]!;
    });
  }
}

class _Pattern {
  const _Pattern(this.regExp, this.indexes, this.template, this.literalLength);
  final RegExp regExp;
  final List<int> indexes;
  final String template;
  final int literalLength;
}

extension AppStringContext on BuildContext {
  String tr(String source, [List<Object?> values = const []]) =>
      AppStrings.of(this).message(source, values);

  /// Like [tr] for app-composed English text; see [AppStrings.composed].
  String trComposed(String text) => AppStrings.of(this).composed(text);
}

class _AppStringsDelegate extends LocalizationsDelegate<AppStrings> {
  const _AppStringsDelegate();

  static final _catalogs = <String, Map<String, String>>{};

  @override
  bool isSupported(Locale locale) =>
      AppLanguage.fromTag(locale.toLanguageTag()) != null;

  @override
  Future<AppStrings> load(Locale locale) {
    if (locale.languageCode == 'en') {
      return SynchronousFuture(const AppStrings({}));
    }
    final tag = locale.toLanguageTag();
    // Only the messages are cached: the number style of es-419 depends on the
    // device region, which may change between loads.
    final loaded = _catalogs[tag];
    if (loaded != null) {
      return SynchronousFuture(
        AppStrings(loaded, NumberStyle.forLocale(locale)),
      );
    }

    return rootBundle.loadString('assets/l10n/$tag.json').then((source) {
      final messages = _catalogs[tag] = Map<String, String>.from(
        jsonDecode(source) as Map,
      );
      return AppStrings(messages, NumberStyle.forLocale(locale));
    });
  }

  @override
  bool shouldReload(_AppStringsDelegate old) => false;
}
