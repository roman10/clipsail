import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/choice_list.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/media_preview.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/features/configure/setup_section.dart';
import 'package:video_converter/features/configure/source_summary_card.dart';
import 'package:video_converter/shared/widgets/page_heading.dart';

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

Finder _setupPage() => find.byWidgetPredicate(
  (widget) => widget is ConfigurePage || widget is AudioConfigurePage,
);

/// Setup's section titles in order. A tagline heading would appear here.
List<String> setupHeadings(WidgetTester tester) => [
  for (final heading in tester.widgetList<PageHeading>(
    find.descendant(of: _setupPage(), matching: find.byType(PageHeading)),
  ))
    heading.text,
];

/// Built text on a setup page that belongs to no control, section, notice or
/// footnote: introductions, taglines and disclaimers. Use a tall window so the
/// lazy list builds everything.
List<String> looseSetupText(WidgetTester tester) => [
  for (final element
      in find
          .descendant(of: _setupPage(), matching: find.byType(Text))
          .evaluate())
    if (!_ownedSetupText(element)) (element.widget as Text).data ?? '',
];

bool _ownedSetupText(Element element) {
  var owned = false;
  element.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is ConfigurePage || widget is AudioConfigurePage) return false;
    owned =
        widget is AppBar ||
        widget is ButtonStyleButton ||
        widget is ChoiceList ||
        widget is MediaEditControls ||
        widget is MediaPreview ||
        widget is PageHeading ||
        widget is SetupBar ||
        widget is SetupFootnote ||
        widget is SetupNotice ||
        widget is SetupSection ||
        widget is SourceSummaryCard;
    return !owned;
  });
  return owned;
}
