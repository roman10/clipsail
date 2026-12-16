import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/l10n/app_language.dart';
import 'package:video_converter/l10n/app_strings.dart';
import 'package:video_converter/shared/widgets/section_header_row.dart';
import 'package:video_converter/shared/widgets/settings_row.dart';

import '../support/session_fixture.dart';

const _de = Locale('de');

Widget _app(Widget home) => MaterialApp(
  locale: _de,
  supportedLocales: AppLanguage.supportedLocales,
  localizationsDelegates: const [
    AppStrings.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ],
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(textScaler: const TextScaler.linear(1.3)),
    child: child!,
  ),
  home: home,
);

void main() {
  setUp(() {});

  Future<void> narrow(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.runAsync(() => AppStrings.delegate.load(_de));
  }

  testWidgets('section header keeps its title whole and wraps the link', (
    tester,
  ) async {
    await narrow(tester);
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Builder(
              builder: (context) => SectionHeaderRow(
                title: context.tr('Recent'),
                action: TextButton(
                  onPressed: () {},
                  child: Text(context.tr('See all in Library')),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final title = find.text('Zuletzt');
    expect(title, findsOneWidget);
    expect(tester.getSize(title).width, greaterThan(40));
    expect(tester.getSize(title).height, lessThan(45), reason: 'one line');
    final link = find.text('Alle in der Mediathek ansehen');
    expect(link, findsOneWidget);
    expect(
      tester.getTopLeft(link).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(title).dy - 1),
    );
    expect(tester.getTopRight(link).dx, lessThanOrEqualTo(360));
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings row moves the value below a long compound title', (
    tester,
  ) async {
    await narrow(tester);
    // Deliberately a long compound word (the shipped German title is shorter
    // so it does not split mid-word on a phone).
    const title = 'Verarbeitungsbenachrichtigungen';
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Builder(
            builder: (context) {
              return SettingsRow(
                icon: Icons.notifications_outlined,
                title: title,
                value: context.tr('Off'),
                onTap: () {},
              );
            },
          ),
        ),
      ),
    );
    final titleFinder = find.text(title);
    // The test font is far wider than the real one, so assert on structure:
    // the title owns the full text column and the value sits below it rather
    // than squeezing the title beside it.
    final value = find.text('Aus');
    expect(tester.getSize(titleFinder).width, greaterThan(200));
    expect(
      tester.getTopLeft(value).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(titleFinder).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('action chooser descriptions wrap instead of clipping', (
    tester,
  ) async {
    await narrow(tester);
    final f = (await tester.runAsync(SessionFixture.create))!;
    addTearDown(f.dispose);
    f.input.displayName = 'Beach_day.mov';
    await tester.runAsync(() => f.session.acquire(InputKind.files));
    await tester.pumpWidget(
      _app(SourcePage(loadSession: () async => f.session)),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final more = find.text(
      'Prüfen Sie Ihre Bearbeitungen und konvertieren Sie dann mit Standardqualität in MP4.',
    );
    await Scrollable.ensureVisible(tester.element(more));
    await tester.pump(const Duration(milliseconds: 500));
    expect(more, findsOneWidget);
    final box = tester.getRect(more);
    expect(box.right, lessThanOrEqualTo(360));
    expect(box.width, greaterThan(150));
    expect(box.height, greaterThan(40), reason: "wrapped onto several lines");
    expect(tester.takeException(), isNull);
  });
}
