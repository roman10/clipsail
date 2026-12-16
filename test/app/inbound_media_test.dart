import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/import/inbound_media_listener.dart';
import 'package:video_converter/features/import/action_chooser.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/source_summary_card.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/platform/inbound_platform.dart';

import '../support/session_fixture.dart';
import '../support/media_setup_fixture.dart';

class FakeInbound extends MethodInboundPlatform {
  final events = StreamController<void>.broadcast();
  final items = <InboundDelivery>[];
  final chosen = <(String, int)>[];
  final dismissed = <String>[];
  @override
  Stream<void> get changes => events.stream;
  @override
  Future<List<InboundDelivery>> list() async => List.of(items);
  @override
  Future<void> choose(String id, int index) async {
    chosen.add((id, index));
    items.clear();
    events.add(null);
  }

  @override
  Future<void> dismiss(String id) async {
    dismissed.add(id);
    items.removeWhere((i) => i.id == id);
    events.add(null);
  }
}

void main() {
  late SessionFixture f;
  late FakeInbound inbound;
  setUp(() async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(binding.lifecycleState, AppLifecycleState.resumed);
    f = await SessionFixture.create();
    inbound = FakeInbound();
  });
  tearDown(() async {
    await inbound.events.close();
    await f.dispose();
  });
  Widget host({TargetPlatform? platform}) => MaterialApp(
    theme: ThemeData(platform: platform),
    home: Scaffold(
      body: InboundMediaListener(session: f.session, platform: inbound),
    ),
  );

  test('native envelope rejects unsafe attempts and unknown states', () {
    for (final value in [
      {'id': 'x', 'status': 'staged', 'count': 1, 'attempt': '../source'},
      {'id': 'x', 'status': 'converted', 'count': 1},
      {'id': '', 'status': 'staged', 'count': 1},
    ]) {
      expect(() => InboundDelivery.fromMap(value), throwsFormatException);
    }
  });

  testWidgets(
    'cold shared delivery only offers review; dismiss never encodes',
    (tester) async {
      inbound.items.add(
        const InboundDelivery(
          id: 'incoming',
          status: 'staged',
          count: 1,
          attempt: '12345678',
        ),
      );
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(find.text('Shared media is ready to review.'), findsOneWidget);
      expect(f.engine.audioCount, 0);
      expect(f.engine.videoCount, 0);
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(inbound.dismissed, ['incoming']);
      expect(find.text('Review'), findsNothing);
      expect(f.engine.videoCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('warm multi share chooses one without automatically converting', (
    tester,
  ) async {
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    inbound.items.add(
      const InboundDelivery(id: 'multiple', status: 'choosing', count: 2),
    );
    inbound.events.add(null);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();
    expect(find.text('Import all 2 shared files'), findsNothing);
    await tester.tap(find.text('Shared file 2'));
    await tester.pumpAndSettle();
    expect(inbound.chosen, [('multiple', 1)]);
    expect(f.engine.videoCount, 0);
    expect(f.engine.audioCount, 0);
    expect(f.session.source, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('multi share chooser shows sanitized names with fallback', (
    tester,
  ) async {
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    inbound.items.add(
      InboundDelivery(
        id: 'named',
        status: 'choosing',
        count: 3,
        names: ['../secret/Holiday clip.mp4', 'x' * 100 + '.mov', null],
      ),
    );
    inbound.events.add(null);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();
    expect(find.text('Holiday clip.mp4'), findsOneWidget);
    expect(find.textContaining('…'), findsOneWidget);
    expect(find.text('Shared file 3'), findsOneWidget);
    await tester.tap(find.text('Holiday clip.mp4'));
    await tester.pumpAndSettle();
    expect(inbound.chosen, [('named', 0)]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('chooser uses names refreshed after its banner was created', (
    tester,
  ) async {
    inbound.items.add(
      const InboundDelivery(id: 'late-names', status: 'choosing', count: 2),
    );
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(find.text('Choose file'), findsOneWidget);
    inbound.items[0] = const InboundDelivery(
      id: 'late-names',
      status: 'choosing',
      count: 2,
      names: ['first.mp4', 'second.mov'],
    );
    inbound.events.add(null);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();
    expect(find.text('first.mp4'), findsOneWidget);
    await tester.tap(find.text('second.mov'));
    await tester.pumpAndSettle();
    expect(inbound.chosen, [('late-names', 1)]);
    expect(f.engine.videoCount, 0);
    await tester.pumpWidget(const SizedBox());
  });

  Future<void> reviewCommittedShare(
    WidgetTester tester, {
    TargetPlatform? platform,
  }) async {
    await tester.runAsync(() => f.input.commit('12345678', InputKind.files));
    inbound.items.add(
      const InboundDelivery(
        id: 'reviewed-share',
        status: 'staged',
        count: 1,
        attempt: '12345678',
      ),
    );
    await tester.pumpWidget(host(platform: platform));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review'));
    final deadline = Stopwatch()..start();
    while (find.byType(ActionChooser).evaluate().isEmpty &&
        deadline.elapsed < const Duration(seconds: 30)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.byType(ActionChooser), findsOneWidget);
    expect(f.session.source!.input.attempt, '12345678');
    expect(inbound.dismissed, ['reviewed-share']);
    expect(f.input.acquireCount, 0);
    expect(f.session.jobs.records, isEmpty);
    expect(f.engine.videoCount, 0);
    expect(f.engine.audioCount, 0);
  }

  testWidgets(
    'tall shared review keeps the source card below the status bar',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 24);
      addTearDown(tester.view.reset);

      await reviewCommittedShare(tester);
      final card = find.byType(SourceSummaryCard);
      expect(card, findsOneWidget);
      expect(tester.getTopLeft(card).dy, greaterThanOrEqualTo(32));
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(SingleChildScrollView),
          matching: find.byType(Scrollable),
        ).first,
      );
      // This exercises the full-height sheet that exposed the missing inset,
      // rather than a short sheet which never reaches the status bar.
      expect(scrollable.position.maxScrollExtent, greaterThan(0));
      expect(find.text('Shared from another app'), findsOneWidget);
      expect(f.session.jobs.records, isEmpty);
      expect(f.engine.videoCount, 0);
      expect(f.engine.audioCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'shared review uses estimated chooser and requires explicit Start',
    (tester) async {
      await reviewCommittedShare(tester);
      expect(find.text('What would you like to do?'), findsOneWidget);
      expect(find.text('Shared from another app'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^(≈|From) ')), findsNWidgets(3));
      final chooser = tester.widget<ActionChooser>(find.byType(ActionChooser));
      final release = Completer<void>();
      final owner = f.session.withAppTools(() => release.future);
      // A retained action must not open setup before a new frame disables it.
      chooser.onChoose(ConversionTask.video);
      await tester.pump();
      expect(find.byType(ActionChooser), findsOneWidget);
      expect(find.byType(ConfigurePage), findsNothing);
      release.complete();
      await owner;
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Convert to MP4'));
      await tester.tap(find.text('Convert to MP4'));
      await tester.pumpAndSettle();
      await settleMediaSetup(tester, f.session);
      expect(find.byType(ConfigurePage), findsOneWidget);
      expect(find.byType(ActionChooser), findsNothing);
      expect(f.session.jobs.records, isEmpty);
      expect(f.engine.videoCount, 0);
      expect(f.engine.audioCount, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(ConfigurePage), findsNothing);
      expect(find.byType(ActionChooser), findsNothing);
      expect(f.session.jobs.records, isEmpty);
      expect(f.engine.videoCount, 0);
      expect(f.engine.audioCount, 0);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
    },
  );

  testWidgets('audio-only shared review exposes common disabled reasons', (
    tester,
  ) async {
    f.engine.onProbe = (_) async => const MediaInfo(
      format: 'mp3',
      duration: Duration(seconds: 3),
      streams: [MediaStreamInfo(type: 'audio', codec: 'mp3')],
    );
    await reviewCommittedShare(tester);
    expect(find.text('Needs a video file'), findsNWidgets(3));
    expect(find.textContaining('≈ '), findsOneWidget);
    await tester.ensureVisible(find.text('Convert to MP4'));
    await tester.tap(find.text('Convert to MP4'));
    await tester.pumpAndSettle();
    expect(find.byType(ActionChooser), findsOneWidget);
    expect(find.byType(ConfigurePage), findsNothing);
    expect(f.session.jobs.records, isEmpty);
    expect(f.engine.videoCount, 0);
    expect(f.engine.audioCount, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'shared chooser disables actions when its reviewed source changes',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await reviewCommittedShare(tester);
        final reviewed = f.session.source;
        await tester.runAsync(() => f.session.acquire(InputKind.files));
        expect(f.session.source, isNot(same(reviewed)));
        await tester.pumpAndSettle();
        final chooser = tester.widget<ActionChooser>(
          find.byType(ActionChooser),
        );
        expect(chooser.enabled, isFalse);
        final convert = find.byKey(const ValueKey(ConversionTask.video));
        await tester.ensureVisible(convert);
        await tester.pumpAndSettle();
        expect(
          tester
              .getSemantics(convert)
              .getSemanticsData()
              .flagsCollection
              .isEnabled,
          Tristate.isFalse,
        );
        await tester.tap(find.text('Convert to MP4'));
        await tester.pumpAndSettle();
        expect(find.byType(ActionChooser), findsOneWidget);
        expect(find.byType(ConfigurePage), findsNothing);
        expect(f.session.jobs.records, isEmpty);
        expect(f.engine.videoCount, 0);
        expect(f.engine.audioCount, 0);
        await tester.pumpWidget(const SizedBox());
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'shared chooser at 320x640 and 200% remains accessible on $platform',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final semantics = tester.ensureSemantics();
        try {
          await reviewCommittedShare(tester, platform: platform);
          final extract = find.byKey(const ValueKey(ConversionTask.audio));
          final scroll = find.descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(Scrollable),
          );
          expect(scroll, findsOneWidget);
          await tester.scrollUntilVisible(extract, 160, scrollable: scroll);
          await tester.ensureVisible(extract);
          await tester.pumpAndSettle();
          expect(find.text('Extract audio').hitTestable(), findsOneWidget);
          final node = tester.getSemantics(extract).getSemanticsData();
          expect(node.flagsCollection.isButton, isTrue);
          expect(node.flagsCollection.isEnabled, Tristate.isTrue);
          expect(node.label, contains('Extract audio'));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(
            tester,
            meetsGuideline(
              platform == TargetPlatform.android
                  ? androidTapTargetGuideline
                  : iOSTapTargetGuideline,
            ),
          );
          expect(tester.takeException(), isNull);
          await tester.tap(find.text('Extract audio'));
          await tester.pumpAndSettle();
          await settleMediaSetup(tester, f.session);
          expect(find.byType(AudioConfigurePage), findsOneWidget);
          expect(f.session.jobs.records, isEmpty);
          expect(f.engine.videoCount, 0);
          expect(f.engine.audioCount, 0);
          await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
        } finally {
          semantics.dispose();
        }
      },
    );
  }

  testWidgets(
    'incoming failure uses a safe message and retains original selection',
    (tester) async {
      await tester.runAsync(() => f.session.acquire(InputKind.files));
      final selected = f.session.source;
      inbound.items.add(
        const InboundDelivery(
          id: 'failed',
          status: 'failed',
          count: 1,
          error: InputError.tooLarge,
        ),
      );
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(find.textContaining('500 MB'), findsOneWidget);
      expect(find.text('Review'), findsNothing);
      expect(f.session.source, same(selected));
      expect(f.engine.videoCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('busy session retains ready delivery until tools close', (
    tester,
  ) async {
    final release = Completer<void>();
    final tools = f.session.withAppTools(() => release.future);
    inbound.items.add(
      const InboundDelivery(
        id: 'waiting',
        status: 'staged',
        count: 1,
        attempt: '12345678',
      ),
    );
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Review'))
          .onPressed,
      isNull,
    );
    release.complete();
    await tools;
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Review'))
          .onPressed,
      isNotNull,
    );
    expect(inbound.dismissed, isEmpty);
    expect(f.engine.audioCount, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'covered arrival remains pending until its shell route is current',
    (tester) async {
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(InboundMediaListener));
      final navigator = Navigator.of(context, rootNavigator: true);
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('Other task review')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      inbound.items.add(
        const InboundDelivery(
          id: 'covered-arrival',
          status: 'staged',
          count: 1,
          attempt: '12345678',
        ),
      );
      inbound.events.add(null);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Review').last)
            .onPressed,
        isNull,
      );
      expect(inbound.dismissed, isEmpty);
      expect(f.session.source, isNull);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Review').last)
            .onPressed,
        isNotNull,
      );
      expect(inbound.items.single.id, 'covered-arrival');
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('background arrival retains its callback until resumed Review', (
    tester,
  ) async {
    await tester.runAsync(() => f.session.acquire(InputKind.files));
    final previous = f.session.source;
    inbound.items.add(
      const InboundDelivery(
        id: 'background-arrival',
        status: 'staged',
        count: 1,
        attempt: '12345678',
      ),
    );
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    final review = tester
        .widget<TextButton>(find.widgetWithText(TextButton, 'Review').last)
        .onPressed!;
    try {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      // A paused engine need not draw. Exercise the retained visible callback.
      review();
      expect(f.session.source, same(previous));
      expect(f.session.acquisition, AcquisitionState.ready);
      expect(inbound.dismissed, isEmpty);
      expect(f.engine.videoCount, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Review').last)
            .onPressed,
        isNotNull,
      );
      expect(inbound.items.single.id, 'background-arrival');
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('retained shared chooser cannot pop a covering dialog', (
    tester,
  ) async {
    await reviewCommittedShare(tester);
    final chooser = tester.widget<ActionChooser>(find.byType(ActionChooser));
    final context = tester.element(find.byType(ActionChooser));
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(title: Text('Covered share chooser')),
      ),
    );
    await tester.pumpAndSettle();
    chooser.onChoose(ConversionTask.video);
    await tester.pumpAndSettle();
    expect(find.text('Covered share chooser'), findsOneWidget);
    expect(find.byType(ConfigurePage), findsNothing);
    expect(f.session.jobs.records, isEmpty);
    expect(f.engine.videoCount, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('consumed shared chooser callback cannot dismiss new Setup', (
    tester,
  ) async {
    await reviewCommittedShare(tester);
    final chooser = tester.widget<ActionChooser>(find.byType(ActionChooser));
    chooser.onChoose(ConversionTask.video);
    await tester.pumpAndSettle();
    await settleMediaSetup(tester, f.session);
    expect(find.byType(ConfigurePage), findsOneWidget);
    expect(() => chooser.onChoose(ConversionTask.video), returnsNormally);
    await tester.pumpAndSettle();
    expect(find.byType(ConfigurePage), findsOneWidget);
    expect(f.session.jobs.records, isEmpty);
    expect(f.engine.videoCount, 0);
    expect(inbound.dismissed, ['reviewed-share']);
    await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
  });

  testWidgets(
    'cover during shared probe retains previous source and delivery',
    (tester) async {
      await tester.runAsync(() => f.session.acquire(InputKind.files));
      final previous = f.session.source!;
      await tester.runAsync(() => f.input.commit('12345678', InputKind.files));
      final entered = Completer<void>();
      final release = Completer<MediaInfo>();
      f.engine.onProbe = (_) {
        if (!entered.isCompleted) entered.complete();
        return release.future;
      };
      inbound.items.add(
        const InboundDelivery(
          id: 'slow-review',
          status: 'staged',
          count: 1,
          attempt: '12345678',
        ),
      );
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(InboundMediaListener));
      final navigator = Navigator.of(context, rootNavigator: true);
      try {
        await tester.runAsync(() => tester.tap(find.text('Review')));
        // Hash/ledger continuations can cross real and fake zones. Drive both
        // until the actual held probe is reached; time alone is not evidence.
        for (var i = 0; i < 100 && !entered.isCompleted; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(
          entered.isCompleted,
          isTrue,
          reason: 'Actual shared probe entered',
        );
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) =>
                  const Scaffold(body: Text('Covered during shared probe')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        release.complete(previous.media);
        for (var i = 0; i < 100 && f.session.isBusy; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        await tester.pumpAndSettle();
        expect(f.session.isBusy, isFalse);
        expect(f.session.source, same(previous));
        expect(inbound.dismissed, isEmpty);
        expect(inbound.items.single.id, 'slow-review');
        expect(find.byType(ActionChooser), findsNothing);
        expect(find.text('Covered during shared probe'), findsOneWidget);
        navigator.pop();
        await tester.pumpAndSettle();
        expect(find.text('Review').hitTestable(), findsOneWidget);
        expect(f.engine.videoCount, 0);
        expect(f.session.jobs.records, isEmpty);
      } finally {
        if (!release.isCompleted) release.complete(previous.media);
        await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
      }
    },
  );
}
