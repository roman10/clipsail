import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/choice_list.dart';
import 'package:video_converter/features/configure/media_preview.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/features/configure/setup_section.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_player/video_player.dart';

import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';

void main() {
  late SessionFixture f;
  setUp(() async {
    f = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
    );
    f.input.displayName = 'Recital.mp4';
    await f.session.acquire(InputKind.files);
  });
  tearDown(() => f.dispose());

  testWidgets(
    'Extract audio leads with a compact player, short formats and one footnote',
    (tester) async {
      tester.view.physicalSize = const Size(420, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var starts = 0;
      await pumpMediaSetup(
        tester,
        f.session,
        MaterialApp(
          home: AudioConfigurePage(
            session: f.session,
            onStart: (_) async => starts++,
          ),
        ),
      );
      await settleMediaSetup(tester, f.session);

      // A video source gets the audio player and trim strip, not the frame.
      expect(find.byType(VideoPlayer), findsNothing);
      expect(
        find.descendant(
          of: find.byType(MediaPreview),
          matching: find.byKey(const ValueKey('trim-start')),
        ),
        findsOneWidget,
      );

      String summary() =>
          tester.widget<SetupBar>(find.byType(SetupBar)).summary!;
      // The bar carries what the Output section used to: size, format,
      // encoding and the kept duration.
      expect(summary(), matches(RegExp(r'^≈ .+ · MP3 · 128 kb/s · \d+:\d\d$')));
      expect(
        find.byWidgetPredicate(
          (widget) => widget is SetupSection && widget.title == 'Output',
        ),
        findsNothing,
      );
      expect(find.text('Output'), findsNothing);

      final formats = tester.widget<ChoiceList<AudioTarget>>(
        find.byType(ChoiceList<AudioTarget>),
      );
      final items = {for (final item in formats.items) item.value: item};
      expect(items.keys, AudioTarget.values);
      expect(items.values.map((item) => item.title), ['MP3', 'M4A', 'WAV']);
      expect(items[AudioTarget.mp3]!.description, 'Plays everywhere');
      expect(
        items[AudioTarget.m4a]!.description,
        'AAC, great on Apple devices',
      );
      expect(items[AudioTarget.wav]!.description, 'Uncompressed, for editing');
      // MP3 carries a real badge; WAV is unlocked here, so it has none.
      expect(items.values.map((item) => item.badge), [
        ChoiceBadge.recommended,
        null,
        null,
      ]);
      expect(find.text('Recommended'), findsOneWidget);
      // Each row carries an estimate; the selected one matches the bar.
      for (final item in items.values) {
        expect(item.detail, startsWith('≈ '));
      }
      expect(summary(), startsWith('${items[AudioTarget.mp3]!.detail} · '));

      // No tagline or introduction: only the sections and the one footnote.
      expect(setupHeadings(tester), ['Format', 'Options']);
      expect(looseSetupText(tester), [
        'Only the sound is kept, no video or cover art. Your original stays unchanged.',
      ]);
      expect(find.textContaining('Estimated size'), findsNothing);
      expect(find.textContaining('A new audio file is kept'), findsNothing);
      expect(
        find.text(
          'Only the sound is kept, no video or cover art. Your original stays unchanged.',
        ),
        findsOneWidget,
      );
      expect(find.text('Choose another file'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is SetupActionRow && widget.label == 'Presets',
        ),
        findsOneWidget,
      );
      expect(find.text('Use preset'), findsNothing);
      expect(find.text('Save as preset'), findsNothing);

      // WAV names its encoding in the bar and keeps a short size note.
      await tester.tap(find.text('WAV'));
      await settleMediaSetup(tester, f.session);
      // The built-in 48 kHz stereo default stays out of the bar; only a rate
      // or channel layout the user set is named.
      expect(
        summary(),
        matches(RegExp(r'^≈ [^·]+ · WAV · 16-bit PCM · \d+:\d\d$')),
      );
      expect(
        find.text('WAV is uncompressed, so the file is much larger.'),
        findsOneWidget,
      );
      expect(starts, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
