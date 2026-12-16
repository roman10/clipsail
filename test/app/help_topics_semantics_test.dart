import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/help/help_page.dart';

void main() {
  {
    testWidgets(
      'help topics expose one node per topic',
      (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(const MaterialApp(home: HelpPage()));
        await tester.pumpAndSettle();

        List<SemanticsNode> all() {
          final nodes = <SemanticsNode>[];
          void walk(SemanticsNode n) {
            nodes.add(n);
            n.visitChildren((c) {
              walk(c);
              return true;
            });
          }

          walk(tester.getSemantics(find.byType(HelpPage)));
          return nodes;
        }

        bool standalone(SemanticsNode n) {
          final text = '${n.label} ${n.value} ${n.hint}'.trim().toLowerCase();
          return text == 'collapsed' || text == 'expanded';
        }

        expect(all().where(standalone), isEmpty);
        final topic = find.text('Supported devices');
        expect(tester.getSemantics(topic).label, 'Supported devices');
        expect(
          tester
              .getSemantics(topic)
              .getSemanticsData()
              .flagsCollection
              .isExpanded,
          Tristate.isFalse,
        );
        // Android's bridge drops the expanded flag, so the state is spoken
        // as a localized hint there; iOS keeps the native flag only.
        final android =
            Theme.of(tester.element(find.byType(HelpPage))).platform ==
            TargetPlatform.android;
        expect(
          tester.getSemantics(topic).hint,
          android ? 'Collapsed' : isEmpty,
        );
        await tester.tap(topic);
        await tester.pumpAndSettle();
        expect(all().where(standalone), isEmpty);
        expect(tester.getSemantics(topic).hint, android ? 'Expanded' : isEmpty);
        expect(
          tester
              .getSemantics(topic)
              .getSemanticsData()
              .flagsCollection
              .isExpanded,
          Tristate.isTrue,
        );
        handle.dispose();
      },
      variant: TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }
}
