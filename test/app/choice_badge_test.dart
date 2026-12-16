import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/app_theme.dart';
import 'package:video_converter/features/configure/choice_list.dart';
import 'package:video_converter/features/configure/setup_section.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final brightness in Brightness.values) {
      for (final selected in ['balanced', 'wav']) {
        testWidgets(
          '${platform.name} ${brightness.name} badges wrap, speak and contrast '
          'at 320px 200% ($selected selected)',
          (tester) async {
            tester.view.physicalSize = const Size(320, 1200);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            final semantics = tester.ensureSemantics();
            final theme = AppTheme.forBrightness(brightness);
            await tester.pumpWidget(
              MaterialApp(
                theme: theme.copyWith(platform: platform),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: const TextScaler.linear(2)),
                  child: child!,
                ),
                home: Scaffold(
                  body: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: ChoiceList<String>(
                      selected: selected,
                      onChanged: (_) {},
                      items: const [
                        ChoiceItem(
                          value: 'balanced',
                          title: 'Balanced',
                          description: 'Good detail, smaller file',
                          detail: '≈ 1.7 MB',
                          badge: ChoiceBadge.recommended,
                        ),
                        ChoiceItem(
                          value: 'wav',
                          title: 'WAV',
                          description: 'Uncompressed, for editing',
                          detail: '≈ 34.0 MB',
                          icon: Icons.lock_outline,
                          badge: ChoiceBadge.pro,
                        ),
                        ChoiceItem(value: 'plain', title: 'M4A'),
                      ],
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            // The badge sits after the title and joins the row's one label.
            expect(find.text('Recommended'), findsOneWidget);
            expect(find.text('PRO'), findsOneWidget);
            expect(
              find.descendant(
                of: find.byKey(const ValueKey('wav')),
                matching: find.byType(ProBadge),
              ),
              findsOneWidget,
            );
            expect(
              tester.getSemantics(find.byKey(const ValueKey('balanced'))).label,
              'Balanced\nRecommended\nGood detail, smaller file\n≈ 1.7 MB',
            );
            expect(
              tester.getSemantics(find.byKey(const ValueKey('wav'))).label,
              'WAV\nPro\nUncompressed, for editing\n≈ 34.0 MB',
            );
            expect(
              tester.getSemantics(find.byKey(const ValueKey('plain'))).label,
              'M4A',
            );

            // The badge stays within the row instead of clipping off-screen.
            for (final badge in [find.text('Recommended'), find.text('PRO')]) {
              expect(tester.getRect(badge).right, lessThanOrEqualTo(320));
            }
            await expectLater(tester, meetsGuideline(textContrastGuideline));
            semantics.dispose();
          },
        );
      }
    }
  }
}
