import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/storage/storage_page.dart';

import '../support/session_fixture.dart';

void main() {
  test(
    'storage route excludes media commands and releases ownership on failure',
    () async {
      final f = await SessionFixture.create();
      addTearDown(f.dispose);
      final held = Completer<void>();
      final storage = f.session.withStorage(() => held.future);
      expect(f.session.isBusy, isTrue);
      await f.session.acquire(InputKind.files);
      expect(f.input.acquireCount, 0);
      var duplicate = false;
      await f.session.withStorage(() async => duplicate = true);
      expect(duplicate, isFalse);
      // The collector must not deny its own route lease.
      await f.session.maintenance.inventory();
      final failure = expectLater(storage, throwsStateError);
      held.completeError(StateError('Route failed'));
      await failure;
      expect(f.session.isBusy, isFalse);
      await f.session.acquire(InputKind.files);
      expect(f.input.acquireCount, 1);
    },
  );

  test('active acquisition denies storage review', () async {
    final f = await SessionFixture.create();
    addTearDown(f.dispose);
    final held = Completer<bool>();
    f.input.onAcquire = (_, _, _) => held.future;
    final acquisition = f.session.acquire(InputKind.files);
    var entered = false;
    await f.session.withStorage(() async => entered = true);
    expect(entered, isFalse);
    held.complete(false);
    await acquisition;
    expect(f.session.isBusy, isFalse);
  });

  testWidgets(
    'Settings cleanup preserves selected input, cancel retains bytes, and leaving releases owner',
    (tester) async {
      final f = (await tester.runAsync(SessionFixture.create))!;
      await tester.runAsync(() => f.session.acquire(InputKind.files));
      final selected = f.session.source!.input.file;
      final selectedBytes = await tester.runAsync(selected.readAsBytes);
      final unused = File('${f.root.path}/inputs/tone-unused/synthetic.wav');
      await tester.runAsync(() async {
        await unused.parent.create(recursive: true);
        await unused.writeAsBytes([9, 8, 7]);
      });
      await tester.pumpWidget(ConverterApp(loadSession: () async => f.session));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('App storage'));
      for (
        var i = 0;
        i < 100 && find.text('Storage checked.').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(StoragePage), findsOneWidget);
      expect(find.text('Staged inputs'), findsOneWidget);
      expect(f.session.isBusy, isTrue);
      final action = find.text('Clear unused temporary copies');
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep copies'));
      await tester.pumpAndSettle();
      expect(await tester.runAsync(unused.exists), isTrue);
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('Clear copies')));
      await tester.pump(const Duration(milliseconds: 350));
      for (
        var i = 0;
        i < 500 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        find.byType(LinearProgressIndicator),
        findsNothing,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' | '),
      );
      expect(
        find.byType(StoragePage),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' | '),
      );
      expect(
        await tester.runAsync(unused.exists),
        isFalse,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' | '),
      );
      await tester.drag(
        find.descendant(
          of: find.byType(StoragePage),
          matching: find.byType(ListView),
        ),
        const Offset(0, -600),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Cleared 1 temporary copies'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' | '),
      );
      expect(await tester.runAsync(unused.exists), isFalse);
      expect(await tester.runAsync(selected.readAsBytes), selectedBytes);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(f.session.isBusy, isFalse);
      // App owns disposal after mounting.
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => f.dispose(disposeSession: false));
    },
  );
}
