import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/platform/processing_lifecycle.dart';
import 'package:video_converter/platform/processing_notification_controls.dart';
import 'package:video_converter/platform/processing_notifications.dart';

import 'support/session_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'permission is user initiated, denial stays optional and busy disables actions',
    (tester) async {
      final platform = NotificationFake(
        ProcessingNotificationAccess.permissionRequired,
      );
      Widget app(bool enabled) => MaterialApp(
        home: Scaffold(
          body: ProcessingNotificationControls(
            platform: platform,
            enabled: enabled,
          ),
        ),
      );
      await tester.pumpWidget(app(true));
      await tester.pumpAndSettle();
      expect(platform.requests, 0);
      expect(platform.settings, 0);
      expect(find.textContaining('Conversion still works'), findsOneWidget);
      await tester.tap(find.text('Allow notifications'));
      await tester.pumpAndSettle();
      expect(platform.requests, 1);
      expect(find.text('Notification settings'), findsOneWidget);
      expect(find.textContaining('notifications are off'), findsOneWidget);
      await tester.pumpWidget(app(false));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Allow notifications'));
      await tester.tap(find.text('Notification settings'));
      await tester.pumpAndSettle();
      expect(platform.requests, 1);
      expect(platform.settings, 0);
    },
  );

  testWidgets(
    'settings changes refresh on resume without requesting permission',
    (tester) async {
      final platform = NotificationFake(ProcessingNotificationAccess.disabled);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProcessingNotificationControls(platform: platform),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Allow notifications'), findsNothing);
      await tester.tap(find.text('Notification settings'));
      await tester.pumpAndSettle();
      expect(platform.settings, 1);
      platform.access = ProcessingNotificationAccess.enabled;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Processing notifications are on.'), findsOneWidget);
      expect(platform.requests, 0);
    },
  );

  testWidgets(
    'compact row defers permission, updates its sheet and honors busy changes',
    (tester) async {
      final platform = NotificationFake(
        ProcessingNotificationAccess.permissionRequired,
      );
      Widget app(bool enabled) => MaterialApp(
        home: Scaffold(
          body: ProcessingNotificationControls(
            compact: true,
            platform: platform,
            enabled: enabled,
          ),
        ),
      );
      await tester.pumpWidget(app(true));
      await tester.pumpAndSettle();
      expect(find.text('Off'), findsOneWidget);
      expect(find.text('Allow notifications'), findsNothing);
      expect(platform.requests, 0);
      await tester.tap(find.text('Processing notifications'));
      await tester.pumpAndSettle();
      expect(platform.requests, 0);
      await tester.pumpWidget(app(false));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Allow notifications'));
      expect(platform.requests, 0);
      await tester.pumpWidget(app(true));
      await tester.pumpAndSettle();
      platform.access = ProcessingNotificationAccess.enabled;
      await tester.tap(find.text('Allow notifications'));
      await tester.pumpAndSettle();
      expect(platform.requests, 1);
      expect(find.text('Processing notifications are on.'), findsOneWidget);
      await tester.tap(find.text('Notification settings'));
      await tester.pumpAndSettle();
      expect(platform.settings, 1);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.text('On'), findsOneWidget);
    },
  );

  testWidgets('unsupported compact controls leave no row or divider', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessingNotificationControls(
            compact: true,
            platform: NotificationFake(
              ProcessingNotificationAccess.notApplicable,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Processing notifications'), findsNothing);
    expect(find.byType(Divider), findsNothing);
  });

  group('product operation ownership', () {
    late SessionFixture fixture;
    setUp(() async => fixture = await SessionFixture.create());
    tearDown(() => fixture.dispose());

    for (final compact in [false, true]) {
      testWidgets(
        'permission holds owner and a stale busy action is refused (compact: $compact)',
        (tester) async {
          final platform = NotificationFake(
            ProcessingNotificationAccess.permissionRequired,
          );
          final decision = Completer<void>();
          var ownerHeld = false;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ProcessingNotificationControls(
                  compact: compact,
                  platform: platform,
                  runAction: (action) => fixture.session.withAppTools(() async {
                    ownerHeld = fixture.session.isBusy;
                    await decision.future;
                    await action();
                  }),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (compact) {
            await tester.tap(find.text('Processing notifications'));
            await tester.pumpAndSettle();
          }
          await tester.tap(find.text('Allow notifications'));
          await tester.pump();
          expect(ownerHeld, isTrue);
          expect(fixture.session.isBusy, isTrue);
          var overlapped = false;
          await fixture.session.withAppTools(() async => overlapped = true);
          expect(overlapped, isFalse);
          expect(platform.requests, 0);
          decision.complete();
          await tester.pumpAndSettle();
          expect(platform.requests, 1);
          expect(fixture.session.isBusy, isFalse);

          final competing = Completer<void>();
          final lease = fixture.session.withAppTools(() => competing.future);
          // This control still has an enabled snapshot. The owner must recheck.
          await tester.tap(find.text('Notification settings'));
          await tester.pumpAndSettle();
          expect(platform.settings, 0);
          competing.complete();
          await lease;
        },
      );
    }
  });

  test('iOS does not invoke Android permission methods', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('test/ios-notifications');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const platform = NativeProcessingNotifications(channel: channel);
    expect(await platform.status(), ProcessingNotificationAccess.notApplicable);
    expect(
      await platform.request(),
      ProcessingNotificationAccess.notApplicable,
    );
    await platform.openSettings();
    expect(calls, 0);
  });

  test('notification calls preserve the active lease stop listener', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('test/lease-and-notifications');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final methods = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      return switch (call.method) {
        'begin' => 'foregroundService',
        'notificationStatus' => 'permissionRequired',
        'requestNotifications' => 'enabled',
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final lease = NativeProcessingLifecycle(channel: channel);
    ProcessingStop? stopped;
    await lease.begin('notification-token-123', (reason) => stopped = reason);
    const platform = NativeProcessingNotifications(channel: channel);
    expect(
      await platform.status(),
      ProcessingNotificationAccess.permissionRequired,
    );
    expect(methods, ['begin', 'notificationStatus']);
    expect(await platform.request(), ProcessingNotificationAccess.enabled);
    await platform.openSettings();
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        const MethodCall('stop', {
          'token': 'notification-token-123',
          'reason': 'canceled',
        }),
      ),
      (_) {},
    );
    expect(stopped, ProcessingStop.canceled);
    await lease.finish('notification-token-123', success: false);
  });
}

class NotificationFake implements ProcessingNotifications {
  NotificationFake(this.access);
  ProcessingNotificationAccess access;
  int requests = 0, settings = 0;
  @override
  Future<ProcessingNotificationAccess> status() async => access;
  @override
  Future<ProcessingNotificationAccess> request() async {
    requests++;
    return access;
  }

  @override
  Future<void> openSettings() async {
    settings++;
  }
}
