import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/compression_choices.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/native_ui_ids.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/inputs/input_types.dart';

import 'support/session_fixture.dart';
import 'support/widget_session_disposal.dart';

SemanticsNode identified(WidgetTester tester, String id) {
  final finder = find.bySemanticsIdentifier(id);
  expect(finder, findsOneWidget);
  final node = tester.getSemantics(finder);
  expect(node.getSemanticsData().identifier, id);
  return node;
}

void semanticTap(SemanticsNode node) {
  expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
  node.owner!.performAction(node.id, SemanticsAction.tap);
}

void main() {
  const attempt = 'actual.input/receipt%1';
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final width in [280.0, 400.0]) {
      testWidgets(
        '$platform width$width input quality IDs own one selected action',
        (tester) async {
          var quality = CompressionPreset.balanced;
          var changes = 0;
          var enabled = true;
          late StateSetter changeState;
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: width,
                    child: StatefulBuilder(
                      builder: (context, setState) {
                        changeState = setState;
                        return CompressionChoices(
                          inputAttempt: attempt,
                          value: quality,
                          onChanged: enabled
                              ? (next) => setState(() {
                                  quality = next;
                                  changes++;
                                })
                              : null,
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          );
          for (final preset in CompressionPreset.values) {
            final node = identified(
              tester,
              NativeUiIds.inputQuality(attempt, preset.name),
            );
            expect(node.getSemanticsData().label, contains(preset.label));
            expect(
              node.getSemanticsData().flagsCollection.isEnabled,
              Tristate.isTrue,
            );
            expect(
              node.getSemanticsData().flagsCollection.isSelected,
              preset == quality ? Tristate.isTrue : Tristate.isFalse,
            );
            expect(
              node.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
            );
          }
          semanticTap(
            identified(
              tester,
              NativeUiIds.inputQuality(attempt, 'higherQuality'),
            ),
          );
          await tester.pumpAndSettle();
          expect(quality, CompressionPreset.higherQuality);
          expect(changes, 1);
          expect(
            identified(
              tester,
              NativeUiIds.inputQuality(attempt, 'higherQuality'),
            ).getSemanticsData().flagsCollection.isSelected,
            Tristate.isTrue,
          );
          changeState(() => enabled = false);
          await tester.pumpAndSettle();
          for (final preset in CompressionPreset.values) {
            final node = identified(
              tester,
              NativeUiIds.inputQuality(attempt, preset.name),
            );
            expect(
              node.getSemanticsData().flagsCollection.isEnabled,
              Tristate.isFalse,
            );
            expect(
              node.getSemanticsData().hasAction(SemanticsAction.tap),
              isFalse,
            );
          }
          expect(changes, 1);
          expect(
            find.bySemanticsIdentifier(
              NativeUiIds.inputQuality('other', 'higherQuality'),
            ),
            findsNothing,
          );
        },
      );
    }
    for (final selected in [false, true]) {
      testWidgets(
        '$platform Source single picker IDs reviewed=$selected are actual actions',
        (tester) async {
          tester.view.physicalSize = const Size(500, 1800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final fixture = (await tester.runAsync(SessionFixture.create))!;
          addTearDown(() => disposeWidgetSession(tester, fixture));
          if (selected) {
            await tester.runAsync(
              () => fixture.session.acquire(InputKind.files),
            );
          }
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: SourcePage(loadSession: () async => fixture.session),
            ),
          );
          await tester.pumpAndSettle();
          if (selected) {
            // A reviewed file leads to the chooser; the pickers live in Replace.
            await tester.tap(find.text('Replace'));
            await tester.pumpAndSettle();
          }
          for (final id in [
            NativeUiIds.sourceChoosePhotos,
            NativeUiIds.sourceChooseFile,
          ]) {
            await tester.ensureVisible(find.bySemanticsIdentifier(id));
            await tester.pumpAndSettle();
            final data = identified(tester, id).getSemanticsData();
            expect(data.hasAction(SemanticsAction.tap), isTrue);
            expect(data.flagsCollection.isEnabled, Tristate.isTrue);
          }
          // Query only: no provider entry/import is performed by this regression.
          expect(fixture.session.jobs.records, isEmpty);
        },
      );
    }
    testWidgets(
      '$platform input flip IDs retain actual selected and busy state',
      (tester) async {
        tester.view.physicalSize = const Size(500, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var edits = const MediaEdits();
        var changes = 0;
        var enabled = true;
        late StateSetter changeState;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  changeState = setState;
                  return MediaEditControls(
                    inputAttempt: attempt,
                    duration: const Duration(seconds: 30),
                    value: edits,
                    onChanged: enabled
                        ? (next) => setState(() {
                            edits = next;
                            changes++;
                          })
                        : null,
                  );
                },
              ),
            ),
          ),
        );
        for (final edit in ['flip-horizontal', 'flip-vertical']) {
          final node = identified(tester, NativeUiIds.inputEdit(attempt, edit));
          expect(
            node.getSemanticsData().flagsCollection.isSelected,
            Tristate.isFalse,
          );
          semanticTap(node);
          await tester.pumpAndSettle();
          expect(
            identified(
              tester,
              NativeUiIds.inputEdit(attempt, edit),
            ).getSemanticsData().flagsCollection.isSelected,
            Tristate.isTrue,
          );
        }
        expect(edits.flipHorizontal && edits.flipVertical, isTrue);
        expect(changes, 2);
        expect(edits.trimStart, Duration.zero);
        expect(edits.quarterTurns, 0);
        changeState(() => enabled = false);
        await tester.pumpAndSettle();
        for (final edit in ['flip-horizontal', 'flip-vertical']) {
          final node = identified(tester, NativeUiIds.inputEdit(attempt, edit));
          expect(
            node.getSemanticsData().flagsCollection.isEnabled,
            Tristate.isFalse,
          );
          expect(
            node.getSemanticsData().flagsCollection.isSelected,
            Tristate.isTrue,
          );
          expect(
            node.getSemanticsData().hasAction(SemanticsAction.tap),
            isFalse,
          );
        }
        expect(
          find.bySemanticsIdentifier(
            NativeUiIds.inputEdit('other', 'flip-horizontal'),
          ),
          findsNothing,
        );
      },
    );
  }
  testWidgets('unowned editor publishes no fabricated input IDs', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaEditControls(
            duration: const Duration(seconds: 30),
            value: const MediaEdits(),
            onChanged: (_) {},
          ),
        ),
      ),
    );
    expect(
      find.bySemanticsIdentifier(
        NativeUiIds.inputEdit('pending', 'flip-horizontal'),
      ),
      findsNothing,
    );
    expect(
      find.bySemanticsIdentifier(
        NativeUiIds.input(null, 'edit-flip-horizontal'),
      ),
      findsNothing,
    );
  });
}
