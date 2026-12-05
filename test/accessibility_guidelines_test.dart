import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/shared/native_ui_ids.dart';

import 'support/accessibility_guidelines.dart';

void main() {
  for (final enabled in [false, true]) {
    testWidgets('merged low contrast control enabled=$enabled', (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              backgroundColor: Colors.white,
              body: Center(
                child: TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xffdddddd),
                    disabledForegroundColor: const Color(0xffdddddd),
                  ),
                  onPressed: enabled ? () {} : null,
                  child: const Text('Low contrast control'),
                ).nativeUiId('contrast.control'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final data = tester
            .getSemantics(find.bySemanticsIdentifier('contrast.control'))
            .getSemanticsData();
        expect(
          data.flagsCollection.isEnabled,
          enabled ? ui.Tristate.isTrue : ui.Tristate.isFalse,
        );
        // Bind the regression to the actual pinned SDK's merged-node behavior.
        expect((await textContrastGuideline.evaluate(tester)).passed, isFalse);
        expect(
          (await enabledTextContrastGuideline.evaluate(tester)).passed,
          !enabled,
        );
      } finally {
        semantics.dispose();
      }
    });
  }

  for (final goodContrast in [false, true]) {
    testWidgets('unspecified enabled state contrast=$goodContrast', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              backgroundColor: Colors.white,
              body: Center(
                child: Text(
                  'Ordinary text',
                  style: TextStyle(
                    color: goodContrast
                        ? Colors.black
                        : const Color(0xffdddddd),
                  ),
                ).nativeUiId('contrast.text'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .getSemantics(find.bySemanticsIdentifier('contrast.text'))
              .getSemanticsData()
              .flagsCollection
              .isEnabled,
          ui.Tristate.none,
        );
        expect(
          (await enabledTextContrastGuideline.evaluate(tester)).passed,
          goodContrast,
        );
      } finally {
        semantics.dispose();
      }
    });
  }
}
