import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/shared/media_labels.dart';
import 'package:video_converter/shared/native_ui_ids.dart';

Widget _bar(SetupBar bar, {double textScale = 1}) => MaterialApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(textScaler: TextScaler.linear(textScale)),
    child: child!,
  ),
  home: Scaffold(bottomNavigationBar: bar),
);

double _meterFraction(WidgetTester tester) => tester
    .widget<FractionallySizedBox>(
      find.descendant(
        of: find.byKey(const ValueKey('setup-estimate-meter')),
        matching: find.byType(FractionallySizedBox),
      ),
    )
    .widthFactor!;

void main() {
  test('size ranges share a unit and collapse when both ends match', () {
    expect(mediaSizeRange(1700000, 4400000), '1.7–4.4 MB');
    expect(mediaSizeRange(850000, 2200000), '850.0 KB–2.2 MB');
    expect(mediaSizeRange(1700000, 1700000), '1.7 MB');
    expect(mediaSizeRange(1700000, 1710000), '1.7 MB');
    expect(mediaSizeRange(500, 900), '500–900 bytes');
  });

  testWidgets('shows original → estimate, the saving and a meter', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    await tester.pumpWidget(
      _bar(
        SetupBar(
          label: 'Make smaller',
          actionIdentifier: NativeUiIds.input('attempt-1', 'start'),
          originalBytes: 3200000,
          estimatedBytes: 1700000,
          onPressed: () => taps++,
        ),
      ),
    );
    expect(find.text('3.2 MB →'), findsOneWidget);
    expect(find.text('≈ 1.7 MB'), findsOneWidget);
    expect(find.text('47% smaller · estimate'), findsOneWidget);
    expect(_meterFraction(tester), closeTo(1.7 / 3.2, .0001));
    // The estimate is the loudest figure in the bar.
    final after = tester.widget<Text>(find.text('≈ 1.7 MB')).style!.fontSize!;
    final before = tester.widget<Text>(find.text('3.2 MB →')).style!.fontSize!;
    expect(after, greaterThan(before));
    final summary = find.bySemanticsLabel(
      '3.2 MB to about 1.7 MB. 47% smaller · estimate',
    );
    expect(summary, findsOneWidget);
    expect(
      tester
          .getSemantics(summary)
          .getSemanticsData()
          .flagsCollection
          .isLiveRegion,
      isTrue,
    );
    // The Start ID belongs to the button alone, never the estimate.
    final start = tester.getSemantics(
      find.bySemanticsIdentifier(NativeUiIds.input('attempt-1', 'start')),
    );
    expect(start.getSemanticsData().label, 'Make smaller');
    await tester.tap(find.byType(FilledButton));
    expect(taps, 1);
    semantics.dispose();
  });

  testWidgets(
    'a caller detail replaces the saving and a growth fills the meter',
    (tester) async {
      await tester.pumpWidget(
        _bar(
          SetupBar(
            label: 'Make smaller',
            originalBytes: 1000000,
            estimatedBytes: 1400000,
            detail: 'May not get smaller · estimate',
            onPressed: null,
          ),
        ),
      );
      expect(find.text('1.0 MB →'), findsOneWidget);
      expect(find.text('≈ 1.4 MB'), findsOneWidget);
      expect(find.text('May not get smaller · estimate'), findsOneWidget);
      expect(find.textContaining('% smaller'), findsNothing);
      expect(_meterFraction(tester), 1);
    },
  );

  testWidgets('a larger estimate explains its red meter', (tester) async {
    await tester.pumpWidget(
      _bar(
        SetupBar(
          label: 'Convert to MP4',
          originalBytes: 1000000,
          estimatedBytes: 1400000,
          onPressed: () {},
        ),
      ),
    );
    expect(find.text('Larger than original · estimate'), findsOneWidget);
    expect(find.text('Estimate'), findsNothing);
  });

  testWidgets('without a saving the secondary line only says estimate', (
    tester,
  ) async {
    await tester.pumpWidget(
      _bar(
        SetupBar(
          label: 'Convert to MP4',
          originalBytes: 214000000,
          estimatedBytes: 214000000,
          onPressed: () {},
        ),
      ),
    );
    expect(find.text('Estimate'), findsOneWidget);
    expect(find.textContaining('% smaller'), findsNothing);
  });

  testWidgets('summary-only callers keep the plain line and no meter', (
    tester,
  ) async {
    await tester.pumpWidget(
      _bar(
        SetupBar(
          label: 'Extract audio',
          summary: 'Estimated size: 3.1 MB',
          onPressed: () {},
        ),
      ),
    );
    expect(find.text('Estimated size: 3.1 MB'), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-estimate-meter')), findsNothing);
    expect(find.textContaining('→'), findsNothing);
  });

  testWidgets(
    'a range estimate shows both ends, a saving range and a longer meter',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        _bar(
          SetupBar(
            label: 'Make smaller',
            originalBytes: 10000000,
            estimatedBytes: 1700000,
            estimatedMaxBytes: 4400000,
            onPressed: () {},
          ),
        ),
      );
      expect(find.text('≈ 1.7–4.4 MB'), findsOneWidget);
      expect(find.text('56–83% smaller · estimate'), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          '10.0 MB to about 1.7–4.4 MB. 56–83% smaller · estimate',
        ),
        findsOneWidget,
      );
      final meter = find.descendant(
        of: find.byKey(const ValueKey('setup-estimate-meter')),
        matching: find.byType(FractionallySizedBox),
      );
      expect(
        tester
            .widgetList<FractionallySizedBox>(meter)
            .map((w) => w.widthFactor),
        [closeTo(.44, .0001), closeTo(.17, .0001)],
      );
      // Both fills must actually paint across the bar's full height.
      final bar = tester.getSize(
        find.byKey(const ValueKey('setup-estimate-meter')),
      );
      final fills = find.descendant(
        of: meter,
        matching: find.byType(ColoredBox),
      );
      final sizes = [
        for (final e in fills.evaluate())
          tester.getSize(find.byWidget(e.widget)),
      ];
      expect(sizes, hasLength(2));
      expect(sizes.map((s) => s.height), everyElement(bar.height));
      expect(sizes[0].width, closeTo(bar.width * .44, 1));
      expect(sizes[1].width, closeTo(bar.width * .17, 1));
      semantics.dispose();
    },
  );

  testWidgets(
    'a range reaching the original size says "up to", never a floor',
    (tester) async {
      await tester.pumpWidget(
        _bar(
          SetupBar(
            label: 'Make smaller',
            originalBytes: 3200000,
            estimatedBytes: 1700000,
            estimatedMaxBytes: 4400000,
            onPressed: () {},
          ),
        ),
      );
      expect(find.text('≈ 1.7–4.4 MB'), findsOneWidget);
      expect(find.text('Up to 47% smaller · estimate'), findsOneWidget);
    },
  );

  testWidgets('the range fits at 320 px and 200% text without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _bar(
        SetupBar(
          label: 'Make smaller',
          originalBytes: 214000000,
          estimatedBytes: 27900000,
          estimatedMaxBytes: 74100000,
          onPressed: () {},
        ),
        textScale: 2,
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('≈ 27.9–74.1 MB'), findsOneWidget);
    expect(find.byType(FilledButton).hitTestable(), findsOneWidget);
  });

  testWidgets('wraps at 320 px and 200% text without overflow', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _bar(
        SetupBar(
          label: 'Make smaller',
          originalBytes: 214000000,
          estimatedBytes: 41000000,
          onPressed: () {},
        ),
        textScale: 2,
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('81% smaller · estimate'), findsOneWidget);
    expect(find.byType(FilledButton).hitTestable(), findsOneWidget);
  });

  testWidgets('a lasting disabled reason is its own live node and wraps', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const reason = 'You can start when the current conversion finishes.';
    final line = find.byKey(const ValueKey('setup-start-reason'));
    final id = NativeUiIds.input('attempt-1', 'start-reason');
    Widget bar({VoidCallback? onPressed}) => _bar(
      SetupBar(
        label: 'Make smaller',
        actionIdentifier: NativeUiIds.input('attempt-1', 'start'),
        originalBytes: 214000000,
        estimatedBytes: 41000000,
        onPressed: onPressed,
        disabledReason: reason,
        disabledReasonIdentifier: id,
      ),
      textScale: 2,
    );

    // A wait shorter than the delay never shows the line, and the next wait
    // starts counting again.
    const almost = Duration(milliseconds: 450);
    await tester.pumpWidget(bar());
    await tester.pump(almost);
    expect(line, findsNothing);
    await tester.pumpWidget(bar(onPressed: () {}));
    await tester.pump(SetupBar.disabledReasonDelay);
    expect(line, findsNothing);
    await tester.pumpWidget(bar());
    await tester.pump(almost);
    expect(line, findsNothing);
    await tester.pump(const Duration(milliseconds: 50));
    expect(line, findsOneWidget);

    expect(tester.takeException(), isNull);
    final text = tester.renderObject<RenderParagraph>(
      find.descendant(of: line, matching: find.byType(RichText)),
    );
    expect(text.didExceedMaxLines, isFalse);
    expect(
      text.size.height,
      greaterThan(
        text.getFullHeightForCaret(const TextPosition(offset: 0)) * 1.5,
      ),
    );
    final node = tester
        .getSemantics(find.bySemanticsIdentifier(id))
        .getSemanticsData();
    expect(node.label, reason);
    expect(node.flagsCollection.isLiveRegion, isTrue);
    expect(node.flagsCollection.isButton, isFalse);
    expect(
      tester
          .getSemantics(
            find.bySemanticsIdentifier(NativeUiIds.input('attempt-1', 'start')),
          )
          .getSemanticsData()
          .label,
      'Make smaller',
    );

    await tester.pumpWidget(bar(onPressed: () {}));
    expect(line, findsNothing);
    semantics.dispose();
  });
}
