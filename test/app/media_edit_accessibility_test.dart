import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/app_theme.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/trim_timeline.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/native_ui_ids.dart';
import 'package:video_converter/shared/widgets/media_edit_summary.dart';

void main() {
  final pixel = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGMQ0bD5DwACRAF4aig0hQAAAABJRU5ErkJggg==',
  );
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'edit controls and six frames at 200% $platform $brightness',
        (tester) async {
          tester.view.physicalSize = const Size(320, 640);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final semantics = tester.ensureSemantics();
          var edits = const MediaEdits();
          Duration? sought;
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.forBrightness(brightness)
                  .copyWith(platform: platform),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: Scaffold(
                body: StatefulBuilder(
                  builder: (context, setState) => ListView(
                    padding: const EdgeInsets.all(24),
                    children: [
                      TrimStrip(
                        frames: List.filled(6, pixel),
                        duration: const Duration(seconds: 12),
                        value: const MediaEdits(),
                        onChanged: null,
                        showHandles: false,
                        position: const Duration(seconds: 2),
                        onSeek: (at) => sought = at,
                      ),
                      MediaEditControls(
                        inputAttempt: 'contrast-regression',
                        duration: const Duration(seconds: 12),
                        value: edits,
                        onChanged: (value) => setState(() => edits = value),
                      ),
                      MediaEditSummary(edits: edits),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          // The playhead is a labeled semantic slider on the frame strip.
          final playhead = find.semantics.byLabel('Playback position');
          expect(playhead, findsOne);
          expect(find.byKey(const ValueKey('preview-frame-5')), findsOneWidget);
          tester.semantics.increase(playhead);
          expect(sought, const Duration(seconds: 3));
          tester.semantics.decrease(playhead);
          expect(sought, const Duration(seconds: 1));
          // Trim handles on the editor's own strip are semantic sliders too.
          final startHandle = find.semantics.byLabel('Trim start');
          expect(startHandle, findsOne);
          tester.semantics.increase(startHandle);
          await tester.pumpAndSettle();
          expect(edits.trimStart, const Duration(seconds: 1));
          tester.semantics.decrease(startHandle);
          await tester.pumpAndSettle();
          expect(edits.isIdentity, isTrue);
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(
            tester,
            meetsGuideline(
              platform == TargetPlatform.android
                  ? androidTapTargetGuideline
                  : iOSTapTargetGuideline,
            ),
          );
          final reset = find.widgetWithText(TextButton, 'Reset edits');
          Future<void> auditReset({required bool enabled}) async {
            await tester.ensureVisible(reset);
            await tester.pumpAndSettle();
            expect(tester.widget<TextButton>(reset).onPressed != null, enabled);
            final data = tester
                .getSemantics(
                  find.bySemanticsIdentifier(
                    NativeUiIds.inputEdit('contrast-regression', 'reset'),
                  ),
                )
                .getSemanticsData();
            expect(
              data.flagsCollection.isEnabled,
              enabled ? ui.Tristate.isTrue : ui.Tristate.isFalse,
            );
            // Exercise rendered, merged native semantics without exempting the
            // disabled label from the original contrast guideline.
            await expectLater(tester, meetsGuideline(textContrastGuideline));
          }

          await auditReset(enabled: false);
          await tester.tap(reset);
          expect(edits.isIdentity, isTrue);
          for (final label in [
            'Rotate',
            'Flip horizontal',
            'Flip vertical',
            'No sound',
          ]) {
            await tester.scrollUntilVisible(
              find.text(label),
              160,
              scrollable: find.byType(Scrollable).first,
            );
            await tester.ensureVisible(find.text(label));
            await tester.pumpAndSettle();
            await tester.tap(find.text(label));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
            await expectLater(
              tester,
              meetsGuideline(
                platform == TargetPlatform.android
                    ? androidTapTargetGuideline
                    : iOSTapTargetGuideline,
              ),
            );
            await expectLater(tester, meetsGuideline(textContrastGuideline));
          }
          expect(
            edits,
            const MediaEdits(
              quarterTurns: 1,
              flipHorizontal: true,
              flipVertical: true,
              mute: true,
            ),
          );
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('trim-start')),
            -160,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.ensureVisible(find.byKey(const ValueKey('trim-start')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('trim-start')));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), '0.125');
          await tester.ensureVisible(find.text('Apply'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Apply'));
          await tester.pumpAndSettle();
          expect(edits.trimStart, const Duration(milliseconds: 125));
          await auditReset(enabled: true);
          await tester.tap(reset);
          await tester.pumpAndSettle();
          expect(edits.isIdentity, isTrue);
          await auditReset(enabled: false);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          semantics.dispose();
        },
      );
    }
  }
}
