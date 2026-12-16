import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/app_theme.dart';
import 'package:video_converter/features/settings/settings_page.dart';
import 'package:video_converter/platform/processing_notification_controls.dart';
import 'package:video_converter/platform/processing_notifications.dart';
import 'package:video_converter/shared/widgets/settings_row.dart';

import '../processing_notifications_test.dart' show NotificationFake;

void main() {
  testWidgets('grouped settings preserves every destination and optional Pro', (
    tester,
  ) async {
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.forBrightness(Brightness.light),
        home: Scaffold(
          appBar: AppBar(title: const Text('Settings')),
          body: SettingsPage(
            showPro: true,
            onPro: () => opened.add('pro'),
            onStorage: () => opened.add('storage'),
            onHelp: () => opened.add('help'),
            onSupportReport: () => opened.add('report'),
            onPrivacy: () => opened.add('privacy'),
          ),
        ),
      ),
    );
    for (final label in [
      'ClipSail Pro',
      'App storage',
      'Help topics',
      'Create support report',
      'Privacy',
    ]) {
      final row = find.widgetWithText(SettingsRow, label);
      await tester.scrollUntilVisible(row, 160);
      await tester.pumpAndSettle();
      await tester.tap(row);
    }
    expect(opened, ['pro', 'storage', 'help', 'report', 'privacy']);
    expect(find.text('Simple by design'), findsNothing);
    expect(find.text('Your originals stay yours'), findsNothing);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'settings fits small phones with large text in ${brightness.name}',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final semantics = tester.ensureSemantics();

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.forBrightness(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: Scaffold(
              body: SettingsPage(
                showPro: true,
                onPro: () {},
                onStorage: () {},
                onHelp: () {},
                onPrivacy: () {},
                onSupportReport: () {},
                processingNotifications: ProcessingNotificationControls(
                  compact: true,
                  platform: NotificationFake(
                    ProcessingNotificationAccess.disabled,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Processing notifications'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Processing notifications'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Conversion still works'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await tester.tap(find.byTooltip('Close'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Privacy'), 180);
        await tester.pumpAndSettle();
        semantics.dispose();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('unavailable actions explain their state and remain disabled', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SettingsPage(storageUnavailable: true)),
      ),
    );
    expect(find.text('ClipSail Pro'), findsNothing);
    expect(find.textContaining('Storage could not be loaded'), findsOneWidget);
    expect(
      find.textContaining('Available after saved jobs load'),
      findsOneWidget,
    );
    final handle = tester.ensureSemantics();

    expect(
      tester
          .getSemantics(find.text('App storage'))
          .getSemanticsData()
          .flagsCollection
          .isEnabled,
      Tristate.isFalse,
    );
    expect(
      tester
          .getSemantics(find.text('Create support report'))
          .getSemanticsData()
          .flagsCollection
          .isEnabled,
      Tristate.isFalse,
    );
    handle.dispose();
  });
}
