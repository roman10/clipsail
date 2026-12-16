import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/diagnostics/diagnostic_page.dart';
import 'package:video_converter/features/help/contact_support_page.dart';
import 'package:video_converter/features/help/help_page.dart';
import 'package:video_converter/features/help/privacy_page.dart';
import 'package:video_converter/features/settings/open_source_page.dart';
import 'package:video_converter/features/settings/settings_page.dart';
import 'package:video_converter/legal/supplemental_licenses.dart';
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

  Future<void> tapSetting(WidgetTester tester, String name) async {
    final row = find.text(name);
    await tester.scrollUntilVisible(
      row,
      160,
      scrollable: find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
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
    'Help topics, contact, and privacy stay available after session failure',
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
      await tapSetting(tester, 'Help topics');
      expect(find.byType(HelpPage), findsOneWidget);
      await tester.tap(find.text('Supported media'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('MP4, MOV, MKV, WebM and AVI'),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tapSetting(tester, 'Privacy');
      expect(find.byType(PrivacyPage), findsOneWidget);
      expect(find.textContaining('does not upload your media'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tapSetting(tester, 'Contact support');
      expect(find.byType(ContactSupportPage), findsOneWidget);
      expect(find.byType(SelectableText), findsOneWidget);
    },
  );

  testWidgets(
    'Settings enables support reports when the existing startup load completes',
    (tester) async {
      final ready = Completer<SessionFixture>();
      await tester.pumpWidget(
        ConverterApp(loadSession: () async => (await ready.future).session),
      );
      await tester.tap(find.text('Settings'));
      await tester.pump(const Duration(milliseconds: 300));
      final action = find.widgetWithText(SettingsRow, 'Create support report');
      expect(tester.widget<SettingsRow>(action).onTap, isNull);

      ownedByApp = true;
      ready.complete(f);
      await drain(
        tester,
        () => tester.widget<SettingsRow>(action).onTap != null,
      );
      expect(f.platform.shareCount + f.platform.chooseCount, 0);
    },
  );

  testWidgets(
    'Settings shows the installed version and contact copies the support email',
    (tester) async {
      String? copied;
      const media = MethodChannel('video_converter/media_platform');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(media, (call) async {
        if (call.method != 'diagnosticEnvironment') return null;
        return {'osVersion': '17.0', 'appVersion': '1.2.3', 'appBuild': '45'};
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(media, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await mount(tester);
      await tapSetting(tester, 'Contact support');
      expect(find.byType(ContactSupportPage), findsOneWidget);
      await tester.tap(find.text('Copy support email'));
      await tester.pumpAndSettle();
      expect(copied, 'hello@clipsail.app');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.textContaining('Build 45'), 160);
      expect(find.text('Version 1.2.3 · Build 45'), findsOneWidget);
      expect(f.platform.shareCount, 0);
      expect(f.platform.chooseCount, 0);
    },
  );

  testWidgets(
    'Open source links to the public repo and opens the bundled license viewer',
    (tester) async {
      registerSupplementalLicenses();
      const media = MethodChannel('video_converter/media_platform');
      final messenger = tester.binding.defaultBinaryMessenger;
      final urls = <String>[];
      messenger.setMockMethodCallHandler(media, (call) async {
        if (call.method != 'openProjectLink') return null;
        urls.add((call.arguments as Map)['url'] as String);
        return false;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(media, null));

      await mount(tester);
      await tapSetting(tester, 'Open source');
      expect(find.byType(OpenSourcePage), findsOneWidget);
      expect(find.textContaining('Apache License 2.0'), findsOneWidget);
      expect(urls, isEmpty);
      await tester.tap(find.text('View source on GitHub'));
      await tester.pumpAndSettle();
      const repo = 'https://github.com/roman10/clipsail';
      expect(urls, [repo]);
      expect(find.text(repo), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Third-party licenses'));
      await drain(
        tester,
        () => find.text('FFmpegKitNext native libraries').evaluate().isNotEmpty,
      );
      expect(find.byType(LicensePage), findsOneWidget);
      expect(urls, [repo]);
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
    'small-phone Settings keeps privacy reachable at 200 percent text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await mount(tester);
      await tapSetting(tester, 'Privacy');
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
