import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/trim_timeline.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/media_edit_labels.dart';
import 'package:video_converter/shared/native_ui_ids.dart';

void main() {
  test('short times use whole seconds, with hours when needed', () {
    expect(shortTime(Duration.zero), '0:00');
    expect(shortTime(const Duration(milliseconds: 12999)), '0:12');
    expect(shortTime(const Duration(minutes: 2, seconds: 8)), '2:08');
    expect(
      shortTime(const Duration(hours: 1, minutes: 2, seconds: 3)),
      '1:02:03',
    );
  });

  const duration = Duration(seconds: 10);
  const transforms = MediaEdits(quarterTurns: 1, mute: true);

  Future<void> pump(
    WidgetTester tester, {
    required MediaEdits Function() read,
    required ValueChanged<MediaEdits>? onChanged,
    TargetPlatform platform = TargetPlatform.android,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ListView(
              children: [
                MediaEditControls(
                  inputAttempt: 'trim-attempt',
                  duration: duration,
                  value: read(),
                  onChanged: onChanged == null
                      ? null
                      : (value) => setState(() => onChanged(value)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  // The 400 px strip has a 16 px inset on each side: 368 px for 10 s.
  Offset track(WidgetTester tester, double fraction) {
    final strip = tester.getTopLeft(find.byKey(const ValueKey('trim-range')));
    return strip + Offset(16 + 368 * fraction, 24);
  }

  testWidgets('dragging a handle trims exactly and keeps other edits', (
    tester,
  ) async {
    var edits = transforms;
    await pump(tester, read: () => edits, onChanged: (value) => edits = value);
    await tester.dragFrom(track(tester, 0), const Offset(92, 0));
    await tester.pumpAndSettle();
    expect(edits.trimStart, const Duration(milliseconds: 2500));
    // Moving only the start keeps "to the end of the file".
    expect(edits.trimEnd, isNull);
    expect(edits.quarterTurns, 1);
    expect(edits.mute, isTrue);
    await tester.dragFrom(track(tester, 1), const Offset(-92, 0));
    await tester.pumpAndSettle();
    expect(edits.trimStart, const Duration(milliseconds: 2500));
    expect(edits.trimEnd, const Duration(milliseconds: 7500));
    expect(find.text('0:02'), findsOneWidget);
    expect(find.text('0:07'), findsOneWidget);
    expect(find.text('0:05 kept'), findsOneWidget);
    // A handle cannot pass the other one.
    await tester.dragFrom(track(tester, .25), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(edits.trimStart, lessThan(edits.trimEnd!));
    expect(edits.trimEnd, const Duration(milliseconds: 7500));
    expect(edits.outputDuration(duration), greaterThan(Duration.zero));
  });

  testWidgets('handles are semantic sliders with increase and decrease', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var edits = const MediaEdits();
    await pump(tester, read: () => edits, onChanged: (value) => edits = value);
    final start = find.semantics.byLabel('Trim start');
    final end = find.semantics.byLabel('Trim end');
    expect(start, findsOne);
    expect(end, findsOne);
    final startNode = start.evaluate().single.getSemanticsData();
    expect(startNode.flagsCollection.isSlider, isTrue);
    expect(startNode.value, '0:00');
    expect(startNode.increasedValue, '0:01');
    expect(startNode.hasAction(SemanticsAction.increase), isTrue);
    // Already at zero: nothing to decrease.
    expect(startNode.hasAction(SemanticsAction.decrease), isFalse);
    tester.semantics.increase(start);
    await tester.pumpAndSettle();
    expect(edits.trimStart, const Duration(seconds: 1));
    tester.semantics.decrease(end);
    await tester.pumpAndSettle();
    expect(edits.trimEnd, const Duration(seconds: 9));
    expect(edits.trimStart, const Duration(seconds: 1));
    final endNode = find.semantics
        .byLabel('Trim end')
        .evaluate()
        .single
        .getSemanticsData();
    expect(endNode.value, '0:09');
    expect(endNode.hasAction(SemanticsAction.increase), isTrue);
    // Each slider target is at least 48 dp.
    final rect = find.semantics.byLabel('Trim end').evaluate().single.rect;
    expect(rect.width, greaterThanOrEqualTo(48));
    expect(rect.height, greaterThanOrEqualTo(48));
    semantics.dispose();
  });

  testWidgets('disabled strip publishes no slider actions and ignores drags', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    const edits = MediaEdits(trimStart: Duration(seconds: 2));
    await pump(tester, read: () => edits, onChanged: null);
    final start = find.semantics
        .byLabel('Trim start')
        .evaluate()
        .single
        .getSemanticsData();
    expect(start.flagsCollection.isEnabled, Tristate.isFalse);
    expect(start.hasAction(SemanticsAction.increase), isFalse);
    expect(start.hasAction(SemanticsAction.decrease), isFalse);
    await tester.dragFrom(track(tester, .2), const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('tapping a time opens the precise dialog with the exact value', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var edits = const MediaEdits(
      trimStart: Duration(microseconds: 1250001),
      trimEnd: Duration(microseconds: 8999999),
    );
    final original = edits;
    await pump(tester, read: () => edits, onChanged: (value) => edits = value);
    expect(find.text('0:01'), findsOneWidget);
    expect(find.text('0:08'), findsOneWidget);
    // Milliseconds stay out of the summary line.
    expect(find.textContaining('.250'), findsNothing);
    final startId = find.bySemanticsIdentifier(
      NativeUiIds.inputEdit('trim-attempt', 'trim-start'),
    );
    expect(startId, findsOneWidget);
    // The id and the button merge into one node announcing role and time.
    final startButton = find.semantics.byLabel('Trim start, 0:01');
    expect(startButton, findsOne);
    final startData = startButton.evaluate().single.getSemanticsData();
    expect(startData.flagsCollection.isButton, isTrue);
    expect(find.semantics.byLabel('Trim end, 0:08'), findsOne);
    expect(
      find.bySemanticsIdentifier(
        NativeUiIds.inputEdit('trim-attempt', 'trim-end'),
      ),
      findsOneWidget,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('trim-start'))).height,
      greaterThanOrEqualTo(48),
    );
    await tester.tap(find.byKey(const ValueKey('trim-start')));
    await tester.pumpAndSettle();
    expect(find.text('Trim start'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '1.250001',
    );
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(edits, original);
    await tester.tap(find.byKey(const ValueKey('trim-end')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '8.999999',
    );
    await tester.enterText(find.byType(TextField), '6.5');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(edits.trimEnd, const Duration(milliseconds: 6500));
    expect(edits.trimStart, original.trimStart);
    semantics.dispose();
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('$platform strip and times fit 320 px at 200% text', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      var edits = const MediaEdits();
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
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
                  TrimTimeline(
                    duration: const Duration(hours: 1, minutes: 5),
                    value: edits,
                    onChanged: (value) => setState(() => edits = value),
                    waveform: true,
                    position: const Duration(minutes: 3),
                    onSeek: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('1:05:00'), findsOneWidget);
      expect(find.text('1:05:00 kept'), findsOneWidget);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(
        tester,
        meetsGuideline(
          platform == TargetPlatform.android
              ? androidTapTargetGuideline
              : iOSTapTargetGuideline,
        ),
      );
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      semantics.dispose();
    });
  }
}
