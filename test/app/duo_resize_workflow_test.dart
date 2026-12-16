import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/processing/processing_page.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/storage/result_thumbnail_store.dart';

import '../support/session_fixture.dart';
import '../support/thumbnail_image.dart';

void main() {
  testWidgets(
    'live resizing keeps one active conversion and one verified save',
    (tester) async {
      final fixture = (await tester.runAsync(SessionFixture.create))!;
      Completer<void>? releaseEncode;
      final releaseWrite = Completer<void>();
      late Future<void> running;
      try {
        fixture.platform.onWrite = () => releaseWrite.future;
        await tester.runAsync(() async {
          final enteredEncode = Completer<void>();
          releaseEncode = Completer<void>();
          fixture.engine.onVideo = (input, directory, settings) async {
            enteredEncode.complete();
            await releaseEncode!.future;
            return fixture.engine.publishVideo(input, directory, settings);
          };
          await fixture.session.acquire(InputKind.files);
          final plan = ConversionPlan.mp4(
            source: fixture.session.source!,
            capabilities: await fixture.engine.initialize(),
            encoder: VideoEncoder.mediaCodec,
          );
          running = fixture.session.convertVideo(plan);
          await enteredEncode.future;
        });
        final jobId = fixture.session.currentJob!.id;
        final request = fixture.session.currentJob!.request.toJson();

        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        Future<Rect> resize(Size size, FakeViewPadding insets) async {
          tester.view.physicalSize = size;
          tester.view.padding = insets;
          tester.view.viewPadding = insets;
          await tester.pump();
          expect(tester.takeException(), isNull);
          return Rect.fromLTRB(
            insets.left,
            insets.top,
            size.width - insets.right,
            size.height - insets.bottom,
          );
        }

        const outer = Size(466, 678);
        const open = Size(951, 669);
        const split = Size(420, 669);
        const trailing = FakeViewPadding(right: 80, bottom: 24);
        const leading = FakeViewPadding(left: 80, bottom: 24);
        await resize(outer, trailing);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: ProcessingPage(session: fixture.session, jobId: jobId),
          ),
        );
        final stop = find.byTooltip('Cancel conversion');
        for (final (size, insets) in [
          (open, trailing),
          (split, leading),
          (split, trailing),
          (outer, trailing),
        ]) {
          final safe = await resize(size, insets);
          expect(find.text('50% of processing'), findsOneWidget);
          _expectInside(tester.getRect(stop), safe);
          expect(fixture.session.currentJob!.id, jobId);
          expect(fixture.session.currentJob!.state, JobState.processing);
          expect(fixture.session.currentJob!.request.toJson(), request);
          expect(fixture.engine.videoCount, 1);
        }

        await tester.runAsync(() async {
          fixture.engine.reportProgress!(.72);
        });
        await tester.pump();
        expect(find.text('72% of processing'), findsOneWidget);

        releaseEncode!.complete();
        await tester.runAsync(() => running);
        await tester.pumpAndSettle();
        final result = fixture.session.result!.file;
        final resultHash = await tester.runAsync(() => fileSha256(result));
        expect(fixture.session.currentJob!.state, JobState.completed);
        await tester.runAsync(
          () =>
              ResultThumbnailStore(fixture.root)
                  .write(resultHash!, thumbnailImage()),
        );
        await tester.ensureVisible(find.text('View result'));
        await tester.tap(find.text('View result'));

        final files = find.widgetWithText(FilledButton, 'Save to Files');
        await _waitFor(
          tester,
          () => find.byKey(const Key('result-open')).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        final resultScroll = find
            .descendant(
              of: find.byType(ResultView),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Scrollable &&
                    widget.axisDirection == AxisDirection.down,
              ),
            )
            .first;
        await tester.scrollUntilVisible(files, 160, scrollable: resultScroll);
        await tester.ensureVisible(files);
        await tester.pumpAndSettle();
        expect(files.hitTestable(), findsOneWidget);
        await _waitFor(
          tester,
          () => tester.widget<FilledButton>(files).onPressed != null,
        );
        await tester.tap(files);

        final confirm = find.widgetWithText(FilledButton, 'Save file');
        await _waitFor(
          tester,
          () =>
              confirm.evaluate().isNotEmpty &&
              tester.widget<FilledButton>(confirm).onPressed != null,
        );
        const name = 'Duo resize export';
        await tester.enterText(find.byKey(const Key('export-name')), name);
        final reviewSafe = await resize(open, trailing);
        await tester.pumpAndSettle();
        _expectInside(tester.getRect(confirm), reviewSafe);
        expect(
          find.text('Will save as: Duo-resize-export.mp4'),
          findsOneWidget,
        );
        expect(fixture.platform.chooseCount, 0);
        expect(fixture.platform.writeCount, 0);
        await tester.tap(confirm);

        await _waitFor(tester, () => fixture.platform.writeCount == 1);
        final attempt = fixture.session.currentJob!.exportAttemptId;
        expect(attempt, isNotNull);
        final cancelSave = find.widgetWithText(
          TextButton,
          'Cancel file action',
        );
        for (final (size, insets) in [
          (split, leading),
          (split, trailing),
          (outer, trailing),
        ]) {
          final safe = await resize(size, insets);
          await tester.ensureVisible(cancelSave);
          await tester.pump();
          _expectInside(tester.getRect(cancelSave), safe);
          // The pressed button shows the running save in place.
          expect(
            tester
                .widget<FilledButton>(
                  find.ancestor(
                    of: find.textContaining('Saving…'),
                    matching: find.byType(FilledButton),
                  ),
                )
                .onPressed,
            isNull,
          );
          expect(fixture.session.currentJob!.exportAttemptId, attempt);
          expect(fixture.session.currentJob!.exportState, ExportState.writing);
          expect(fixture.platform.chooseCount, 1);
          expect(fixture.platform.writeCount, 1);
        }

        releaseWrite.complete();
        await _waitFor(tester, () => !fixture.session.isBusy);
        expect(fixture.session.jobs.records, hasLength(1));
        final completed = fixture.session.currentJob!;
        expect(completed.id, jobId);
        expect(completed.request.toJson(), request);
        expect(completed.runCount, 1);
        expect(completed.state, JobState.completed);
        expect(completed.exportAttemptId, attempt);
        expect(completed.exportState, ExportState.saved);
        expect(completed.exportVerified, isTrue);
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text('Saved to Files'), findsOneWidget);
        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.widgetWithText(SnackBarAction, 'Open'), findsOneWidget);
        expect(find.text('Open saved copy'), findsOneWidget);
        expect(fixture.platform.chosenName, 'Duo-resize-export.mp4');
        expect(fixture.platform.chooseCount, 1);
        expect(fixture.platform.writeCount, 1);
        expect(fixture.platform.shareCount, 0);
        expect(fixture.engine.videoCount, 1);
        expect(await tester.runAsync(() => fileSha256(result)), resultHash);
        expect(tester.takeException(), isNull);
      } finally {
        if (releaseEncode?.isCompleted == false) releaseEncode!.complete();
        if (!releaseWrite.isCompleted) releaseWrite.complete();
        await _waitFor(tester, () => !fixture.session.isBusy);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(fixture.dispose);
      }
    },
  );
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 100 && !ready(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: 'Expected the current UI or operation state');
}

void _expectInside(Rect control, Rect safeArea) {
  expect(control.left, greaterThanOrEqualTo(safeArea.left));
  expect(control.right, lessThanOrEqualTo(safeArea.right));
  expect(control.top, greaterThanOrEqualTo(safeArea.top));
  expect(control.bottom, lessThanOrEqualTo(safeArea.bottom));
}
