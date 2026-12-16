import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/inputs/input_types.dart';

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

  // Loose text joins its nearest semantics ancestor, so a screen reader read
  // the kept length, file name, duration and footnote as one long element.
  for (final (name, page) in <(String, Widget Function())>[
    (
      'Convert to MP4',
      () => ConfigurePage(session: f.session, onStart: (_) async {}),
    ),
    (
      'Extract audio',
      () => AudioConfigurePage(session: f.session, onStart: (_) async {}),
    ),
  ]) {
    testWidgets('$name reads file, kept length and notes separately', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(420, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pumpMediaSetup(tester, f.session, MaterialApp(home: page()));

      expect(find.bySemanticsLabel(RegExp(r'^Recital\.mp4\n')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^\d+:\d\d kept$')), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          RegExp(r'^[^\n]*Your original stays unchanged\.'),
        ),
        findsOneWidget,
      );
      semantics.dispose();
    });
  }
}
