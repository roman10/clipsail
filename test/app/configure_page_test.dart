import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/configure_page.dart';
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
    expect(fixture.session.jobs.records, isEmpty);
    expect(fixture.engine.videoCount, 0);
    await tester.pumpWidget(const SizedBox());
  });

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
    await tester.scrollUntilVisible(
      find.textContaining('Estimated size:'),
      200,
    );
    expect(find.textContaining('Estimated size:'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.widgetWithText(FilledButton, 'Convert to MP4'),
      200,
    );
    await tester.ensureVisible(
      find.widgetWithText(FilledButton, 'Convert to MP4'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Convert to MP4'));
    await tester.tap(find.widgetWithText(FilledButton, 'Convert to MP4'));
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
