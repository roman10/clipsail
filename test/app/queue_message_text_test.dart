import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/queue/queue_page.dart';
import 'package:video_converter/l10n/app_language.dart';
import 'package:video_converter/l10n/app_strings.dart';

void main() {
  Future<List<String>> render(WidgetTester tester, Locale locale) async {
    await tester.runAsync(() => AppStrings.delegate.load(locale));
    late List<String> out;
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        supportedLocales: AppLanguage.supportedLocales,
        localizationsDelegates: const [
          AppStrings.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: Builder(
          builder: (context) {
            out = [
              queueMessageText(
                context,
                '3 reviewed files are queued. Tap Start to begin.',
              ),
              queueMessageText(
                context,
                '1 reviewed files are queued. Tap Start to begin.',
              ),
              queueMessageText(context, 'Something else entirely'),
            ];
            return const SizedBox();
          },
        ),
      ),
    );
    return out;
  }

  testWidgets('English keeps the composed message and singular form', (
    tester,
  ) async {
    final out = await render(tester, const Locale('en'));
    expect(out[0], '3 reviewed files are queued. Tap Start to begin.');
    expect(out[1], '1 reviewed file is queued. Tap Start to begin.');
    expect(out[2], 'Something else entirely');
  });

  testWidgets('Spanish translates plural, singular and falls back', (
    tester,
  ) async {
    final out = await render(tester, const Locale('es'));
    expect(
      out[0],
      '3 archivos revisados están en cola. Toca Iniciar para comenzar.',
    );
    expect(
      out[1],
      '1 archivo revisado está en cola. Toca Iniciar para comenzar.',
    );
    expect(out[2], 'Something else entirely');
  });
}
