import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/commerce/commerce_controller.dart';
import 'package:video_converter/commerce/entitlement_verifier.dart';
import 'package:video_converter/commerce/store_contract.dart';
import 'package:video_converter/features/commerce/pro_entry.dart';
import 'package:video_converter/features/commerce/pro_page.dart';
import 'package:video_converter/features/configure/compression_choices.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/choice_list.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/setup_section.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/native_ui_ids.dart';

import '../commerce_controller_test.dart'
    show FakeStore, FakeVerifier, fakeSelection;
import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';

void main() {
  late SessionFixture f;
  late FakeStore store;
  late FakeVerifier verifier;
  late CommerceController commerce;

  setUp(() async {
    store = FakeStore()
      ..catalogProducts = [
        StoreProduct(
          selection: fakeSelection(selectionId: 'month'),
          title: 'Native test monthly offer',
          localizedPrice: 'Native test price',
        ),
      ];
    verifier = FakeVerifier()..current = EntitlementStatus.none;
    commerce = CommerceController(store: store, verifier: verifier);
    f = await SessionFixture.create(commerce: commerce);
    await commerce.initialize();
    for (var i = 0; i < 100 && commerce.busy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(commerce.busy, isFalse);
    expect(commerce.entitlementStatus, EntitlementStatus.none);
  });
  tearDown(() async {
    await f.dispose();
    await store.events.close();
  });

  Widget sourcePage() => MaterialApp(
    home: SourcePage(
      task: ConversionTask.compress,
      loadSession: () async => f.session,
    ),
  );

  Future<void> closePlans(WidgetTester tester, {bool setup = false}) async {
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(ProPage), findsNothing);
    if (setup) await settleMediaSetup(tester, f.session);
    expect(f.session.isBusy, isFalse);
  }

  Future<void> beginCheckout(WidgetTester tester) async {
    final buy = find.byKey(const ValueKey('pro-buy'));
    await tester.ensureVisible(buy);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(buy).onPressed, isNotNull);
    await tester.tap(buy);
    // The commerce queue can be owned by the real async zone from setUp.
    // Observe the actual fake-store entry instead of assuming one pump drains it.
    for (var i = 0; i < 100 && store.purchases == 0; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump();
    }
    expect(store.purchases, 1);
  }

  Future<void> settleCheckout(WidgetTester tester) async {
    for (var i = 0; i < 100 && commerce.busy; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(commerce.busy, isFalse);
  }

  void noMediaWork(int imports) {
    expect(f.input.acquireCount, imports);
    expect(f.engine.videoCount, 0);
    expect(f.engine.audioCount, 0);
    expect(f.session.jobs.retainedRecords, isEmpty);
    expect(
      f.platform.chooseCount + f.platform.writeCount + f.platform.shareCount,
      0,
    );
  }

  const audioTrim = MediaEdits(
    trimStart: Duration(milliseconds: 125),
    trimEnd: Duration(milliseconds: 2750),
  );

  Future<void> prepareAudio(
    WidgetTester tester, {
    AudioTarget target = AudioTarget.mp3,
  }) async {
    tester.view.physicalSize = const Size(800, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => f.session.acquire(InputKind.files));
    await pumpMediaSetup(
      tester,
      f.session,
      MaterialApp(
        home: AudioConfigurePage(
          session: f.session,
          onStart: (_) async => fail('Plans never authorize an audio Start'),
        ),
      ),
    );
    tester
        .widget<ChoiceList<AudioTarget>>(find.byType(ChoiceList<AudioTarget>))
        .onChanged!(target);
    await settleMediaSetup(tester, f.session);
    tester.widget<MediaEditControls>(find.byType(MediaEditControls)).onChanged!(
      audioTrim,
    );
    await settleMediaSetup(tester, f.session);
  }

  testWidgets('locked batch opens one plan page and Back preserves the task', (
    tester,
  ) async {
    await tester.pumpWidget(sourcePage());
    await tester.pumpAndSettle();
    final button = find.widgetWithText(ListTile, 'Select several files');
    // The coral Pro chip marks the locked row, and the row keeps its Pro label.
    expect(
      find.descendant(of: button, matching: find.text('Pro')),
      findsOneWidget,
    );
    final callback = tester.widget<ListTile>(button).onTap!;
    callback();
    callback(); // A captured duplicate cannot open a second route/owner.
    await tester.pumpAndSettle();
    expect(find.byType(ProPage, skipOffstage: false), findsOneWidget);
    expect(find.textContaining('Native test price'), findsWidgets);
    expect(f.session.isBusy, isTrue);
    noMediaWork(0);
    await closePlans(tester);
    expect(find.text('Make smaller'), findsOneWidget);
    expect(f.session.features.allows(AppFeature.batch), isFalse);
    expect(find.textContaining('Pro preview'), findsNothing);
    noMediaWork(0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final outcome in [
    PurchaseStatus.canceled,
    PurchaseStatus.pending,
    PurchaseStatus.unavailable,
    PurchaseStatus.purchased,
  ]) {
    testWidgets('saved-preset offer $outcome does not resume or grant access', (
      tester,
    ) async {
      await tester.runAsync(() => f.session.acquire(InputKind.files));
      final source = f.session.source;
      store.next = outcome;
      // Even a purchased callback cannot grant access without current proof.
      if (outcome == PurchaseStatus.purchased) {
        store.purchaseBarrier = Completer<void>();
      }
      await tester.pumpWidget(
        MaterialApp(home: SourcePage(loadSession: () async => f.session)),
      );
      await tester.pumpAndSettle();
      final option = find.text('Use a saved preset');
      await tester.scrollUntilVisible(option, 180);
      await tester.ensureVisible(option);
      await tester.pumpAndSettle();
      expect(option.hitTestable(), findsOneWidget);
      await tester.tap(option);
      await tester.pumpAndSettle();
      expect(find.byType(ProPage), findsOneWidget);
      await beginCheckout(tester);
      if (outcome == PurchaseStatus.purchased) {
        expect(store.purchases, 1);
        verifier.current = EntitlementStatus.unavailable;
        store.purchaseBarrier!.complete();
      }
      await settleCheckout(tester);
      expect(store.purchases, 1);
      await closePlans(tester);
      expect(f.session.source, same(source));
      expect(f.session.features.allows(AppFeature.savedPresets), isFalse);
      noMediaWork(1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'verified purchase reveals paid actions but never imports or Starts',
    (tester) async {
      await tester.pumpWidget(sourcePage());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select several files'));
      await tester.pumpAndSettle();
      store.purchaseBarrier = Completer<void>();
      await beginCheckout(tester);
      expect(store.purchases, 1);
      verifier.current = EntitlementStatus.active;
      store.purchaseBarrier!.complete();
      await settleCheckout(tester);
      expect(commerce.entitlementStatus, EntitlementStatus.active);
      expect(store.purchases, 1);
      await closePlans(tester);
      expect(f.session.features.allows(AppFeature.batch), isTrue);
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'Select several files'),
          matching: find.text('Pro'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'Select several files'),
          matching: find.byIcon(Icons.library_add_outlined),
        ),
        findsOneWidget,
      );
      noMediaWork(0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('plan review preserves quality and exact edits without Start', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => f.session.acquire(InputKind.files));
    final source = f.session.source;
    var starts = 0;
    await pumpMediaSetup(
      tester,
      f.session,
      MaterialApp(
        home: ConfigurePage(
          session: f.session,
          compression: true,
          onStart: (_) async {
            starts++;
          },
        ),
      ),
    );
    await tester.ensureVisible(find.byType(CompressionChoices));
    tester
        .widget<CompressionChoices>(find.byType(CompressionChoices))
        .onChanged!(CompressionPreset.higherQuality);
    await settleMediaSetup(tester, f.session);
    await tester.ensureVisible(find.byType(MediaEditControls));
    const edits = MediaEdits(
      trimStart: Duration(seconds: 1),
      trimEnd: Duration(seconds: 10),
      quarterTurns: 1,
      flipHorizontal: true,
      mute: true,
    );
    tester.widget<MediaEditControls>(find.byType(MediaEditControls)).onChanged!(
      edits,
    );
    await settleMediaSetup(tester, f.session);
    final locked = find.widgetWithText(SetupActionRow, 'Presets');
    expect(tester.widget<SetupActionRow>(locked).pro, isTrue);
    expect(find.text('Save as preset · Pro'), findsNothing);
    await tester.ensureVisible(locked);
    await settleMediaSetup(tester, f.session);
    await tester.tap(locked);
    await tester.pumpAndSettle();
    expect(find.byType(ProPage), findsOneWidget);
    await closePlans(tester, setup: true);
    await tester.ensureVisible(find.byType(CompressionChoices));
    expect(
      tester.widget<CompressionChoices>(find.byType(CompressionChoices)).value,
      CompressionPreset.higherQuality,
    );
    await tester.ensureVisible(find.byType(MediaEditControls));
    expect(
      tester.widget<MediaEditControls>(find.byType(MediaEditControls)).value,
      edits,
    );
    expect(f.session.source, same(source));
    expect(starts, 0);
    noMediaWork(1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'locked Compare a sample sits under Quality with a PRO badge and opens plans',
    (tester) async {
      tester.view.physicalSize = const Size(800, 8000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() => f.session.acquire(InputKind.files));
      var starts = 0;
      await pumpMediaSetup(
        tester,
        f.session,
        MaterialApp(
          home: ConfigurePage(
            session: f.session,
            compression: true,
            onStart: (_) async {
              starts++;
            },
          ),
        ),
      );
      final compare = find.text('Compare a sample');
      expect(compare, findsOneWidget);
      expect(find.text('Preview compression · Pro'), findsNothing);
      expect(
        find.descendant(
          of: find.ancestor(of: compare, matching: find.byType(TextButton)),
          matching: find.byType(ProBadge),
        ),
        findsOneWidget,
      );
      // Directly under the Quality choices, above the Edit tools.
      expect(
        tester.getTopLeft(compare).dy,
        greaterThan(tester.getBottomLeft(find.text('Higher quality')).dy),
      );
      expect(
        tester.getTopLeft(compare).dy,
        lessThan(tester.getTopLeft(find.byType(MediaEditControls)).dy),
      );
      final id = NativeUiIds.input(
        f.session.source!.input.attempt,
        'sample-open',
      );
      expect(find.bySemanticsIdentifier(id), findsOneWidget);
      semantics.dispose();
      // Locked options are single rows with the badge, not "· Pro" rows.
      expect(find.text('Advanced video · Pro'), findsNothing);
      expect(find.text('Use preset · Pro'), findsNothing);
      for (final label in ['Advanced video', 'Presets']) {
        expect(
          tester
              .widget<SetupActionRow>(
                find.widgetWithText(SetupActionRow, label),
              )
              .pro,
          isTrue,
        );
      }
      await tester.tap(compare);
      await tester.pumpAndSettle();
      expect(find.byType(ProPage), findsOneWidget);
      await closePlans(tester, setup: true);
      expect(starts, 0);
      noMediaWork(1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final target in [AudioTarget.mp3, AudioTarget.m4a]) {
    testWidgets('locked WAV Back preserves $target and exact trim', (
      tester,
    ) async {
      await prepareAudio(tester, target: target);
      final source = f.session.source;
      final formats = find.byType(ChoiceList<AudioTarget>);
      // The locked row carries the shared PRO badge, not a "Pro ·" prefix.
      final wavItem = tester
          .widget<ChoiceList<AudioTarget>>(formats)
          .items
          .singleWhere((item) => item.value == AudioTarget.wav);
      expect(wavItem.badge, ChoiceBadge.pro);
      expect(wavItem.description, 'Uncompressed, for editing');
      expect(wavItem.unavailable, isNull);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey(AudioTarget.wav)),
          matching: find.byType(ProBadge),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('WAV'));
      await tester.pumpAndSettle();
      expect(find.byType(ProPage), findsOneWidget);
      await closePlans(tester, setup: true);
      expect(tester.widget<ChoiceList<AudioTarget>>(formats).selected, target);
      expect(
        tester.widget<MediaEditControls>(find.byType(MediaEditControls)).value,
        audioTrim,
      );
      expect(f.session.source, same(source));
      expect(f.session.features.allows(AppFeature.wav), isFalse);
      noMediaWork(1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('locked audio options leave target and settings untouched', (
    tester,
  ) async {
    await prepareAudio(tester, target: AudioTarget.m4a);
    final source = f.session.source;
    // Locked items keep their plain label with a PRO badge.
    for (final label in ['Advanced audio', 'Presets']) {
      final row = find.byWidgetPredicate(
        (widget) =>
            widget is SetupActionRow && widget.label == label && widget.pro,
      );
      expect(row, findsOneWidget);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.byType(ProPage), findsOneWidget);
      await closePlans(tester, setup: true);
      expect(
        tester
            .widget<ChoiceList<AudioTarget>>(
              find.byType(ChoiceList<AudioTarget>),
            )
            .selected,
        AudioTarget.m4a,
      );
      expect(
        tester.widget<MediaEditControls>(find.byType(MediaEditControls)).value,
        audioTrim,
      );
      expect(f.session.source, same(source));
      noMediaWork(1);
    }
    expect(store.purchases, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'verified audio purchase reveals WAV without selecting or Starting it',
    (tester) async {
      await prepareAudio(tester, target: AudioTarget.m4a);
      final source = f.session.source;
      await tester.tap(find.text('WAV'));
      await tester.pumpAndSettle();
      store.purchaseBarrier = Completer<void>();
      await beginCheckout(tester);
      expect(store.purchases, 1);
      verifier.current = EntitlementStatus.active;
      store.purchaseBarrier!.complete();
      await settleCheckout(tester);
      await closePlans(tester, setup: true);
      final formats = find.byType(ChoiceList<AudioTarget>);
      expect(find.text('WAV'), findsOneWidget);
      expect(
        tester.widget<ChoiceList<AudioTarget>>(formats).selected,
        AudioTarget.m4a,
      );
      expect(
        tester.widget<MediaEditControls>(find.byType(MediaEditControls)).value,
        audioTrim,
      );
      expect(f.session.source, same(source));
      noMediaWork(1);
      // A separate explicit format tap is still necessary after plan review.
      await tester.tap(find.text('WAV'));
      await settleMediaSetup(tester, f.session);
      expect(
        tester.widget<ChoiceList<AudioTarget>>(formats).selected,
        AudioTarget.wav,
      );
      noMediaWork(1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'unsupported WAV stays disabled and does not sell that capability',
    (tester) async {
      f.engine.encoders.remove('pcm_s16le');
      await prepareAudio(tester);
      final formats = tester.widget<ChoiceList<AudioTarget>>(
        find.byType(ChoiceList<AudioTarget>),
      );
      final wav = formats.items.singleWhere(
        (item) => item.value == AudioTarget.wav,
      );
      expect(wav.unavailable, 'WAV is unavailable for this file or device');
      // A capability the device cannot produce is not sold with a badge.
      expect(wav.badge, isNull);
      formats.onChanged!(
        AudioTarget.wav,
      ); // Captured callback cannot bypass it.
      await tester.pumpAndSettle();
      expect(find.byType(ProPage), findsNothing);
      expect(
        tester
            .widget<ChoiceList<AudioTarget>>(
              find.byType(ChoiceList<AudioTarget>),
            )
            .selected,
        AudioTarget.mp3,
      );
      expect(store.purchases, 0);
      noMediaWork(1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'captured plan entry refuses covered route, active owner and stale source',
    (tester) async {
      await tester.runAsync(() => f.session.acquire(InputKind.files));
      final reviewed = f.session.source;
      late BuildContext entry;
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: Builder(
            builder: (context) {
              entry = context;
              return const Scaffold(body: Text('Reviewed task'));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> open() =>
          showProPlans(entry, session: f.session, reviewedSource: reviewed);
      navigator.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('Cover'))),
      );
      await tester.pumpAndSettle();
      await open();
      expect(find.byType(ProPage), findsNothing);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      final hold = Completer<void>();
      final owned = f.session.withAppTools(() => hold.future);
      await open();
      expect(find.byType(ProPage), findsNothing);
      hold.complete();
      await owned;
      await tester.runAsync(() => f.session.acquire(InputKind.files));
      expect(f.session.source, isNot(same(reviewed)));
      await open();
      await tester.pumpAndSettle();
      expect(find.byType(ProPage), findsNothing);
      expect(store.purchases, 0);
      noMediaWork(2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
