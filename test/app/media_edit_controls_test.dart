import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/configure/trim_timeline.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';
import '../support/media_setup_fixture.dart';

void main() {
  for (final action in [
    'double Apply',
    'submit then retained Apply',
    'double Cancel',
    'Apply then retained Cancel',
    'Cancel then retained Apply',
    'external dismissal then retained Apply',
    'external dismissal then retained Cancel',
  ]) {
    testWidgets('trim dialog $action keeps the owning Setup route', (
      tester,
    ) async {
      final navigator = GlobalKey<NavigatorState>();
      var edits = const MediaEdits(quarterTurns: 1, mute: true);
      var changes = 0;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(body: Text('Home route')),
        ),
      );
      unawaited(
        navigator.currentState!.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              appBar: AppBar(title: const Text('Owning Setup route')),
              body: MediaEditControls(
                duration: const Duration(seconds: 10),
                value: edits,
                onChanged: (value) {
                  edits = value;
                  changes++;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('trim-start')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '1.25');
      final apply = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Apply'))
          .onPressed!;
      final submit = tester
          .widget<TextField>(find.byType(TextField))
          .onSubmitted!;
      final cancel = tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
          .onPressed!;
      // Keep callbacks from the same live dialog. A second event can arrive
      // before the first pop's reverse animation rebuilds or removes its field.
      final applies =
          action == 'double Apply' ||
          action == 'submit then retained Apply' ||
          action == 'Apply then retained Cancel';
      if (action.startsWith('external dismissal')) {
        navigator.currentState!.pop();
        if (action.endsWith('Apply')) {
          apply();
        } else {
          cancel();
        }
      } else if (action == 'Apply then retained Cancel') {
        apply();
        cancel();
      } else if (action == 'Cancel then retained Apply') {
        cancel();
        apply();
      } else if (action == 'double Cancel') {
        cancel();
        cancel();
      } else if (action == 'submit then retained Apply') {
        submit('1.25');
        apply();
      } else {
        apply();
        apply();
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Owning Setup route'), findsOneWidget);
      expect(find.text('Home route'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(navigator.currentState!.canPop(), isTrue);
      expect(changes, applies ? 1 : 0);
      expect(
        edits.trimStart,
        applies ? const Duration(milliseconds: 1250) : Duration.zero,
      );
      expect(edits.quarterTurns, 1);
      expect(edits.mute, isTrue);
    });
  }

  testWidgets('reopening exact trim points does not round the saved range', (
    tester,
  ) async {
    const original = MediaEdits(
      trimStart: Duration(microseconds: 125001),
      trimEnd: Duration(microseconds: 999999),
      quarterTurns: 1,
      mute: true,
    );
    var edits = original;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => MediaEditControls(
              duration: const Duration(microseconds: 1000600),
              value: edits,
              onChanged: (value) => setState(() => edits = value),
            ),
          ),
        ),
      ),
    );
    for (final key in ['trim-start', 'trim-end']) {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(edits, original);
    }
  });

  testWidgets('full-file trim end remains valid at a fractional millisecond', (
    tester,
  ) async {
    const duration = Duration(microseconds: 1000600);
    MediaEdits? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaEditControls(
            duration: duration,
            value: const MediaEdits(),
            onChanged: (value) => selected = value,
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('trim-end')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(selected?.trimEnd, duration);
  });

  testWidgets('exact trim validates range and preserves transform settings', (
    tester,
  ) async {
    var edits = const MediaEdits(quarterTurns: 1, mute: true);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => MediaEditControls(
              duration: const Duration(seconds: 10),
              value: edits,
              onChanged: (value) => setState(() => edits = value),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('trim-start')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '10');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(
      find.text('Start must be before the end and at least zero.'),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), '1.125');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(edits.trimStart, const Duration(milliseconds: 1125));
    expect(edits.quarterTurns, 1);
    expect(edits.mute, isTrue);
    await tester.tap(find.byKey(const ValueKey('trim-end')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '0.5');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(
      find.text('End must be after the start and within the file.'),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), '3.75');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(
      edits.outputDuration(const Duration(seconds: 10)),
      const Duration(milliseconds: 2625),
    );
    await tester.tap(find.text('Reset edits'));
    await tester.pumpAndSettle();
    expect(edits.isIdentity, isTrue);
  });

  testWidgets(
    'audio trim hides visual and mute actions; disabled controls stay inert',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: MediaEditControls(
              duration: Duration(seconds: 10),
              value: MediaEdits(),
              audioOnly: true,
              onChanged: null,
            ),
          ),
        ),
      );
      expect(find.text('Rotate'), findsNothing);
      expect(find.text('No sound'), findsNothing);
      expect(
        tester
            .widget<TextButton>(find.byKey(const ValueKey('trim-start')))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TrimStrip>(find.byKey(const ValueKey('trim-range')))
            .onChanged,
        isNull,
      );
    },
  );

  testWidgets(
    'setup rejects same-frame stale edit snapshot and freezes edits during start',
    (tester) async {
      final fixture = (await tester.runAsync(SessionFixture.create))!;
      addTearDown(fixture.dispose);
      await tester.runAsync(() => fixture.session.acquire(InputKind.files));
      ConversionPlan? started;
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          home: ConfigurePage(
            session: fixture.session,
            onStart: (plan) async {
              started = plan;
              await release.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.widgetWithText(FilledButton, 'Convert to MP4'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      final oldStart = tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Convert to MP4'),
          )
          .onPressed!;
      await tester.scrollUntilVisible(
        find.text('Rotate'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      final controls = tester.widget<MediaEditControls>(
        find.byType(MediaEditControls),
      );
      controls.onChanged!(
        const MediaEdits(
          quarterTurns: 1,
          mute: true,
          trimStart: Duration(seconds: 1),
          trimEnd: Duration(seconds: 4),
        ),
      );
      oldStart();
      expect(started, isNull);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.widgetWithText(FilledButton, 'Convert to MP4'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Convert to MP4'));
      await tester.pumpAndSettle();
      expect(started!.request.edits.quarterTurns, 1);
      expect(started!.request.edits.mute, isTrue);
      expect(started!.request.edits.trimEnd, const Duration(seconds: 4));
      // A retained editor callback cannot mutate the choices during admission.
      controls.onChanged!(const MediaEdits());
      await tester.scrollUntilVisible(
        find.text('Rotate · 90°'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final locked = tester.widget<MediaEditControls>(
        find.byType(MediaEditControls),
      );
      expect(locked.onChanged, isNull);
      expect(locked.value, started!.request.edits);
      release.complete();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );
}
