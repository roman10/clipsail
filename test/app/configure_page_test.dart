import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/features/configure/setup_section.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';
import '../support/media_setup_fixture.dart';

void main() {
  late SessionFixture fixture;
  setUp(() async {
    fixture = await SessionFixture.create();
    fixture.input.displayName = 'Holiday.mov';
    await fixture.session.acquire(InputKind.files);
  });
  tearDown(() => fixture.dispose());

  testWidgets('HDR output changes are visible before an explicit Start', (
    tester,
  ) async {
    fixture.engine.onProbe = (_) async => const MediaInfo(
      format: 'mov',
      duration: Duration(seconds: 10),
      streams: [
        MediaStreamInfo(
          type: 'video',
          codec: 'hevc',
          width: 3840,
          height: 2160,
          frameRate: 60,
          pixelFormat: 'yuv420p10le',
          colorTransfer: 'arib-std-b67',
        ),
      ],
    );
    await tester.runAsync(() => fixture.session.acquire(InputKind.files));
    await pumpMediaSetup(
      tester,
      fixture.session,
      MaterialApp(
        home: ConfigurePage(
          session: fixture.session,
          onStart: (_) async => fail('Review must not start conversion'),
        ),
      ),
    );
    final notice = find.textContaining('HDR will be converted to SDR');
    await revealMediaSetup(tester, notice);
    expect(notice, findsOneWidget);
    expect(
      find.textContaining('source preview shows the original file'),
      findsOneWidget,
    );
    expect(
      find.text('Resolution reduced from 3840 × 2160 to 1920 × 1080.'),
      findsOneWidget,
    );
    expect(find.text('Frame rate reduced from 60 to 30 fps.'), findsOneWidget);
    // All three warnings sit in one notice right after the output summary,
    // before the Edit tools.
    final box = find.byType(SetupNotice);
    expect(box, findsOneWidget);
    for (final text in [
      'HDR will be converted to SDR',
      'Resolution reduced',
      'Frame rate reduced',
    ]) {
      expect(
        find.descendant(of: box, matching: find.textContaining(text)),
        findsOneWidget,
      );
    }
    expect(
      tester.getTopLeft(box).dy,
      greaterThan(tester.getTopLeft(find.byType(OutputSummaryRow)).dy),
    );
    expect(
      tester.getTopLeft(box).dy,
      lessThan(tester.getTopLeft(find.byType(MediaEditControls)).dy),
    );
    expect(find.text('MOV · HEVC → MP4 · H.264'), findsOneWidget);
    expect(fixture.session.jobs.records, isEmpty);
    expect(fixture.engine.videoCount, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Make smaller shows quality warnings as a notice under the choices',
    (tester) async {
      fixture.engine.onProbe = (_) async => const MediaInfo(
        format: 'mov',
        duration: Duration(seconds: 10),
        streams: [
          MediaStreamInfo(
            type: 'video',
            codec: 'h264',
            width: 3840,
            height: 2160,
            frameRate: 60,
            pixelFormat: 'yuv420p',
          ),
        ],
      );
      await tester.runAsync(() => fixture.session.acquire(InputKind.files));
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          home: ConfigurePage(
            session: fixture.session,
            compression: true,
            onStart: (_) async => fail('Review must not start conversion'),
          ),
        ),
      );
      final box = find.byType(SetupNotice);
      await revealMediaSetup(tester, box);
      expect(box, findsOneWidget);
      expect(
        find.descendant(
          of: box,
          matching: find.textContaining('Frame rate reduced'),
        ),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(box).dy,
        greaterThan(tester.getBottomLeft(find.text('Higher quality')).dy),
      );
      expect(
        tester.getTopLeft(box).dy,
        lessThan(tester.getTopLeft(find.text('Edit')).dy),
      );
      expect(
        tester.getTopLeft(find.text('Quality')).dy,
        lessThan(tester.getTopLeft(find.byType(MediaEditControls)).dy),
      );
      // No tagline, introduction or estimate disclaimer: the page is its
      // sections, the notice and one footnote, with the estimate in the bar.
      tester.view.physicalSize = const Size(420, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await settleMediaSetup(tester, fixture.session);
      expect(setupHeadings(tester), ['Quality', 'Edit', 'Output']);
      expect(looseSetupText(tester), isEmpty);
      expect(find.byType(SetupFootnote), findsOneWidget);
      expect(fixture.engine.videoCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('shows the reviewed source and serializes repeated Start taps', (
    tester,
  ) async {
    final pending = Completer<void>();
    var starts = 0;
    await pumpMediaSetup(
      tester,
      fixture.session,
      MaterialApp(
        home: ConfigurePage(
          session: fixture.session,
          onStart: (plan) {
            starts++;
            return pending.future;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Holiday.mov'), findsOneWidget);
    // The bar shows original → estimate; this tiny source cannot shrink.
    expect(
      find
          .descendant(
            of: find.byType(SetupBar),
            matching: find.textContaining('≈ '),
          )
          .hitTestable(),
      findsOneWidget,
    );
    expect(find.text('Larger than original · estimate'), findsOneWidget);
    expect(find.textContaining('Estimated size:'), findsNothing);
    final start = find.widgetWithText(FilledButton, 'Convert to MP4');
    expect(start.hitTestable(), findsOneWidget);
    await tester.pumpAndSettle();
    await tester.tap(start);
    await tester.tap(start);
    await tester.pump();
    expect(starts, 1);
    expect(find.text('Starting…'), findsOneWidget);
    pending.complete();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'an audio-only selection has an explanation and no Start action',
    (tester) async {
      fixture.engine.onProbe = (_) async => const MediaInfo(
        format: 'mp3',
        duration: Duration(seconds: 10),
        streams: [MediaStreamInfo(type: 'audio', codec: 'mp3')],
      );
      await tester.runAsync(() => fixture.session.acquire(InputKind.files));
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          home: ConfigurePage(
            session: fixture.session,
            onStart: (_) async => fail('Unsupported input was started'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('This file has no video track.'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Convert to MP4'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
