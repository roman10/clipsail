import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/diagnostics/diagnostic_page.dart';
import 'package:video_converter/diagnostics/diagnostic_report.dart';
import 'package:video_converter/features/help/help_page.dart';
import 'package:video_converter/features/help/privacy_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/platform/file_types.dart';
import 'package:video_converter/shared/widgets/settings_row.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture f;
  var ownedByApp = false;
  setUp(() async {
    f = await SessionFixture.create();
    ownedByApp = false;
  });
  tearDown(() => f.dispose(disposeSession: !ownedByApp));

  Future<void> drain(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(
      done(),
      isTrue,
      reason: tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .join(' | '),
    );
  }

  Future<void> mount(WidgetTester tester) async {
    ownedByApp = true;
    await tester.pumpWidget(ConverterApp(loadSession: () async => f.session));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
  }

  Future<void> preview(WidgetTester tester) async {
    await mount(tester);
    await tester.scrollUntilVisible(
      find.text('Create support report'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Create support report'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create support report'));
    await drain(
      tester,
      () => find.byType(DiagnosticPage).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
  }

  const reviewed = ' \n{ "reviewed": "妈妈", "keep": true }\n';

  testWidgets(
    'Help and Privacy remain available after session failure without report preparation or file actions',
    (tester) async {
      await tester.pumpWidget(
        ConverterApp(
          loadSession: () async => throw StateError('Unavailable storage'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      final support = tester.widget<SettingsRow>(
        find.ancestor(
          of: find.text('Create support report'),
          matching: find.byType(SettingsRow),
        ),
      );
      expect(support.onTap, isNull);
      await tester.tap(find.text('Help and support'));
      await tester.pumpAndSettle();
      expect(find.byType(HelpPage), findsOneWidget);
      await tester.tap(find.text('Supported media'));
      await tester.pumpAndSettle();
      expect(find.textContaining('MP4, MOV, MKV, WebM and AVI'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Privacy'));
      await tester.pumpAndSettle();
      expect(find.byType(PrivacyPage), findsOneWidget);
      expect(find.textContaining('does not upload your media'), findsOneWidget);
    },
  );

  testWidgets(
    'Help opened during startup enables report creation when the same session load completes',
    (tester) async {
      final ready = Completer<SessionFixture>();
      ownedByApp = false;
      await tester.pumpWidget(
        ConverterApp(loadSession: () async => (await ready.future).session),
      );
      await tester.tap(find.text('Settings'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Help and support'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final action = find.widgetWithText(FilledButton, 'Create support report');
      await tester.scrollUntilVisible(
        action,
        180,
        scrollable: find
            .descendant(
              of: find.byType(HelpPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );

      expect(tester.widget<FilledButton>(action).onPressed, isNull);
      ownedByApp = true;
      ready.complete(f);
      await drain(
        tester,
        () => tester.widget<FilledButton>(action).onPressed != null,
      );
      expect(find.byType(HelpPage), findsOneWidget);
      expect(f.platform.shareCount + f.platform.chooseCount, 0);
    },
  );

  testWidgets(
    'Help shows actual supplied version, publisher and explicit copy-only support contact',
    (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: HelpPage(
            loadEnvironment: () async =>
                const DiagnosticEnvironment('ios', '17.0', '1.2.3', '45'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Copy support email'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Copy support email'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy support email'));
      await tester.pumpAndSettle();
      expect(copied, 'hello@clipsail.app');
      await tester.scrollUntilVisible(
        find.text('Publisher: roman10'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Version 1.2.3 · Build 45'), findsOneWidget);
      expect(f.platform.shareCount, 0);
      expect(f.platform.chooseCount, 0);
    },
  );

  testWidgets(
    'support preview serializes app tools, creates no export and leaves source untouched',
    (tester) async {
      await tester.runAsync(() => f.session.acquire(InputKind.files));
      final input = f.session.source!.input.file;
      final before = await tester.runAsync(input.readAsBytes);
      await preview(tester);
      expect(f.session.isBusy, isTrue);
      await tester.runAsync(() => f.session.acquire(InputKind.files));
      expect(f.input.acquireCount, 1);
      final reports = Directory('${f.root.path}/diagnostics');
      expect(
        await tester.runAsync(
          () async => !await reports.exists() || await reports.list().isEmpty,
        ),
        isTrue,
      );
      expect(f.platform.chooseCount, 0);
      expect(f.platform.shareCount, 0);
      expect(f.platform.writeCount, 0);
      expect(f.engine.audioCount + f.engine.videoCount, 0);
      expect(await tester.runAsync(input.readAsBytes), before);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(f.session.isBusy, isFalse);
    },
  );

  testWidgets(
    'product support save exports exactly the edited UTF-8 text without encoding',
    (tester) async {
      List<int>? exported;
      await preview(tester);
      f.platform.onWrite = () async {
        final dirs = await Directory('${f.root.path}/diagnostics')
            .list()
            .where(
              (e) =>
                  e is Directory &&
                  e.path.split('/').last.startsWith('report-'),
            )
            .toList();
        expect(dirs.length, 1);
        exported = await File('${dirs.single.path}/diagnostics.json')
            .readAsBytes();
      };
      await tester.enterText(
        find.byKey(const Key('diagnostic-editor')),
        reviewed,
      );
      await tester.ensureVisible(find.text('Save reviewed report'));
      await tester.runAsync(
        () => tester.tap(find.text('Save reviewed report')),
      );
      await drain(
        tester,
        () => find.text('Report saved and verified.').evaluate().isNotEmpty,
      );
      expect(exported, utf8.encode(reviewed));
      expect(f.platform.writeCount, 1);
      expect(f.engine.audioCount + f.engine.videoCount, 0);
    },
  );

  testWidgets(
    'share cancellation retains exact report, freezes edits and does not replay after returning',
    (tester) async {
      final held = Completer<void>();
      f.platform.onShare = () => held.future;
      f.platform.shareOutcome = FileActionOutcome.canceled;
      await preview(tester);
      await tester.enterText(
        find.byKey(const Key('diagnostic-editor')),
        reviewed,
      );
      await tester.ensureVisible(find.text('Share reviewed report'));
      await tester.runAsync(
        () => tester.tap(find.text('Share reviewed report')),
      );
      await drain(tester, () => f.platform.shareCount == 1);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('diagnostic-editor')))
            .enabled,
        isFalse,
      );
      await tester.runAsync(
        () => f.session.withStorage(
          () async => fail('Competing storage route entered'),
        ),
      );
      held.complete();
      await drain(
        tester,
        () => find
            .textContaining('Report action canceled.')
            .evaluate()
            .isNotEmpty,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Create support report'));
      await tester.tap(find.text('Create support report'));
      await drain(
        tester,
        () => find.byType(DiagnosticPage).evaluate().isNotEmpty,
      );
      expect(f.platform.shareCount, 1);
      expect(f.platform.chooseCount, 0);
      final dirs = await tester.runAsync(
        () => Directory('${f.root.path}/diagnostics')
            .list()
            .where(
              (e) =>
                  e is Directory &&
                  e.path.split('/').last.startsWith('report-'),
            )
            .toList(),
      );
      expect(
        await tester.runAsync(
          () => File('${dirs!.single.path}/diagnostics.json').readAsBytes(),
        ),
        utf8.encode(reviewed),
      );
    },
  );

  testWidgets('engine fact failure still provides a usable local preview', (
    tester,
  ) async {
    f.engine.onInitialize = () async =>
        throw StateError('Private native output must not appear');
    await preview(tester);
    final body = tester
        .widget<TextField>(find.byKey(const Key('diagnostic-editor')))
        .controller!
        .text;
    expect((jsonDecode(body) as Map)['engine'], {'status': 'unavailable'});
    expect(body, isNot(contains('Private native output')));
    expect(f.platform.chooseCount + f.platform.shareCount, 0);
  });

  testWidgets(
    'preparation failure retains earlier files and releases app tools owner',
    (tester) async {
      final blocked = File('${f.root.path}/diagnostics');
      await tester.runAsync(() => blocked.writeAsString('preserve this file'));
      await mount(tester);
      await tester.ensureVisible(find.text('Create support report'));
      await tester.tap(find.text('Create support report'));
      await drain(
        tester,
        () => find
            .textContaining('The support report could not be prepared.')
            .evaluate()
            .isNotEmpty,
      );
      expect(find.byType(DiagnosticPage), findsNothing);
      expect(f.session.isBusy, isFalse);
      expect(await tester.runAsync(blocked.readAsString), 'preserve this file');
      expect(f.platform.chooseCount + f.platform.shareCount, 0);
    },
  );

  testWidgets(
    'small-phone support editor and export choices remain reachable at 200 percent text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await preview(tester);
      for (final label in ['Save reviewed report', 'Share reviewed report']) {
        // Scroll the outer page at its margin; dragging inside the JSON editor
        // intentionally scrolls that editor's own text.
        for (var i = 0; i < 50 && find.text(label).evaluate().isEmpty; i++) {
          final view = tester.getRect(
            find.descendant(
              of: find.byType(DiagnosticPage),
              matching: find.byType(ListView),
            ),
          );
          await tester.dragFrom(
            Offset(view.right - 4, view.bottom - 80),
            const Offset(0, -180),
          );
          await tester.pumpAndSettle();
        }
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        expect(tester.getRect(find.text(label)).center.dy, lessThan(640));
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'small-phone Help and Privacy keep contact and actions reachable at 200 percent text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        MaterialApp(
          home: HelpPage(
            loadEnvironment: () async =>
                const DiagnosticEnvironment('ios', '17.0', '1.0', '1'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Read privacy details'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Read privacy details'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read privacy details'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Contact'),
        180,
        maxScrolls: 100,
        scrollable: find
            .descendant(
              of: find.byType(PrivacyPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.textContaining('hello@clipsail.app'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
