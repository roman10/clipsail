import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/features/results/result_savings.dart';
import 'package:video_converter/features/library/library_model.dart';
import 'package:video_converter/l10n/app_language.dart';
import 'package:video_converter/l10n/app_strings.dart';
import 'package:video_converter/media/media_edits.dart';
import 'package:video_converter/shared/media_edit_labels.dart';
import 'package:video_converter/shared/media_labels.dart';

NumberStyle _style(String tag) =>
    NumberStyle.forLocale(AppLanguage.fromTag(tag)!.locale);

Widget _app(Locale locale, Widget home) => MaterialApp(
  locale: locale,
  supportedLocales: AppLanguage.supportedLocales,
  localizationsDelegates: const [
    AppStrings.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ],
  home: home,
);

void main() {
  test('English output is the default and unchanged', () {
    expect(mediaSize(5200000), '5.2 MB');
    expect(mediaSize(5200000, _style('en')), '5.2 MB');
    expect(mediaSizeRange(1700000, 4400000), '1.7–4.4 MB');
    expect(NumberStyle.english.percent('50.1'), '50.1%');
    expect(sizeDifference(1000, 500), '50.0% smaller · saved 500 bytes');
  });

  test('German and other comma languages use a decimal comma', () {
    for (final tag in ['de', 'es', 'fr', 'pt', 'id']) {
      expect(mediaSize(5200000, _style(tag)), '5,2 MB', reason: tag);
      expect(mediaSize(256900, _style(tag)), '256,9 KB', reason: tag);
    }
    expect(mediaSize(512, _style('de')), '512 bytes');
    expect(mediaSizeRange(1700000, 4400000, _style('de')), '1,7–4,4 MB');
    expect(libraryTotal(1500000000, _style('de')), '1,5 GB');
    expect(
      editTime(const Duration(milliseconds: 1500), _style('de')),
      '0:01,500',
    );
  });

  test('percent spacing follows the language', () {
    expect(_style('fr').percent('50.1'), '50,1 %');
    expect(_style('de').percent(50), '50 %');
    expect(_style('pt').percent('50.1'), '50,1%');
    expect(_style('es').percent('50.1'), '50,1%');
  });

  test('point languages keep English figures', () {
    for (final tag in ['ja', 'ko', 'zh-Hans', 'zh-Hant', 'hi']) {
      expect(mediaSize(5200000, _style(tag)), '5.2 MB', reason: tag);
      expect(_style(tag).percent('50.1'), '50.1%', reason: tag);
    }
  });

  test('size difference is localized only through the supplied style', () {
    final de = _style('de');
    expect(
      sizeDifference(1000000, 499000, (s, [v = const []]) => _fill(s, v), de),
      '50,1 % smaller · saved 501,0 KB',
    );
    expect(
      sizeDifference(
        1000,
        1500,
        (s, [v = const []]) => _fill(s, v),
        _style('fr'),
      ),
      '50,0 % larger · was 1,0 KB',
    );
  });

  test('estimate summary and sample times take the style', () {
    expect(
      estimateSummary(
        estimated: 41000000,
        original: 214000000,
        numbers: _style('fr'),
      ),
      '≈ 41,0 MB · about 81 % smaller · estimate',
    );
  });

  test('edit labels use the strings numbers', () {
    expect(
      mediaEditLabels(
        const MediaEdits(trimStart: Duration(milliseconds: 1500)),
        const AppStrings({}, NumberStyle(decimalSeparator: ',')),
      ),
      ['Trim: 0:01,500 to end'],
    );
  });

  testWidgets('German result savings panel uses commas', (tester) async {
    await tester.runAsync(() => AppStrings.delegate.load(const Locale('de')));
    await tester.pumpWidget(
      _app(
        const Locale('de'),
        const Scaffold(body: ResultSavings(before: 9900000, after: 2100000)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('79 %'), findsOneWidget);
    expect(find.text('9,9 MB'), findsWidgets);
    expect(find.text('2,1 MB'), findsWidgets);
    expect(find.textContaining('9.9'), findsNothing);
    expect(find.textContaining('2.1'), findsNothing);
  });

  testWidgets('German setup bar uses commas', (tester) async {
    await tester.runAsync(() => AppStrings.delegate.load(const Locale('de')));
    await tester.pumpWidget(
      _app(
        const Locale('de'),
        Scaffold(
          bottomNavigationBar: SetupBar(
            label: 'Start',
            actionIdentifier: 'start',
            originalBytes: 3200000,
            estimatedBytes: 1700000,
            onPressed: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('3,2 MB →'), findsOneWidget);
    expect(find.text('≈ 1,7 MB'), findsOneWidget);
    expect(find.textContaining('.'), findsNothing);
  });
}

String _fill(String source, List<Object?> values) => source.replaceAllMapped(
  RegExp(r'\{(\d+)\}'),
  (m) => values[int.parse(m[1]!)].toString(),
);
