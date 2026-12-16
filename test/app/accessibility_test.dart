import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:video_converter/app/app_theme.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/diagnostics/diagnostic_controller.dart';
import 'package:video_converter/diagnostics/diagnostic_page.dart';
import 'package:video_converter/diagnostics/diagnostic_store.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/help/contact_support_page.dart';
import 'package:video_converter/features/help/help_page.dart';
import 'package:video_converter/features/help/privacy_page.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/features/library/library_page.dart';
import 'package:video_converter/features/queue/shell_queue_page.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/features/settings/open_source_page.dart';
import 'package:video_converter/features/settings/settings_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/platform/processing_notifications.dart';
import 'package:video_converter/platform/processing_notification_controls.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/storage/storage_page.dart';

import '../support/session_fixture.dart';
import '../support/media_setup_fixture.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_app.dart';

void main() {
  testWidgets(
    'Library first-run tasks expose buttons with semantic activation',
    (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          ConverterApp(
            loadSession: () async =>
                throw StateError('unavailable for this test'),
          ),
        );
        await tester.pumpAndSettle();
        // A failed load is an error state, not onboarding.
        expect(find.text('Add your first video'), findsNothing);
        final retry = tester.getSemantics(find.text('Try again'));
        expect(retry.getSemanticsData().flagsCollection.isButton, isTrue);
        expect(retry.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
        tester.semantics.tap(
          find.semantics.byLabel(RegExp('^Convert something new')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Files'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('File access could not be prepared.'),
          findsOneWidget,
        );
        await tester.pumpWidget(const MaterialApp(home: PrivacyPage()));
        await tester.pumpAndSettle();
        expect(
          tester
              .getSemantics(find.text('Processing stays on your device'))
              .getSemanticsData()
              .label,
          'Processing stays on your device',
          reason:
              'A navigable heading must be separate from its body paragraph',
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        handle.dispose();
      }
    },
  );

  group('core screen accessibility matrix', () {
    late SessionFixture fixture;
    setUp(() async => fixture = await SessionFixture.create());
    tearDown(() => fixture.dispose());

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      for (final brightness in Brightness.values) {
        for (final small in [true, false]) {
          testWidgets(
            '$platform $brightness ${small ? '320x640 at 200%' : '430x932'}',
            (tester) async {
              tester.view.physicalSize = small
                  ? const Size(320, 640)
                  : const Size(430, 932);
              tester.view.devicePixelRatio = 1;
              tester.platformDispatcher.textScaleFactorTestValue = small
                  ? 2
                  : 1;
              addTearDown(tester.view.resetPhysicalSize);
              addTearDown(tester.view.resetDevicePixelRatio);
              addTearDown(
                tester.platformDispatcher.clearTextScaleFactorTestValue,
              );
              final handle = tester.ensureSemantics();
              try {
                final theme = AppTheme.forBrightness(brightness)
                    .copyWith(platform: platform);

                Future<void> settle() async {
                  for (var i = 0; i < 200; i++) {
                    await tester.runAsync(
                      () =>
                          Future<void>.delayed(const Duration(milliseconds: 5)),
                    );
                    await tester.pump(const Duration(milliseconds: 20));
                    if (!tester.binding.hasScheduledFrame) return;
                  }
                  fail('The page did not become idle');
                }

                Future<void> mount(Widget page) async {
                  final app = MaterialApp(
                    key: UniqueKey(),
                    theme: theme,
                    home: page,
                  );
                  if (page is ConfigurePage || page is AudioConfigurePage) {
                    await pumpMediaSetup(tester, fixture.session, app);
                  } else {
                    await tester.pumpWidget(app);
                  }
                  // Result/storage pages perform real private-file reads in this
                  // fixture. Drain them before inspecting their stable controls.
                  for (var i = 0; i < 200; i++) {
                    await tester.runAsync(
                      () =>
                          Future<void>.delayed(const Duration(milliseconds: 5)),
                    );
                    await tester.pump(const Duration(milliseconds: 20));
                    if (find
                            .byType(LinearProgressIndicator)
                            .evaluate()
                            .isEmpty &&
                        !tester.binding.hasScheduledFrame) {
                      break;
                    }
                  }
                  await settle();
                }

                // Library pages hold horizontal chip rows and text fields;
                // traverse the page itself.
                final vertical = find.byWidgetPredicate(
                  (widget) =>
                      widget is Scrollable &&
                      axisDirectionToAxis(widget.axisDirection) ==
                          Axis.vertical,
                );

                Future<void> audit(String page) async {
                  for (var viewport = 0; viewport < 60; viewport++) {
                    if (find.byType(ConfigurePage).evaluate().isNotEmpty ||
                        find.byType(AudioConfigurePage).evaluate().isNotEmpty) {
                      await settleMediaSetup(tester, fixture.session);
                    }
                    expect(tester.takeException(), isNull, reason: page);
                    await expectLater(
                      tester,
                      meetsGuideline(labeledTapTargetGuideline),
                      reason: page,
                    );
                    await expectLater(
                      tester,
                      meetsGuideline(
                        platform == TargetPlatform.android
                            ? androidTapTargetGuideline
                            : iOSTapTargetGuideline,
                      ),
                      reason: page,
                    );
                    await expectLater(
                      tester,
                      meetsGuideline(textContrastGuideline),
                      reason: page,
                    );
                    final scroll = vertical;
                    if (scroll.evaluate().isEmpty) return;
                    final position = tester
                        .state<ScrollableState>(scroll.first)
                        .position;
                    if (position.extentAfter < 1) return;
                    // Traverse the page gutter rather than its nested preview
                    // scrubber or horizontal filmstrip.
                    final rect = tester.getRect(scroll.first);
                    await tester.dragFrom(
                      Offset(rect.right - 4, rect.center.dy),
                      Offset(0, -position.viewportDimension * .7),
                    );
                    await settle();
                  }
                  fail('Could not traverse all of $page');
                }

                Widget library() => LibraryPage(
                  session: fixture.session,
                  onReload: () {},
                  onOpen: (_) {},
                  onSelectTask: (_) {},
                  onAddMedia: (_) {},
                  onHelp: () {},
                );
                await mount(library());
                expect(
                  tester
                      .getSemantics(find.text('What do you want to make?'))
                      .getSemanticsData()
                      .flagsCollection
                      .isHeader,
                  isTrue,
                );
                await audit('Library first run');
                await mount(
                  QueuePage(
                    session: fixture.session,
                    onReload: () {},
                    onOpen: (_) {},
                  ),
                );
                await audit('Empty queue');
                await mount(
                  SourcePage(
                    task: ConversionTask.video,
                    loadSession: () async => fixture.session,
                  ),
                );
                await audit('Empty import');
                await tester.runAsync(
                  () => fixture.session.acquire(InputKind.files),
                );
                await tester.pumpAndSettle();
                await audit('Verified import');
                await mount(
                  SourcePage(loadSession: () async => fixture.session),
                );
                final chooser = find.text('What do you want to make?');
                await tester.scrollUntilVisible(
                  chooser,
                  160,
                  scrollable: vertical.first,
                );
                expect(chooser, findsOneWidget);
                tester
                    .state<ScrollableState>(vertical.first)
                    .position
                    .jumpTo(0);
                await settle();
                await audit('Action chooser');
                await mount(
                  ConfigurePage(
                    session: fixture.session,
                    onStart: (_) async {},
                  ),
                );
                await audit('MP4 plan');
                await mount(
                  ConfigurePage(
                    session: fixture.session,
                    compression: true,
                    onStart: (_) async {},
                  ),
                );
                await audit('Compression choices');
                await mount(
                  AudioConfigurePage(
                    session: fixture.session,
                    onStart: (_) async {},
                  ),
                );
                await audit('Audio choices');
                final mp3 = find.text('MP3');
                await tester.scrollUntilVisible(
                  mp3,
                  -160,
                  scrollable: find.byType(Scrollable).first,
                );
                await tester.ensureVisible(mp3);
                await tester.pumpAndSettle();
                expect(
                  tester
                      .getSemantics(mp3)
                      .getSemanticsData()
                      .flagsCollection
                      .isSelected,
                  Tristate.isTrue,
                );

                await settleMediaSetup(tester, fixture.session);
                expect(fixture.session.isBusy, isFalse);
                await tester.runAsync(() async {
                  final plan = ConversionPlan.mp4(
                    source: fixture.session.source!,
                    capabilities: await fixture.engine.initialize(),
                    encoder: platform == TargetPlatform.android
                        ? VideoEncoder.mediaCodec
                        : VideoEncoder.videoToolbox,
                  );
                  await fixture.session.convertVideo(plan);
                });
                expect(fixture.session.currentJob, isNotNull);
                final result = ResultController(
                  fixture.session,
                  fixture.session.currentJob!.id,
                );
                await tester.runAsync(result.load);
                await mount(ResultView(controller: result));
                await audit('Verified result and Save/Share');
                await mount(library());
                result.dispose();
                await audit('Library with a result');
                await mount(
                  QueuePage(
                    session: fixture.session,
                    onReload: () {},
                    onOpen: (_) {},
                  ),
                );
                await audit('Queue with a result');
                await mount(
                  Scaffold(
                    appBar: AppBar(title: const Text('Settings')),
                    body: SafeArea(
                      child: SettingsPage(
                        onHelp: () {},
                        onPrivacy: () {},
                        onSupportReport: () {},
                        onStorage: () {},
                        processingNotifications: ProcessingNotificationControls(
                          compact: true,
                          platform: _Notifications(
                            platform == TargetPlatform.android,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
                await audit('Settings');
                await mount(const HelpPage());
                await audit('Help topics');
                await mount(const ContactSupportPage());
                await audit('Contact support');
                await mount(const OpenSourcePage());
                await audit('Open source');
                await mount(const PrivacyPage());
                await audit('Privacy');
                await mount(
                  StoragePage(
                    maintenance: fixture.session.maintenance,
                    retentionEnabled: true,
                  ),
                );
                await audit('App storage');
                final reports = DiagnosticController(
                  DiagnosticStore(fixture.root),
                  fixture.platform,
                );
                await mount(
                  DiagnosticPage(
                    controller: reports,
                    report: '{"reviewed": true}',
                  ),
                );
                await audit('Reviewed support report');
                await tester.pumpWidget(const SizedBox());
                reports.dispose();
              } finally {
                await tester.pumpWidget(const SizedBox());
                handle.dispose();
              }
            },
          );
        }
      }
    }
  });
}

class _Notifications implements ProcessingNotifications {
  _Notifications(this.android);
  final bool android;
  @override
  Future<ProcessingNotificationAccess> status() async => android
      ? ProcessingNotificationAccess.permissionRequired
      : ProcessingNotificationAccess.notApplicable;
  @override
  Future<ProcessingNotificationAccess> request() async =>
      ProcessingNotificationAccess.disabled;
  @override
  Future<void> openSettings() async {}
}
