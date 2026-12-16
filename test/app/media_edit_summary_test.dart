import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/processing/processing_page.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/media_edit_labels.dart';
import 'package:video_converter/shared/widgets/media_edit_summary.dart';

import '../support/session_fixture.dart';

const edits = MediaEdits(
  trimStart: Duration(milliseconds: 1125),
  trimEnd: Duration(milliseconds: 4750),
  quarterTurns: 3,
  flipHorizontal: true,
  flipVertical: true,
  mute: true,
);

void main() {
  test('labels retain exact requested range and rotation order', () {
    expect(mediaEditLabels(edits), [
      'Trim: 0:01.125 to 0:04.750',
      'Rotation: 270° clockwise',
      'Flipped horizontally',
      'Flipped vertically',
      'No sound',
    ]);
    expect(mediaEditLabels(const MediaEdits()), isEmpty);
    expect(mediaEditLabels(const MediaEdits(trimStart: Duration(seconds: 1))), [
      'Trim: 0:01.000 to end',
    ]);
    expect(
      mediaEditLabels(const MediaEdits(trimEnd: Duration(milliseconds: 100))),
      ['Trim: 0:00.000 to 0:00.100'],
    );
  });

  group('durable edited request', () {
    late SessionFixture fixture;
    late String jobId;
    setUp(() async {
      fixture = await SessionFixture.create();
      await fixture.session.acquire(InputKind.files);
      final plan = ConversionPlan.mp4(
        source: fixture.session.source!,
        capabilities: await fixture.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
        edits: edits,
      );
      await fixture.session.convertVideo(plan);
      jobId = fixture.session.currentJob!.id;
      await fixture.session.jobs.initialize();
      // A different current selection must not change the saved job's summary.
      await fixture.session.acquire(InputKind.files);
    });
    tearDown(() => fixture.dispose());

    testWidgets(
      'processing shows saved edits after recovery and a new selection',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ProcessingPage(session: fixture.session, jobId: jobId),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('No sound'), 200);
        expect(
          tester.widget<MediaEditSummary>(find.byType(MediaEditSummary)).edits,
          edits,
        );
        expect(find.text('Rotation: 270° clockwise'), findsOneWidget);
        expect(find.text('No sound'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('verified result shows the saved edit request', (tester) async {
      final controller = ResultController(fixture.session, jobId);
      await tester.runAsync(controller.load);
      expect(controller.artifact, isNotNull);
      await tester.pumpWidget(
        MaterialApp(home: ResultView(controller: controller)),
      );
      // Not pumpAndSettle: the arrival animations would advance fake time
      // far enough to start the optional preview work, which this test never
      // drains.
      await tester.pump(const Duration(milliseconds: 50));
      await tester.scrollUntilVisible(find.text('No sound'), 200);
      expect(
        tester.widget<MediaEditSummary>(find.byType(MediaEditSummary)).edits,
        edits,
      );
      expect(find.text('Trim: 0:01.125 to 0:04.750'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });
  });
}
