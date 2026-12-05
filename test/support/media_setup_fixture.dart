import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';

/// Setup's capabilities FutureBuilder creates the player on a later frame.
/// Its independent strip fallback verifies real private files under app ownership;
/// fake animation settling alone cannot drain filesystem/hash streams.
Future<void> pumpMediaSetup(
  WidgetTester tester,
  ConverterSession session,
  Widget widget,
) async {
  await tester.runAsync(() async {
    await tester.pumpWidget(widget);
    await tester.pumpAndSettle();
  });
  await settleMediaSetup(tester, session);
}

/// Lazy lists can recreate a preview while revealing a control. Drain that real
/// owner too before asserting readiness, without bypassing it or weakening Start.
Future<void> settleMediaSetup(
  WidgetTester tester,
  ConverterSession session,
) async {
  await tester.pumpAndSettle();
  for (var count = 0; count < 100; count++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (!session.isBusy && !tester.binding.hasScheduledFrame) return;
  }
  fail('Setup preview operation did not drain before reviewing controls');
}

/// The visible Setup route's vertical content, excluding preview strips and
/// the retained source chooser below an iOS sheet.
Finder mediaSetupScrollable() => find
    .descendant(
      of: find.byWidgetPredicate(
        (widget) => widget is ConfigurePage || widget is AudioConfigurePage,
      ),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    )
    .first;

Future<void> revealMediaSetup(
  WidgetTester tester,
  Finder target, {
  double delta = 180,
}) async {
  await tester.scrollUntilVisible(
    target,
    delta,
    scrollable: mediaSetupScrollable(),
    maxScrolls: 60,
  );
  await tester.ensureVisible(target);
}
