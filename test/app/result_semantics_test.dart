import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/native_ui_ids.dart';

import '../support/session_fixture.dart';

void main() {
  // Loose text joined the first row below it, so a screen reader announced most
  // of the page as the Save as preset button.
  testWidgets('result text and Save as preset are separate elements', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(420, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = (await tester.runAsync(
      () => SessionFixture.create(
        features: const FeaturePolicy(internalProEnabled: true),
      ),
    ))!;
    await tester.runAsync(() async {
      f.input.displayName = 'Recital.mov';
      await f.session.acquire(InputKind.files);
      await f.session.convertVideo(
        ConversionPlan.mp4(
          source: f.session.source!,
          capabilities: await f.engine.initialize(),
          encoder: VideoEncoder.mediaCodec,
        ),
      );
    });
    final id = f.session.currentJob!.id;
    await tester.pumpWidget(
      MaterialApp(
        home: ResultPage(session: f.session, jobId: id),
      ),
    );
    final name = find.text('Recital.mp4');
    for (var i = 0; i < 300 && name.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pump(const Duration(seconds: 1));

    expect(find.bySemanticsLabel('Recital.mp4'), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        RegExp(r'^Your original is unchanged\.[^\n]*share it\.$'),
      ),
      findsOneWidget,
    );
    final preset = find.bySemanticsIdentifier(
      NativeUiIds.job(id, 'save-preset'),
    );
    expect(preset, findsOneWidget);
    expect(
      tester.getSemantics(preset).getSemanticsData().label,
      'Save as preset',
    );
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(f.dispose);
  });
}
