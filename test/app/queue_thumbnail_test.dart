import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/queue/queue_row.dart';
import 'package:video_converter/features/queue/queue_thumbnail.dart';
import 'package:video_converter/features/queue/queue_page.dart' as batch;
import 'package:video_converter/features/queue/queue_reselect_page.dart';
import 'package:video_converter/features/queue/save_done_action.dart';
import 'package:video_converter/features/results/batch_results_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/queue/queue_record.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_thumbnail.dart';

import '../support/session_fixture.dart';
import '../support/thumbnail_image.dart';
import '../support/widget_thumbnail_drain.dart';

class _InputFrames extends ResultThumbnailGenerator {
  int calls = 0, cancels = 0;
  final entered = Completer<void>();
  Completer<void>? release;
  File? source;
  @override
  Future<Uint8List> generateInput(
    File input,
    File output,
    bool Function() current,
  ) async {
    calls++;
    source = input;
    if (!entered.isCompleted) entered.complete();
    await release?.future;
    return thumbnailImage();
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  String Function()? details,
}) async {
  // Receipt re-verification and scratch deletion use real file IO. Give each
  // pass the same real scheduling interval as its fake frame: 150 passes still
  // advance only three fake seconds, below the five-second owner timer.
  for (var frame = 0; frame < 150; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) return;
  }
  fail(
    'Queue thumbnail did not reach its expected bounded state${details == null ? '' : ': ${details()}'}',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SessionFixture f;
  late _InputFrames frames;
  late JobRecord job;
  late Directory temporary;
  late DateTime now;
  var sessionDisposed = false;
  var widgetOwnsCleanup = false;
  setUp(() async {
    sessionDisposed = false;
    widgetOwnsCleanup = false;
    now = DateTime.now().toUtc();
    temporary = await (await Directory(
      '.build/test-queue-thumbnails',
    ).create(recursive: true)).createTemp('queue-thumbnail-');
    frames = _InputFrames();
    f = await SessionFixture.create(
      thumbnailGenerator: frames,
      features: const FeaturePolicy(internalProEnabled: true),
      clock: () => now,
      thumbnailTemporaryDirectory: () async => temporary,
    );
    await f.session.acquire(InputKind.files);
    final input = f.session.source!.input;
    job = await f.session.jobs.store.create(
      input.file,
      const JobRequest.audio(AudioTarget.m4a),
    );
    await f.session.jobs.initialize();
  });
  tearDown(() async {
    // Plain tests start work in a real zone and keep their existing cleanup.
    // Widget fixtures are drained/deleted by runWidgetCase before that zone ends.
    if (!widgetOwnsCleanup) {
      if (frames.release != null && !frames.release!.isCompleted) {
        frames.release!.complete();
      }
      await f.session.stopLibraryThumbnail();
      await f.dispose(disposeSession: !sessionDisposed);
      await temporary.delete(recursive: true);
    }
  });

  Future<void> runWidgetCase(
    WidgetTester tester,
    Future<void> Function() body,
  ) async {
    widgetOwnsCleanup = true;
    try {
      await body();
    } finally {
      if (frames.release != null && !frames.release!.isCompleted) {
        frames.release!.complete();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await drainWidgetThumbnails(tester, f.session);
      // Failed drain deliberately retains the fixture: deletion is authorized
      // only after the media/IO owner has actually released.
      await tester.runAsync(() async {
        await f.dispose(disposeSession: !sessionDisposed);
        await temporary.delete(recursive: true);
      });
    }
  }

  test('waiting receipt read owns tools; full source change rejects pixels without jobs or cache writes', () async {
    frames.release = Completer<void>();
    final before = await File('${f.root.path}/jobs/${job.id}.json')
        .readAsBytes();
    final work = f.session.queueThumbnail(job, () => true);
    await frames.entered.future;
    expect(f.session.isBusy, isTrue);
    expect(f.session.isGeneratingThumbnail, isTrue);
    expect(frames.source!.path, f.session.source!.input.file.path);
    expect(await f.session.queueThumbnail(job, () => true), isNull);
    await frames.source!.writeAsBytes([9, 9, 9]);
    frames.release!.complete();
    expect(await work, isNull);
    expect(
      await File('${f.root.path}/jobs/${job.id}.json').readAsBytes(),
      before,
    );
    expect(f.engine.videoCount, 0);
    expect(f.engine.audioCount, 0);
    expect(
      await Directory('${f.root.path}/result-thumbnails-v1').exists(),
      isFalse,
    );
    expect(await temporary.list().length, 0);
  });
  test('source identity and expired ledger fail before native read', () async {
    final ledger = File(
      '${f.root.path}/input-retention/${f.session.source!.input.attempt}.json',
    );
    final value =
        jsonDecode(await ledger.readAsString()) as Map<String, dynamic>;
    value['sha256'] = 'f' * 64;
    await ledger.writeAsString(jsonEncode(value));
    expect(await f.session.queueThumbnail(job, () => true), isNull);
    expect(frames.calls, 0);
    value['sha256'] = job.sourceSha256;
    await ledger.writeAsString(jsonEncode(value));
    now = now.add(const Duration(days: 7));
    expect(await f.session.queueThumbnail(job, () => true), isNull);
    expect(frames.calls, 0);
  });
  test('expiry during read rejects publication and drains owner', () async {
    frames.release = Completer<void>();
    final work = f.session.queueThumbnail(job, () => true);
    await frames.entered.future;
    now = now.add(const Duration(days: 7));
    frames.release!.complete();
    expect(await work, isNull);
    expect(f.session.isBusy, isFalse);
  });
  test(
    'Start cancels and waits for thumbnail native drain before owning queue',
    () async {
      await f.session.queue.create('queue-thumbnail-start', [job.id]);
      frames.release = Completer<void>();
      final work = f.session.queueThumbnail(job, () => true);
      await frames.entered.future;
      var done = false;
      final start = f.session.startQueue().then((_) => done = true);
      await Future<void>.delayed(Duration.zero);
      expect(frames.cancels, 1);
      expect(done, isFalse);
      expect(f.engine.videoCount, 0);
      expect(f.engine.audioCount, 0);
      frames.release!.complete();
      expect(await work, isNull);
      await start;
      expect(f.engine.audioCount, 1);
      expect(f.session.jobs.records.single.state, JobState.completed);
      expect(f.session.isBusy, isFalse);
    },
  );
  test('foreground owner and stale wanted guards forbid all reads', () async {
    expect(await f.session.queueThumbnail(job, () => false), isNull);
    await f.session.withAppTools(() async {
      expect(await f.session.queueThumbnail(job, () => true), isNull);
    });
    f.session.sampleLifecycleChanged(AppLifecycleState.paused);
    expect(await f.session.queueThumbnail(job, () => true), isNull);
    expect(frames.calls, 0);
  });
  test('controller binds source, not reorder position; removes stale visible identity', () async {
    final c = QueueThumbnailController(f.session);
    expect(c.key(job), c.key(job.update(state: JobState.processing)));
    c.dispose();
    expect(c.image(job), isNull);
  });
  test('verified memory survives running promotion but never changed identity, deletion or expiry', () async {
    final c = QueueThumbnailController(f.session);
    final ready = Completer<void>();
    c.addListener(() {
      if (c.image(job) != null && !ready.isCompleted) ready.complete();
    });
    c.update([job], enabled: true);
    await ready.future.timeout(const Duration(seconds: 3));
    expect(c.image(job), thumbnailImage());
    final running = job.update(state: JobState.processing);
    await f.session.withAppTools(() async {
      c.update([running], enabled: true);
      expect(c.image(running), thumbnailImage());
      expect(frames.calls, 1);
    });
    expect(c.image(job.update(historyRemoved: true)), isNull);
    final changed = JobRecord.fromJson({
      ...job.toJson(),
      'sourceSha256': 'f' * 64,
    });
    expect(c.image(changed), isNull);
    now = now.add(const Duration(days: 8));
    expect(c.image(job), isNull);
    c.update([], enabled: false);
    c.dispose();
  });
  test(
    'hiding the tab during a running encode keeps the preview without a read',
    () async {
      final c = QueueThumbnailController(f.session);
      final ready = Completer<void>();
      c.addListener(() {
        if (c.image(job) != null && !ready.isCompleted) ready.complete();
      });
      c.update([job], enabled: true);
      await ready.future.timeout(const Duration(seconds: 3));
      final running = job.update(state: JobState.processing);
      await f.session.withAppTools(() async {
        c.update([], enabled: false); // Tab switched away mid-encode.
        await Future<void>.delayed(const Duration(milliseconds: 300));
        c.update([running], enabled: true); // Back on the Queue tab.
        expect(c.image(running), thumbnailImage());
      });
      expect(frames.calls, 1);
      await c.stop();
      expect(c.image(running), isNull);
      c.dispose();
    },
  );
  test('pause after first publication prevents a second row read between operations', () async {
    final second = await f.session.jobs.store.create(
      f.session.source!.input.file,
      job.request,
    );
    await f.session.jobs.initialize();
    final c = QueueThumbnailController(f.session);
    final first = Completer<void>();
    c.addListener(() {
      if (c.image(job) != null && !first.isCompleted) {
        c.pause();
        first.complete();
      }
    });
    c.update([job, second], enabled: true);
    await first.future.timeout(const Duration(seconds: 3));
    await Future<void>.delayed(Duration.zero);
    expect(frames.calls, 1);
    expect(c.image(second), isNull);
    c.dispose();
  });
  test('thumbnail lease is cleared before a new tools owner can enter release notification', () async {
    final releaseOther = Completer<void>();
    Future<void>? other;
    bool entered = false;
    bool? misclassified;
    void listener() {
      if (!entered && !f.session.isBusy && f.session.isGeneratingThumbnail) {
        entered = true;
        other = f.session.withAppTools(() async {
          misclassified = f.session.hasPreemptibleThumbnail;
          await releaseOther.future;
        });
      }
    }

    f.session.addListener(listener);
    try {
      expect(await f.session.queueThumbnail(job, () => true), thumbnailImage());
      expect(entered, isTrue);
      expect(misclassified, isFalse);
      expect(f.session.isBusy, isTrue);
      await f.session.startQueue();
      expect(f.session.isBusy, isTrue);
      expect(frames.cancels, 0);
    } finally {
      f.session.removeListener(listener);
      releaseOther.complete();
      await other;
    }
  });
  for (final action in ['Move later', 'Remove']) {
    testWidgets(
      'held preview drains before $action without removing drag controls',
      (tester) async {
        await runWidgetCase(tester, () async {
          tester.view.physicalSize = const Size(800, 1800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final second = (await tester.runAsync(() async {
            final second = await f.session.jobs.store.create(
              f.session.source!.input.file,
              job.request,
            );
            await f.session.jobs.initialize();
            await f.session.queue.create('queue-thumbnail-action', [
              job.id,
              second.id,
            ]);
            return second;
          }))!;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: batch.QueuePage(session: f.session, embedded: true),
              ),
            ),
          );
          frames.release = Completer<void>();
          var previewFinished = false;
          Uint8List? previewResult;
          await tester.runAsync(() async {
            unawaited(
              f.session.queueThumbnail(job, () => true).then((image) {
                previewResult = image;
                previewFinished = true;
              }),
            );
          });
          await _pumpUntil(tester, () => frames.entered.isCompleted);
          await tester.pump();
          expect(find.byType(SliverReorderableList), findsOneWidget);
          final row = find.byKey(ValueKey('queue-member-${job.id}'));
          if (action == 'Remove') {
            await tester.tap(
              find.descendant(of: row, matching: find.byIcon(Icons.close)),
            );
          } else {
            await tester.longPress(row);
            await tester.pumpAndSettle();
            await tester.tap(find.text(action));
          }
          await tester.pump();
          expect(frames.cancels, 1);
          expect(f.session.queue.record!.members.first.jobId, job.id);
          expect(
            f.session.queue.record!.members.first.state,
            QueueMemberState.waiting,
          );
          frames.release!.complete();
          await _pumpUntil(
            tester,
            () =>
                previewFinished &&
                !f.session.isBusy &&
                (action == 'Remove'
                    ? f.session.queue.record!.members.first.state ==
                          QueueMemberState.removed
                    : f.session.queue.record!.members.first.jobId == second.id),
            details: () =>
                'previewFinished=$previewFinished busy=${f.session.isBusy} thumbnail=${f.session.isGeneratingThumbnail} members=${f.session.queue.record!.members.map((m) => '${m.jobId}:${m.state.name}').join(',')}',
          );
          expect(previewResult, isNull);
          expect(f.engine.audioCount, 0);
          if (action == 'Remove') {
            expect(f.session.queueThumbnailEligible(job), isFalse);
            expect(
              await tester.runAsync(
                () => f.session.queueThumbnail(job, () => true),
              ),
              isNull,
            );
            expect(frames.calls, 1);
          }
          await tester.pumpWidget(const SizedBox.shrink());
        });
      },
    );
  }
  for (final newOwner in [false, true]) {
    testWidgets(
      'Save done drains a held preview and rechecks new owner=$newOwner',
      (tester) async {
        await runWidgetCase(tester, () async {
          final done = (await tester.runAsync(() async {
            await f.session.convertVideo(
              ConversionPlan.mp4(
                source: f.session.source!,
                capabilities: await f.engine.initialize(),
                encoder: VideoEncoder.mediaCodec,
              ),
            );
            return f.session.jobs.records.firstWhere(
              (j) => j.state == JobState.completed,
            );
          }))!;
          await tester.pumpWidget(
            MaterialApp(
              home: ListenableBuilder(
                listenable: f.session,
                builder: (context, _) => Scaffold(
                  body: SaveDoneAction(session: f.session, jobIds: {done.id}),
                ),
              ),
            ),
          );
          frames.release = Completer<void>();
          var previewFinished = false;
          Uint8List? previewResult;
          await tester.runAsync(() async {
            unawaited(
              f.session.queueThumbnail(job, () => true).then((image) {
                previewResult = image;
                previewFinished = true;
              }),
            );
          });
          await _pumpUntil(tester, () => frames.entered.isCompleted);
          await tester.pump();
          expect(
            find.text(
              'Finish the current operation before selecting completed results.',
            ),
            findsNothing,
          );
          final callback = tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Save 1 result'),
              )
              .onPressed!;
          callback();
          await tester.pump();
          expect(frames.cancels, 1);
          expect(find.byType(BatchResultsPage), findsNothing);
          final releaseOther = Completer<void>();
          var otherFinished = false;
          var enteredOther = false;
          void listener() {
            if (newOwner && !enteredOther && !f.session.isBusy) {
              enteredOther = true;
              unawaited(
                f.session
                    .withAppTools(() => releaseOther.future)
                    .whenComplete(() => otherFinished = true),
              );
            }
          }

          f.session.addListener(listener);
          try {
            frames.release!.complete();
            await _pumpUntil(
              tester,
              () =>
                  previewFinished &&
                  !f.session.isGeneratingThumbnail &&
                  (newOwner
                      ? enteredOther
                      : find.byType(BatchResultsPage).evaluate().isNotEmpty &&
                            !f.session.isBusy),
            );
            expect(previewResult, isNull);
            if (newOwner) {
              expect(find.byType(BatchResultsPage), findsNothing);
              expect(f.session.hasPreemptibleThumbnail, isFalse);
              expect(f.session.isBusy, isTrue);
            } else {
              expect(find.byType(BatchResultsPage), findsOneWidget);
            }
            expect(f.engine.videoCount, 1);
            expect(f.engine.audioCount, 0);
          } finally {
            f.session.removeListener(listener);
            releaseOther.complete();
            if (enteredOther) {
              await _pumpUntil(
                tester,
                () => otherFinished && !f.session.isBusy,
              );
            }
          }
          await tester.pumpWidget(const SizedBox.shrink());
        });
      },
    );
  }
  for (final change in ['none', 'owner', 'membership']) {
    testWidgets(
      'held preview reselection rechecks $change before opening one route',
      (tester) async {
        await runWidgetCase(tester, () async {
          final original = (await tester.runAsync(() async {
            await f.session.queue.create('thumbnail-reselect', [job.id]);
            await f.session.jobs.store.save(
              job.update(
                state: JobState.failed,
                error: MediaError.inputUnavailable,
              ),
            );
            await f.session.jobs.initialize();
            final record = f.session.queue.record!;
            await f.session.queue.store.save(
              record.update(
                members: [
                  QueueMember(jobId: job.id, state: QueueMemberState.failed),
                ],
              ),
              expectedRevision: record.revision,
            );
            await f.session.queue.initialize();
            return File('${f.root.path}/jobs/${job.id}.json').readAsBytes();
          }))!;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: batch.QueuePage(session: f.session, embedded: true),
              ),
            ),
          );
          frames.release = Completer<void>();
          var previewFinished = false;
          await tester.runAsync(() async {
            unawaited(
              f.session
                  .queueThumbnail(job, () => true)
                  .then((_) => previewFinished = true),
            );
          });
          await _pumpUntil(tester, () => frames.entered.isCompleted);
          final row = find.byKey(ValueKey('queue-member-${job.id}'));
          await tester.ensureVisible(row);
          await tester.pump();
          final callback = tester
              .widget<QueueRow>(row)
              .actions
              .singleWhere((a) => a.label == 'Reselect original')
              .onSelected;
          callback();
          await tester.pump();
          expect(frames.cancels, 1);
          expect(find.byType(QueueReselectPage), findsNothing);
          var ownerEntered = false, ownerFinished = false;
          final releaseOwner = Completer<void>();
          void listener() {
            if (change == 'owner' && !ownerEntered && !f.session.isBusy) {
              ownerEntered = true;
              unawaited(
                f.session
                    .withAppTools(() => releaseOwner.future)
                    .whenComplete(() => ownerFinished = true),
              );
            }
          }

          f.session.addListener(listener);
          try {
            if (change == 'membership') {
              await tester.runAsync(
                () => f.session.queue.removeWaiting(job.id),
              );
              await tester.pump();
            }
            frames.release!.complete();
            await _pumpUntil(
              tester,
              () =>
                  previewFinished &&
                  (change == 'owner' ? ownerEntered : !f.session.isBusy),
            );
            await tester.pumpAndSettle();
            expect(
              find.byType(QueueReselectPage),
              change == 'none' ? findsOneWidget : findsNothing,
            );
            expect(f.input.acquireCount, 1);
            expect(f.session.jobs.retainedRecords.map((j) => j.id), [job.id]);
            expect(
              f.session.queue.record!.members.single.state,
              change == 'membership'
                  ? QueueMemberState.removed
                  : QueueMemberState.failed,
            );
            expect(f.engine.audioCount, 0);
            expect(f.engine.videoCount, 0);
            expect(
              await tester.runAsync(
                () => File('${f.root.path}/jobs/${job.id}.json').readAsBytes(),
              ),
              original,
            );
          } finally {
            f.session.removeListener(listener);
            releaseOwner.complete();
            if (ownerEntered) {
              await _pumpUntil(
                tester,
                () => ownerFinished && !f.session.isBusy,
              );
            }
          }
          await tester.pumpWidget(const SizedBox.shrink());
        });
      },
    );
  }
  for (final disposing in [false, true]) {
    testWidgets(
      'stop/dispose=$disposing removes only the deadline while native work still owns the lease',
      (tester) async {
        await runWidgetCase(tester, () async {
          await tester.pumpWidget(
            const MaterialApp(home: Scaffold(body: Text('Owner deadline'))),
          );
          frames.release = Completer<void>();
          // Start in the widget's fake zone deliberately: the deadline must be
          // absent even when IO/native drain needs additional real yields/pumps.
          var previewFinished = false;
          Uint8List? previewResult;
          unawaited(
            f.session.queueThumbnail(job, () => true).then((image) {
              previewResult = image;
              previewFinished = true;
            }),
          );
          await _pumpUntil(tester, () => frames.entered.isCompleted);
          var stopped = false;
          if (disposing) {
            sessionDisposed = true;
            f.session.dispose();
          } else {
            unawaited(
              f.session.stopLibraryThumbnail().then((_) => stopped = true),
            );
          }
          final epoch = f.session.thumbnailEpoch;
          expect(f.session.isBusy, isTrue);
          expect(frames.cancels, 1);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 6));
          // An uncanceled five-second timer would call stop again and increment
          // this epoch. Cancellation must not pretend the held read drained.
          expect(f.session.thumbnailEpoch, epoch);
          expect(f.session.isBusy, isTrue);
          expect(stopped, isFalse);
          frames.release!.complete();
          await _pumpUntil(
            tester,
            () =>
                previewFinished && !f.session.isBusy && (disposing || stopped),
          );
          expect(previewResult, isNull);
          expect(f.session.isBusy, isFalse);
        });
      },
    );
  }
  for (final hide in ['scroll', 'background', 'tab', 'route']) {
    final evicts = hide == 'scroll' || hide == 'background';
    testWidgets(
      evicts
          ? 'verified resized image is evicted when $hide hides its mounted row'
          : '$hide hide keeps the verified image and returns without a re-read',
      (tester) async {
        await runWidgetCase(tester, () async {
          var active = true;
          late StateSetter refresh;
          await tester.pumpWidget(
            MaterialApp(
              home: StatefulBuilder(
                builder: (context, setState) {
                  refresh = setState;
                  return QueueThumbnailScope(
                    session: f.session,
                    active: active,
                    child: Scaffold(
                      body: SingleChildScrollView(
                        child: Column(
                          children: [
                            QueueThumbnail(
                              job: job,
                              size: 32,
                              icon: Icons.video_file,
                            ),
                            const SizedBox(height: 1500),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 300));
          await _pumpUntil(
            tester,
            () =>
                frames.entered.isCompleted && !f.session.isGeneratingThumbnail,
            details: () =>
                'framesEntered=${frames.entered.isCompleted} calls=${frames.calls} cancels=${frames.cancels} busy=${f.session.isBusy} generating=${f.session.isGeneratingThumbnail} epoch=${f.session.thumbnailEpoch} lifecycle=${tester.binding.lifecycleState} imageWidgets=${find.byType(Image, skipOffstage: false).evaluate().length} decodedImages=${PaintingBinding.instance.imageCache.currentSize} pendingImages=${PaintingBinding.instance.imageCache.pendingImageCount} liveImages=${PaintingBinding.instance.imageCache.liveImageCount}',
          );
          await tester.pumpAndSettle();
          final image = tester.widget<Image>(find.byType(Image));
          final key = await image.image.obtainKey(const ImageConfiguration());
          await _pumpUntil(
            tester,
            () =>
                !PaintingBinding.instance.imageCache.statusForKey(key).pending,
          );
          expect(
            PaintingBinding.instance.imageCache.statusForKey(key).pending,
            isFalse,
          );
          expect(PaintingBinding.instance.imageCache.containsKey(key), isTrue);
          if (hide == 'scroll') {
            await tester.drag(
              find.byType(SingleChildScrollView),
              const Offset(0, -600),
            );
          } else if (hide == 'background') {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.paused,
            );
          } else if (hide == 'tab') {
            refresh(() => active = false);
          } else {
            tester
                .state<NavigatorState>(find.byType(Navigator))
                .push<void>(
                  MaterialPageRoute(
                    builder: (_) => const Scaffold(body: Text('Covered')),
                  ),
                );
          }
          await tester.pumpAndSettle();
          if (evicts) {
            expect(
              PaintingBinding.instance.imageCache.containsKey(key),
              isFalse,
            );
            if (hide == 'background') {
              // No frames run while paused; the dropped preview shows as the
              // type icon on resume, before any (delayed) regeneration.
              tester.binding.handleAppLifecycleStateChanged(
                AppLifecycleState.resumed,
              );
              await tester.pump();
            }
            expect(find.byType(Image, skipOffstage: false), findsNothing);
          } else {
            if (hide == 'tab') {
              refresh(() => active = true);
            } else {
              tester.state<NavigatorState>(find.byType(Navigator)).pop();
            }
            await tester.pumpAndSettle();
            // Shown straight from memory: same provider, no new native read.
            expect(tester.widget<Image>(find.byType(Image)).image, image.image);
          }
          expect(frames.calls, 1);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        });
      },
    );
  }
  testWidgets('a dialog over the Queue keeps its preview without re-reading', (
    tester,
  ) async {
    await runWidgetCase(tester, () async {
      await tester.pumpWidget(
        MaterialApp(
          home: QueueThumbnailScope(
            session: f.session,
            active: true,
            child: Scaffold(
              body: SingleChildScrollView(
                child: QueueThumbnail(
                  job: job,
                  size: 32,
                  icon: Icons.video_file,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await _pumpUntil(
        tester,
        () => frames.entered.isCompleted && !f.session.isGeneratingThumbnail,
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      final provider = tester.widget<Image>(find.byType(Image)).image;
      showDialog<void>(
        context: tester.element(find.byType(QueueThumbnail)),
        builder: (_) => const AlertDialog(content: Text('Over Queue')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Over Queue'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(tester.widget<Image>(find.byType(Image)).image, provider);
      expect(frames.calls, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
  testWidgets(
    'only visible rows in active current route may read; hidden tab cancels',
    (tester) async {
      await runWidgetCase(tester, () async {
        frames.release = Completer<void>();
        Widget page(bool active) => MaterialApp(
          home: QueueThumbnailScope(
            session: f.session,
            active: active,
            child: Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: [
                    const SizedBox(height: 1000),
                    QueueThumbnail(job: job, size: 32, icon: Icons.video_file),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpWidget(page(true));
        await tester.pump(const Duration(milliseconds: 300));
        expect(frames.calls, 0);
        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -1000),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 300));
        await _pumpUntil(tester, () => frames.entered.isCompleted);
        expect(frames.calls, 1);
        await tester.pumpWidget(page(false));
        await tester.pump();
        expect(frames.cancels, 1);
        frames.release!.complete();
        await _pumpUntil(tester, () => !f.session.isBusy);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );
}
