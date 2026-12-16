import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/l10n/app_language.dart';
import 'package:video_converter/l10n/app_strings.dart';

void main() {
  test('resolves the prioritized system languages and Chinese scripts', () {
    final supported = AppLanguage.supportedLocales;
    for (final spain in const [Locale('es'), Locale('es', 'ES')]) {
      expect(
        AppLanguage.resolve([spain], supported),
        AppLanguage.spanish.locale,
        reason: '$spain',
      );
    }
    for (final latam in const [
      Locale('es', 'MX'),
      Locale('es', 'AR'),
      Locale('es', '419'),
      Locale('es', 'US'),
      Locale('es', 'CO'),
    ]) {
      expect(
        AppLanguage.resolve([latam], supported),
        AppLanguage.latinAmericanSpanish.locale,
        reason: '$latam',
      );
    }
    expect(
      AppLanguage.resolve(const [Locale('zh', 'TW')], supported),
      AppLanguage.traditionalChinese.locale,
    );
    expect(
      AppLanguage.resolve(const [Locale('zh', 'SG')], supported),
      AppLanguage.simplifiedChinese.locale,
    );
    expect(
      AppLanguage.resolve(const [Locale('it'), Locale('ja')], supported),
      AppLanguage.japanese.locale,
    );
    expect(
      AppLanguage.resolve(const [Locale('it')], supported),
      AppLanguage.english.locale,
    );
  });

  test('Spanish variants have distinct tags and a legacy es preference', () {
    expect(AppLanguage.spanish.tag, 'es');
    expect(AppLanguage.latinAmericanSpanish.tag, 'es-419');
    expect(AppLanguage.fromTag('es'), AppLanguage.spanish);
    expect(AppLanguage.fromTag('es-419'), AppLanguage.latinAmericanSpanish);
    expect(AppLanguage.spanish.nativeName, 'Español (España)');
    expect(
      AppLanguage.latinAmericanSpanish.nativeName,
      'Español (Latinoamérica)',
    );
  });

  test('number style follows Spain, and the device region for es-419', () {
    const latam = Locale.fromSubtags(languageCode: 'es', countryCode: '419');
    expect(NumberStyle.forLocale(const Locale('es')).fixed(5.23, 1), '5,2');
    String fixed(List<Locale> device) =>
        NumberStyle.forLocale(latam, deviceLocales: device).fixed(5.23, 1);
    expect(fixed(const [Locale('es', 'MX')]), '5.2');
    expect(fixed(const [Locale('es', 'US')]), '5.2');
    expect(fixed(const [Locale('es', '419')]), '5.2');
    expect(fixed(const [Locale('es', 'AR')]), '5,2');
    expect(fixed(const [Locale('es', 'CL')]), '5,2');
    expect(fixed(const [Locale('en', 'CO'), Locale('es', 'MX')]), '5.2');
    expect(fixed(const [Locale('en', 'CO')]), '5,2');
    expect(fixed(const []), '5.2');
  });

  test('Spanish catalogs differ in regional vocabulary only', () async {
    Future<Map<String, String>> load(AppLanguage language) async =>
        Map<String, String>.from(
          jsonDecode(
            await File('assets/l10n/${language.tag}.json').readAsString(),
          ) as Map,
        );
    final es = await load(AppLanguage.spanish);
    final latam = await load(AppLanguage.latinAmericanSpanish);
    expect(es.keys, unorderedEquals(latam.keys));
    final spainOnly = RegExp(r'vídeo|móvil|ordenador|fichero|pulsa|vosotros');
    for (final entry in latam.entries) {
      expect(
        spainOnly.hasMatch(entry.value.toLowerCase()),
        isFalse,
        reason: entry.key,
      );
      expect(
        es[entry.key]!.contains(RegExp(r'\bvideo', caseSensitive: false)),
        isFalse,
        reason: 'es must use "vídeo": ${entry.key}',
      );
    }
    expect(
      es['Files run one at a time. Drag to reorder, or touch and hold a file for more options.'],
      contains('mantén pulsado'),
    );
    expect(
      latam['Files run one at a time. Drag to reorder, or touch and hold a file for more options.'],
      contains('mantén presionado'),
    );
    expect(
      latam.entries.where((e) => e.value != es[e.key]).length,
      greaterThan(40),
    );
  });

  test('preference persists a language and system default', () async {
    final directory = await Directory.systemTemp.createTemp('clipsail-lang-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/AppSupport/app-language');
    final preference = LanguagePreference(file);
    expect(await preference.read(), isNull);
    await preference.write(AppLanguage.traditionalChinese);
    expect(
      await LanguagePreference(file).read(),
      AppLanguage.traditionalChinese,
    );
    await preference.write(null);
    expect(await LanguagePreference(file).read(), isNull);
    await file.writeAsString('unknown');
    expect(await preference.read(), isNull);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('language override and system default on ${platform.name}', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await AppStrings.delegate.load(AppLanguage.spanish.locale);
        await AppStrings.delegate.load(AppLanguage.latinAmericanSpanish.locale);
        await AppStrings.delegate.load(AppLanguage.french.locale);
      });
      tester.platformDispatcher.localesTestValue = const [Locale('es', 'MX')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      final saves = <AppLanguage?>[];

      await tester.pumpWidget(
        ConverterApp(
          loadSession: () async => throw StateError('unused'),
          saveLanguage: (language) async => saves.add(language),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: platform == TargetPlatform.iOS
              ? find.byType(CupertinoTabBar)
              : find.byType(NavigationBar),
          matching: find.text('Ajustes'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Predeterminado del sistema'), findsOneWidget);

      await tester.tap(find.text('Idioma de la app'));
      await tester.pumpAndSettle();
      expect(find.text('Español (España)'), findsOneWidget);
      expect(find.text('Español (Latinoamérica)'), findsOneWidget);
      await tester.tap(find.text('Français'));
      await tester.pumpAndSettle();
      expect(find.text('Langue de l’app'), findsOneWidget);
      expect(saves, [AppLanguage.french]);

      tester.platformDispatcher.localesTestValue = const [Locale('en', 'US')];
      await tester.pumpAndSettle();
      expect(find.text('Langue de l’app'), findsOneWidget);

      await tester.tap(find.text('Langue de l’app'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Langue du système'));
      await tester.pumpAndSettle();
      expect(find.text('App language'), findsOneWidget);
      expect(saves, [AppLanguage.french, null]);

      tester.platformDispatcher.localesTestValue = const [Locale('es', 'ES')];
      await tester.pumpAndSettle();
      expect(find.text('Idioma de la app'), findsOneWidget);
    }, variant: TargetPlatformVariant({platform}));
  }

  test('catalogs have matching keys and retain replacement values', () async {
    Set<String>? expectedKeys;
    final placeholder = RegExp(r'\{\d+\}');
    for (final language in AppLanguage.values.skip(1)) {
      final source = await File('assets/l10n/${language.tag}.json')
          .readAsString();
      final messages = Map<String, String>.from(jsonDecode(source) as Map);
      expectedKeys ??= messages.keys.toSet();
      expect(messages.keys, unorderedEquals(expectedKeys));
      for (final entry in messages.entries) {
        expect(
          entry.value.trim(),
          isNotEmpty,
          reason: '${language.tag} ${entry.key}',
        );
        expect(
          placeholder.allMatches(entry.value).map((match) => match[0]),
          unorderedEquals(
            placeholder.allMatches(entry.key).map((match) => match[0]),
          ),
          reason: '${language.tag} ${entry.key}',
        );
      }
    }
  });
}
