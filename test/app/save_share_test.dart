import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/save_actions.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/platform/file_types.dart';
import 'package:video_converter/platform/export_name.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture fixture;
  late ResultController controller;
  setUp(() async {
    fixture = await SessionFixture.create();
    await fixture.session.acquire(InputKind.files);
    final plan = ConversionPlan.mp4(
      source: fixture.session.source!,
      capabilities: await fixture.engine.initialize(),
      encoder: VideoEncoder.mediaCodec,
    );
    await fixture.session.convertVideo(plan);
    controller = ResultController(
      fixture.session,
      fixture.session.currentJob!.id,
    );
    await controller.load();
  });
  tearDown(() async {
    controller.dispose();
    await fixture.dispose();
  });

  test('normalization produces one visibly reviewable filename with the actual format', () {
    expect(
      ExportName.normalize('../Summer walk.mov', 'mp4'),
      'Summer-walk.mp4',
    );
    expect(ExportName.normalize('  ', 'mp3'), 'Converted.mp3');
    expect(ExportName.normalize('x' * 200, 'm4a').length, 124);
    expect(ExportName.normalize('holiday.MP4', 'mp4'), 'holiday.mp4');
  });
  test('invalid direct API names never reach a provider or replace a prior save state', () async {
    await controller.save('Holiday.mp4');
    final attempt = controller.job!.exportAttemptId;
    await expectLater(
      fixture.session.jobs.saveResult(controller.jobId, name: '../outside.mp4'),
      throwsA(
        isA<FileActionFailure>().having(
          (failure) => failure.code,
          'code',
          FileActionError.invalidName,
        ),
      ),
    );
    expect(fixture.platform.chooseCount, 1);
    expect(controller.job!.exportAttemptId, attempt);
    expect(controller.job!.exportVerified, isTrue);
  });
  test(
    'a named save verifies a copy without running the encoder again',
    () async {
      await controller.save('Holiday-walk.mp4');
      expect(fixture.platform.chosenName, 'Holiday-walk.mp4');
      expect(controller.job!.exportState, ExportState.saved);
      expect(controller.job!.state, JobState.completed);
      expect(fixture.engine.videoCount, 1);
      expect(controller.artifact, isNotNull);
    },
  );
  test('canceling selection retains the result and does not copy', () async {
    fixture.platform.chooseCanceled = true;
    await controller.save('Holiday.mp4');
    expect(fixture.platform.writeCount, 0);
    expect(controller.job!.exportState, ExportState.canceled);
    expect(controller.job!.state, JobState.completed);
    expect(controller.artifact, isNotNull);
  });
  test('canceling a copy keeps ownership until its callback drains', () async {
    final entered = Completer<void>(), release = Completer<void>();
    fixture.platform.onWrite = () {
      entered.complete();
      return release.future;
    };
    final saving = controller.save('Holiday.mp4');
    await entered.future;
    await controller.cancelAction();
    expect(controller.busy, isTrue);
    expect(fixture.session.isBusy, isTrue);
    expect(controller.canceling, isTrue);
    release.complete();
    await saving;
    expect(controller.job!.exportState, ExportState.canceled);
    expect(controller.job!.state, JobState.completed);
    expect(controller.artifact, isNotNull);
    expect(fixture.engine.videoCount, 1);
  });
  test('a verification mismatch cannot claim a saved copy', () async {
    fixture.platform.mismatch = true;
    await controller.save('Holiday.mp4');
    expect(controller.job!.exportVerified, isFalse);
    expect(controller.job!.exportState, ExportState.failed);
    expect(controller.job!.state, JobState.completed);
    expect(controller.actionMessage, contains('could not be verified'));
  });
  test(
    'sharing records a handoff rather than recipient delivery or a saved copy',
    () async {
      await controller.share();
      expect(controller.job!.exportState, ExportState.handedOff);
      expect(controller.job!.exportVerified, isFalse);
      expect(controller.actionMessage, equals('Share sheet closed.'));
      fixture.platform.shareOutcome = FileActionOutcome.saved;
      await controller.share();
      expect(controller.job!.exportState, ExportState.failed);
      expect(controller.job!.exportVerified, isFalse);
    },
  );
  test(
    'an incomplete read-only check retains uncertainty without another write',
    () async {
      await controller.save('Holiday.mp4');
      fixture.platform.checkStatus = SaveCheckStatus.incomplete;
      await controller.checkSave();
      expect(controller.needsSaveReview, isTrue);
      expect(fixture.platform.writeCount, 1);
      expect(controller.job!.state, JobState.completed);
    },
  );
  testWidgets(
    'filename preview matches the actual provider name and cancel does not save',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SaveActions(controller: controller),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Save to Files'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('export-name')),
        '../Summer walk.mov',
      );
      await tester.pump();
      expect(find.text('Will save as: Summer-walk.mp4'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(fixture.platform.chooseCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );
  for (final large in [false, true]) {
    testWidgets(
      'uncertain save remains untouched after review${large ? ' at 200 percent text' : ''}',
      (tester) async {
        if (large) {
          tester.view.physicalSize = const Size(320, 640);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        }
        await tester.runAsync(() async {
          await controller.save('Holiday.mp4');
          fixture.platform.checkStatus = SaveCheckStatus.unknown;
          await controller.checkSave();
        });
        final attempt = controller.job!.exportAttemptId;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: SaveActions(controller: controller),
              ),
            ),
          ),
        );
        // The persistent uncertain-save line sits above the buttons.
        await tester.ensureVisible(find.text('Save to Files'));
        await tester.tap(find.text('Save to Files'));
        await tester.pumpAndSettle();
        expect(find.text('An earlier save is uncertain'), findsOneWidget);
        expect(tester.takeException(), isNull);
        final explanation = tester.renderObject<RenderParagraph>(
          find.textContaining('A copy may already exist at the destination.'),
        );
        expect(
          explanation.size.height,
          greaterThanOrEqualTo(
            explanation.getMaxIntrinsicHeight(explanation.size.width),
          ),
        );
        await tester.tap(find.text('Not now'));
        await tester.pumpAndSettle();
        expect(controller.job!.exportAttemptId, attempt);
        expect(fixture.platform.chooseCount, 1);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
