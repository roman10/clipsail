import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/save_actions.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/platform/file_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture fixture;
  late ResultController controller;
  setUp(() async {
    fixture = await SessionFixture.create();
    await fixture.session.acquire(InputKind.files);
    await fixture.session.convertVideo(
      ConversionPlan.mp4(
        source: fixture.session.source!,
        capabilities: await fixture.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
      ),
    );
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

  testWidgets(
    'Files review shows the cached folder before Save and allows another folder',
    (tester) async {
      fixture.platform.savedFolderLabel = 'Holiday exports';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SaveActions(controller: controller)),
        ),
      );
      expect(fixture.platform.savedFolderLabelReads, 0);
      await tester.tap(find.text('Save to Files'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Last saved folder: Holiday exports.'),
        findsOneWidget,
      );
      expect(find.text('Choose a different folder'), findsOneWidget);
      final checkbox = tester.widget<CheckboxListTile>(
        find.byType(CheckboxListTile),
      );
      expect(checkbox.value, false);
      await tester.tap(find.text('Choose a different folder'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        true,
      );
      expect(fixture.platform.chooseCount, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(fixture.platform.chooseCount, 0);
      expect(fixture.platform.writeCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('unknown cached folder explicitly reviews a new selection', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SaveActions(controller: controller)),
      ),
    );
    await tester.tap(find.text('Save to Files'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Choose a folder when you save.'),
      findsOneWidget,
    );
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(fixture.platform.chooseCount, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  test('a Gallery save binds its destination and verifies bytes without re-encoding', () async {
    await controller.save('Holiday.mp4', target: SaveTarget.library);
    expect(fixture.platform.chosenTarget, SaveTarget.library);
    expect(controller.job!.exportVerified, isTrue);
    expect(controller.job!.exportSystemConfirmed, isFalse);
    expect(controller.job!.exportTarget, SaveTarget.library);
    expect(controller.job!.exportState, ExportState.saved);
    expect(fixture.engine.videoCount, 1);
  });

  test('Photos confirmation persists without claiming readback or current availability', () async {
    fixture.platform.confirmation = SaveConfirmation.systemConfirmed;
    await controller.save('Holiday.mp4', target: SaveTarget.library);
    expect(controller.job!.exportState, ExportState.saved);
    expect(controller.job!.exportVerified, isFalse);
    expect(controller.job!.exportSystemConfirmed, isTrue);
    expect(controller.job!.exportBytes, isNull);
    await fixture.session.jobs.initialize();
    expect(controller.job!.exportSystemConfirmed, isTrue);
    expect(controller.job!.exportTarget, SaveTarget.library);
    expect(fixture.platform.chooseCount, 1);
    expect(fixture.platform.writeCount, 1);
    await expectLater(
      fixture.session.jobs.openResult(controller.jobId, savedCopy: true),
      throwsA(isA<FileActionFailure>()),
    );
    expect(fixture.platform.openCount, 0);
  });

  test(
    'system confirmation cannot certify a Files save or read-only Files check',
    () async {
      fixture.platform.confirmation = SaveConfirmation.systemConfirmed;
      await controller.save('Holiday.mp4');
      expect(controller.job!.exportState, ExportState.failed);
      expect(controller.job!.exportSystemConfirmed, isFalse);
      fixture.platform.checkStatus = SaveCheckStatus.systemConfirmed;
      await controller.checkSave();
      expect(controller.job!.exportState, ExportState.interrupted);
      expect(controller.job!.exportSystemConfirmed, isFalse);
    },
  );

  test('permission denial preserves a completed result and allows an explicit Files retry', () async {
    fixture.platform.chooseError = FileActionError.permissionDenied;
    await controller.save('Holiday.mp4', target: SaveTarget.library);
    expect(controller.job!.state, JobState.completed);
    expect(controller.job!.exportState, ExportState.failed);
    expect(controller.artifact, isNotNull);
    expect(fixture.platform.writeCount, 0);
    fixture.platform.chooseError = null;
    await controller.save('Holiday.mp4');
    expect(controller.job!.exportVerified, isTrue);
    expect(controller.job!.exportTarget, SaveTarget.files);
    expect(fixture.engine.videoCount, 1);
  });

  test('library commit wins late cancellation and holds the operation until callback', () async {
    final entered = Completer<void>(), release = Completer<void>();
    fixture.platform.confirmation = SaveConfirmation.systemConfirmed;
    fixture.platform.libraryCommitWinsCancel = true;
    fixture.platform.onWrite = () {
      entered.complete();
      return release.future;
    };
    final saving = controller.save('Holiday.mp4', target: SaveTarget.library);
    await entered.future;
    await controller.cancelAction();
    expect(fixture.session.isBusy, isTrue);
    release.complete();
    await saving;
    expect(controller.job!.exportState, ExportState.saved);
    expect(controller.job!.exportSystemConfirmed, isTrue);
    expect(controller.job!.state, JobState.completed);
  });

  test('interrupted library save recovers without provider access and check cannot publish it', () async {
    await controller.save('Holiday.mp4', target: SaveTarget.library);
    final jobs = fixture.session.jobs;
    await jobs.store.save(
      controller.job!.update(
        exportState: ExportState.writing,
        exportVerified: false,
        exportSystemConfirmed: false,
      ),
    );
    await jobs.initialize();
    expect(controller.needsSaveReview, isTrue);
    expect(fixture.platform.checkCount, 0);
    fixture.platform.checkStatus = SaveCheckStatus.unknown;
    await controller.checkSave();
    expect(controller.job!.exportState, ExportState.interrupted);
    expect(fixture.platform.writeCount, 1);
    expect(fixture.platform.chooseCount, 1);
    fixture.platform.checkStatus = SaveCheckStatus.systemConfirmed;
    await controller.checkSave();
    expect(controller.job!.exportSystemConfirmed, isTrue);
    expect(controller.job!.exportVerified, isFalse);
    expect(fixture.platform.writeCount, 1);
  });

  test(
    'audio requests are rejected before any library/provider action',
    () async {
      final jobs = fixture.session.jobs;
      final audio = await jobs.store.create(
        fixture.session.source!.input.file,
        const JobRequest.audio(AudioTarget.mp3),
      );
      await jobs.initialize();
      await expectLater(
        jobs.saveResult(audio.id, target: SaveTarget.library),
        throwsA(
          isA<FileActionFailure>().having(
            (e) => e.code,
            'code',
            FileActionError.invalidResult,
          ),
        ),
      );
      expect(fixture.platform.chooseCount, 0);
      expect(fixture.platform.writeCount, 0);
      expect((await jobs.store.load(audio.id)).exportState, ExportState.none);
    },
  );

  test('old job records default to Files and no system confirmation', () {
    final old = controller.job!.toJson()
      ..remove('exportTarget')
      ..remove('exportSystemConfirmed');
    final record = JobRecord.fromJson(old);
    expect(record.exportTarget, SaveTarget.files);
    expect(record.exportSystemConfirmed, isFalse);
  });
}
