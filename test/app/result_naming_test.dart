import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture f;
  late ResultController controller;
  setUp(() async {
    f = await SessionFixture.create();
    await f.session.acquire(InputKind.files);
    await f.session.convertAudio(
      AudioConversionPlan.create(
        source: f.session.source!,
        capabilities: await f.engine.initialize(),
        target: AudioTarget.mp3,
      ),
    );
    controller = ResultController(f.session, f.session.currentJob!.id);
    await controller.load();
  });
  tearDown(() async {
    controller.dispose();
    await f.dispose();
  });
  test(
    'rename re-verifies output and preserves original/result/export bytes',
    () async {
      final input = f.session.source!.input.file;
      final output = controller.artifact!.result.file;
      final sourceBefore = await input.readAsBytes(),
          outputBefore = await output.readAsBytes();
      await controller.rename('Meeting-audio.mp3');
      expect(controller.resultName, 'Meeting-audio.mp3');
      expect(await input.readAsBytes(), sourceBefore);
      expect(await output.readAsBytes(), outputBefore);
      expect(f.platform.writeCount, 0);
      expect(f.engine.audioCount, 1);
      final reopened = ResultController(f.session, controller.jobId);
      await reopened.load();
      expect(reopened.resultName, 'Meeting-audio.mp3');
      reopened.dispose();
    },
  );
  test('changed result cannot acquire a new alias', () async {
    await controller.artifact!.result.file.writeAsString('changed');
    await controller.rename('Do-not-commit.mp3');
    expect(controller.resultName, isNull);
    expect(await f.session.resultNames.directory.exists(), isFalse);
    expect(f.engine.audioCount, 1);
  });
  test(
    'stale page refreshes current name after rejecting conflicting rename',
    () async {
      final stale = ResultController(f.session, controller.jobId);
      await stale.load();
      await controller.rename('First.mp3');
      await stale.rename('Stale.mp3');
      expect(stale.resultName, 'First.mp3');
      expect(stale.actionMessage, contains('Review the current name'));
      expect(
        (await f.session.resultNames.read(
          controller.jobId,
          controller.artifact!.resultSha256,
        ))?.name,
        'First.mp3',
      );
      stale.dispose();
    },
  );
  testWidgets('renamed name is the reviewed default for a future save', (
    tester,
  ) async {
    await tester.runAsync(() => controller.rename('My-audio.mp3'));
    await tester.pumpWidget(
      MaterialApp(home: ResultView(controller: controller)),
    );
    await tester.pumpAndSettle();
    expect(find.text('My-audio.mp3'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Save to Files'), 200);
    await tester.ensureVisible(find.text('Save to Files'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save to Files'));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(
      find.byKey(const Key('export-name')),
    );
    expect(field.controller!.text, 'My-audio.mp3');
    expect(find.text('Will save as: My-audio.mp3'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(f.platform.writeCount, 0);
    await tester.pumpWidget(const SizedBox());
  });
}
