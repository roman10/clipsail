import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/media_preview.dart';
import 'package:video_converter/features/configure/setup_section.dart';
import 'package:video_converter/features/configure/source_summary_card.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/shared/widgets/page_content.dart';

import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final mode in ['video', 'compression', 'audio']) {
      testWidgets('$platform $mode reviews preview and edits before settings', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(760, 8000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final fixture = (await tester.runAsync(
          () => SessionFixture.create(
            features: const FeaturePolicy(internalProEnabled: true),
          ),
        ))!;
        addTearDown(fixture.dispose);
        fixture.input.displayName = 'Actual holiday original.mov';
        await tester.runAsync(() => fixture.session.acquire(InputKind.files));
        var starts = 0;
        await pumpMediaSetup(
          tester,
          fixture.session,
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: mode == 'audio'
                ? AudioConfigurePage(
                    session: fixture.session,
                    onStart: (_) async {
                      starts++;
                    },
                  )
                : ConfigurePage(
                    session: fixture.session,
                    compression: mode == 'compression',
                    onStart: (_) async {
                      starts++;
                    },
                  ),
          ),
        );
        final preview = find.byType(MediaPreview);
        final summary = find.byType(SourceSummaryCard);
        final edits = find.byType(MediaEditControls);
        expect(
          tester.getTopLeft(preview).dy,
          lessThan(tester.getTopLeft(summary).dy),
        );
        expect(
          tester.getTopLeft(summary).dy,
          lessThan(tester.getTopLeft(edits).dy),
        );
        expect(tester.widget<SourceSummaryCard>(summary).compact, isTrue);
        expect(find.text('Actual holiday original.mov'), findsOneWidget);
        if (mode == 'audio') {
          expect(
            tester.getTopLeft(edits).dy,
            lessThan(tester.getTopLeft(find.text('Format').first).dy),
          );
        } else {
          // The decision comes first: Quality (or the MP4 output summary)
          // sits between the source line and the Edit tools.
          final decision = find.text(
            mode == 'compression' ? 'Quality' : 'Output',
          );
          expect(
            tester.getTopLeft(summary).dy,
            lessThan(tester.getTopLeft(decision.first).dy),
          );
          expect(
            tester.getTopLeft(decision.first).dy,
            lessThan(tester.getTopLeft(edits).dy),
          );
          expect(
            tester.getTopLeft(find.text('Edit')).dy,
            lessThan(tester.getTopLeft(edits).dy),
          );
        }
        final output = find.byWidgetPredicate(
          (widget) => widget is SetupSection && widget.title == 'Output',
        );
        final options = find.byWidgetPredicate(
          (widget) => widget is SetupSection && widget.title == 'Options',
        );
        // Extract audio names its output in the Start bar instead of a
        // separate Output section.
        expect(output, mode == 'audio' ? findsNothing : findsOneWidget);
        expect(options, findsOneWidget);
        // Use and save share one Presets row that opens the manager.
        expect(
          find.descendant(of: options, matching: find.text('Presets')),
          findsOneWidget,
        );
        expect(find.text('Use preset'), findsNothing);
        expect(find.text('Save as preset'), findsNothing);
        if (mode != 'audio') expect(find.byType(ProBadge), findsNothing);
        // Settings sections are inset grouped on iOS only.
        final grouped = mode == 'audio' ? options : output;
        expect(
          find.descendant(
            of: grouped,
            matching: find.byType(CupertinoListSection),
          ),
          platform == TargetPlatform.iOS ? findsOneWidget : findsNothing,
        );
        expect(starts, 0);
        expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
        expect(fixture.session.jobs.records, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      });
    }

    testWidgets(
      '$platform 320px 200% Setup options scroll, speak and open without Start',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final semantics = tester.ensureSemantics();
        final fixture = (await tester.runAsync(
          () => SessionFixture.create(
            features: const FeaturePolicy(internalProEnabled: true),
          ),
        ))!;
        addTearDown(fixture.dispose);
        await tester.runAsync(() => fixture.session.acquire(InputKind.files));
        var starts = 0;
        await pumpMediaSetup(
          tester,
          fixture.session,
          MaterialApp(
            theme: ThemeData(platform: platform),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: ConfigurePage(
              session: fixture.session,
              compression: true,
              onStart: (_) async {
                starts++;
              },
            ),
          ),
        );
        final scroll = find
            .descendant(
              of: find.byType(PageContent),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Scrollable &&
                    widget.axisDirection == AxisDirection.down,
              ),
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('Advanced video'),
          180,
          scrollable: scroll,
          maxScrolls: 60,
        );
        await tester.ensureVisible(find.text('Advanced video'));
        await settleMediaSetup(tester, fixture.session);
        final row = find.widgetWithText(SetupActionRow, 'Advanced video');
        try {
          expect(
            tester.getSemantics(row),
            matchesSemantics(
              isButton: true,
              hasEnabledState: true,
              isEnabled: true,
              hasTapAction: true,
              hasFocusAction: platform == TargetPlatform.android,
              hasSelectedState: platform == TargetPlatform.android,
              isFocusable: platform == TargetPlatform.android,
              label: 'Advanced video\nResolution, frame rate and bitrate',
            ),
          );
        } finally {
          semantics.dispose();
        }
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Advanced video'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('Use custom dimensions'), findsOneWidget);
        expect(starts, 0);
        expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
        expect(fixture.session.jobs.records, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'Free Setup keeps preview and output without exposing Pro option actions',
    (tester) async {
      tester.view.physicalSize = const Size(760, 8000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = (await tester.runAsync(() => SessionFixture.create()))!;
      addTearDown(fixture.dispose);
      await tester.runAsync(() => fixture.session.acquire(InputKind.files));
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          home: ConfigurePage(
            session: fixture.session,
            compression: true,
            onStart: (_) async {
              fail('No Start gesture');
            },
          ),
        ),
      );
      expect(find.byType(MediaPreview), findsOneWidget);
      expect(find.text('Output'), findsOneWidget);
      expect(find.byType(SetupActionRow), findsNothing);
      expect(fixture.session.jobs.records, isEmpty);
      expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
