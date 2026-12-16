import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/inputs/input_controller.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';

import '../support/session_fixture.dart';

class RecoveredInputs extends TestInputPlatform {
  RecoveredInputs(super.root, this.attempts);
  final List<String> attempts;
  int recoverCount = 0;
  @override
  Future<InputRecovery> recover() async {
    recoverCount++;
    return InputRecovery(attempts);
  }
}

void main() {
  late SessionFixture f;
  late ConverterSession session;
  late RecoveredInputs recovered;
  var foreground = true;
  var now = DateTime.utc(2026, 10, 23);

  setUp(() async {
    foreground = true;
    now = DateTime.utc(2026, 10, 23);
    TestWidgetsFlutterBinding.ensureInitialized()
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    f = await SessionFixture.create(clock: () => now);
    session = f.session;
  });
  tearDown(() async {
    session.dispose();
    await session.disposalComplete;
    await f.dispose(disposeSession: false);
  });

  Future<void> reopen(List<String> attempts) async {
    session.dispose();
    await session.disposalComplete;
    recovered = RecoveredInputs(f.root, attempts);
    session = ConverterSession(
      inputs: InputController(InputStore(f.root), recovered),
      jobs: JobController(JobStore(f.root), f.engine, platform: f.platform),
      engine: f.engine,
      clock: () => now,
      foregroundCheck: () => foreground,
      thumbnailGenerator: TestThumbnailGenerator(),
    );
    await session.initialize();
  }

  Future<void> commit(String id, {String? name}) async {
    f.input.displayName = name;
    await f.input.commit(id, InputKind.files);
  }

  Future<Map<String, String>> files() async {
    final result = <String, String>{};
    await for (final node in f.root.list(recursive: true, followLinks: false)) {
      if (node is File) result[node.path] = await fileSha256(node);
    }
    return result;
  }

  test('process recovery exposes local copies without selecting or reopening providers', () async {
    await commit('recovered-1234', name: 'shared clip.mov');
    await reopen(['recovered-1234']);
    expect(session.source, isNull);
    expect(session.importedCopies.single.displayName, 'shared clip.mov');
    expect(recovered.acquireCount, 0);
    final before = await files();
    await session.reviewImportedCopy(
      session.importedCopies.single,
      current: () => true,
    );
    expect(session.source!.input.attempt, 'recovered-1234');
    expect(session.acquisition, AcquisitionState.ready);
    expect(recovered.acquireCount, 0);
    expect(f.engine.videoCount + f.engine.audioCount, 0);
    expect(session.jobs.retainedRecords, isEmpty);
    expect(
      await files(),
      before,
      reason: 'Local review must not renew retention or write work',
    );
  });

  test('ordinary used copies remain explicit history and deduplicate current selection', () async {
    await session.acquire(InputKind.files);
    final input = session.source!.input;
    await session.convertVideo(
      ConversionPlan.mp4(
        source: session.source!,
        capabilities: await f.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
      ),
    );
    final jobs = session.jobs.retainedRecords.length;
    await reopen([input.attempt]);
    expect(session.source, isNull);
    expect(session.importedCopies.single.attempt, input.attempt);
    await session.reviewImportedCopy(
      session.importedCopies.single,
      current: () => true,
    );
    expect(session.importedCopies.length, 1);
    expect(session.jobs.retainedRecords.length, jobs);
    expect(
      f.engine.videoCount,
      1,
      reason: 'History review never repeats conversion',
    );
    expect(recovered.acquireCount, 0);
  });

  test(
    'warm reviewed inbound copy remains history after ordinary replacement',
    () async {
      await commit('warm-share-1234', name: 'Earlier shared.mov');
      // No recover() call: a warm native commit never entered inputs.entries.
      expect(session.inputs.entries, isEmpty);
      await session.adoptInbound('warm-share-1234');
      final warm = session.source!.input;
      expect(session.importedCopies.single.attempt, warm.attempt);
      await session.acquire(InputKind.files);
      expect(session.source!.input.attempt, isNot(warm.attempt));
      final copy = session.importedCopies.singleWhere(
        (i) => i.attempt == warm.attempt,
      );
      final before = await files();
      final acquired = f.input.acquireCount;
      await session.reviewImportedCopy(copy, current: () => true);
      expect(session.source!.input.attempt, warm.attempt);
      expect(
        session.importedCopies.where((i) => i.attempt == warm.attempt).length,
        1,
      );
      expect(f.input.acquireCount, acquired);
      expect(await files(), before);
      expect(f.engine.videoCount + f.engine.audioCount, 0);
    },
  );

  test('changed receipt-backed bytes refuse before probe and preserve previous source', () async {
    await commit('recovered-1234');
    await reopen(['recovered-1234']);
    final reviewed = session.importedCopies.single;
    await File(reviewed.file.path).writeAsBytes([4, 3, 2, 1]);
    final probes = f.engine.probeCount;
    await session.reviewImportedCopy(reviewed, current: () => true);
    expect(session.source, isNull);
    expect(session.acquisition, AcquisitionState.failed);
    expect(f.engine.probeCount, probes);
    expect(recovered.acquireCount, 0);
  });

  test('expired and missing retention identities never gain fresh review authority', () async {
    await commit('recovered-1234');
    await reopen(['recovered-1234']);
    final reviewed = session.importedCopies.single;
    now = now.add(const Duration(days: 8));
    expect(session.importedCopies, isEmpty);
    await session.reviewImportedCopy(reviewed, current: () => true);
    expect(session.source, isNull);
    expect(f.engine.probeCount, 0);
    now = now.subtract(const Duration(days: 8));
    await File('${f.root.path}/input-retention/recovered-1234.json').delete();
    await session.reviewImportedCopy(reviewed, current: () => true);
    expect(session.source, isNull);
    expect(session.acquisition, AcquisitionState.failed);
    expect(recovered.acquireCount, 0);
  });

  for (final invalidation in [
    'route',
    'foreground',
    'cancel',
    'deadline',
    'bytes',
  ]) {
    test(
      'held local probe rejects late $invalidation change and drains ownership',
      () async {
        await commit('recovered-1234');
        await reopen(['recovered-1234']);
        await session.acquire(InputKind.files);
        final previous = session.source;
        final reviewed = session.importedCopies.firstWhere(
          (i) => i.attempt == 'recovered-1234',
        );
        final started = Completer<void>(), release = Completer<MediaInfo>();
        f.engine.onProbe = (_) {
          started.complete();
          return release.future;
        };
        var current = true;
        final operation = session.reviewImportedCopy(
          reviewed,
          current: () => current,
        );
        await started.future;
        final repeated = session.reviewImportedCopy(
          reviewed,
          current: () => current,
        );
        await repeated;
        expect(session.isBusy, isTrue);
        switch (invalidation) {
          case 'route':
            current = false;
          case 'foreground':
            foreground = false;
          case 'cancel':
            await session.cancelAcquisition();
          case 'deadline':
            now = now.add(const Duration(days: 8));
          case 'bytes':
            await reviewed.file.writeAsBytes([7, 7, 7, 7]);
        }
        release.complete(sampleVideo);
        await operation;
        expect(session.source, same(previous));
        expect(session.isBusy, isFalse);
        expect(session.acquisition, isNot(AcquisitionState.ready));
        expect(
          recovered.acquireCount,
          1,
          reason: 'Only explicit previous-source acquisition',
        );
        expect(f.engine.videoCount + f.engine.audioCount, 0);
      },
    );
  }

  testWidgets(
    'Imported copies is explicit local history; closing never selects',
    (tester) async {
      await tester.runAsync(() async {
        await commit('recovered-1234', name: 'Retained clip.mov');
        await reopen(['recovered-1234']);
      });
      await tester.pumpWidget(
        MaterialApp(home: SourcePage(loadSession: () async => session)),
      );
      await tester.pumpAndSettle();
      expect(session.source, isNull);
      expect(find.text('Shared media is ready to review.'), findsNothing);
      await tester.tap(find.text('Imported copies'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SimpleDialog),
          matching: find.text('Retained clip.mov'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(session.source, isNull);
      expect(recovered.acquireCount, 0);
      expect(f.engine.probeCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'explicit recovered choice leads to task review with zero automatic Start',
    (tester) async {
      await tester.runAsync(() async {
        await commit('recovered-1234', name: 'Retained clip.mov');
        await reopen(['recovered-1234']);
      });
      await tester.pumpWidget(
        MaterialApp(home: SourcePage(loadSession: () async => session)),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('Imported copies')));
      await tester.pumpAndSettle();
      final row = tester.widget<SimpleDialogOption>(
        find.ancestor(
          of: find.descendant(
            of: find.byType(SimpleDialog),
            matching: find.text('Retained clip.mov'),
          ),
          matching: find.byType(SimpleDialogOption),
        ),
      );
      final dialogElement = tester.element(find.byType(SimpleDialog));
      final pageElement = tester.element(find.byType(SourcePage));
      String snapshot() =>
          'lifecycle=${WidgetsBinding.instance.lifecycleState} '
          'dialogMounted=${dialogElement.mounted} '
          'dialogCurrent=${dialogElement.mounted ? ModalRoute.of(dialogElement)?.isCurrent : null} '
          'pageCurrent=${pageElement.mounted ? ModalRoute.of(pageElement)?.isCurrent : null} '
          'busy=${session.isBusy} acquisition=${session.acquisition} '
          'source=${session.source?.input.attempt} probes=${f.engine.probeCount} '
          'copies=${session.importedCopies.map((i) => i.attempt).toList()}';
      expect(row.onPressed, isNotNull);
      expect(WidgetsBinding.instance.lifecycleState, AppLifecycleState.resumed);
      expect(
        ModalRoute.of(dialogElement)?.isCurrent,
        isTrue,
        reason: snapshot(),
      );
      expect(session.isBusy, isFalse, reason: snapshot());
      await tester.runAsync(
        () => tester.tap(
          find.descendant(
            of: find.byType(SimpleDialog),
            matching: find.text('Retained clip.mov'),
          ),
        ),
      );
      // Hash streams and dialog continuations may cross real/fake zones. Drive
      // both explicitly; never settle an animation while inspection is active.
      for (
        var i = 0;
        i < 100 &&
            (session.isBusy || session.acquisition == AcquisitionState.idle);
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(session.isBusy, isFalse, reason: snapshot());
      expect(session.acquisition, AcquisitionState.ready, reason: snapshot());
      await tester.pumpAndSettle();
      expect(session.source?.input.attempt, 'recovered-1234');
      expect(session.acquisition, AcquisitionState.ready);
      expect(find.text('Original untouched'), findsOneWidget);
      expect(f.engine.videoCount + f.engine.audioCount, 0);
      expect(recovered.acquireCount, 0);
      expect(session.jobs.retainedRecords, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Recently added strip selects through the guarded path', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await commit('recovered-1234', name: 'Retained clip.mov');
      await reopen(['recovered-1234']);
    });
    await tester.pumpWidget(
      MaterialApp(home: SourcePage(loadSession: () async => session)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Recently added'), findsOneWidget);
    final strip = find.ancestor(
      of: find.text('Retained clip.mov'),
      matching: find.byType(InkWell),
    );
    expect(strip, findsOneWidget);
    // Backgrounded: the same lifecycle guard as the dialog makes a tap a no-op.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.tap(strip);
    await tester.pump(const Duration(milliseconds: 50));
    expect(session.source, isNull);
    expect(session.acquisition, AcquisitionState.idle);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(() => tester.tap(strip));
    for (
      var i = 0;
      i < 100 &&
          (session.isBusy || session.acquisition == AcquisitionState.idle);
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    expect(session.source?.input.attempt, 'recovered-1234');
    expect(find.text('Recently added'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Recently added strip is hidden while an import is busy', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await commit('recovered-1234', name: 'Retained clip.mov');
      await reopen(['recovered-1234']);
    });
    final pending = Completer<bool>();
    f.input.onAcquire = (id, kind, progress) => pending.future;
    f.input.onCancel = () => pending.complete(false);
    await tester.pumpWidget(
      MaterialApp(home: SourcePage(loadSession: () async => session)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Files'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(session.isBusy, isTrue);
    expect(find.text('Recently added'), findsNothing);
    expect(session.source, isNull);
    await tester.ensureVisible(find.text('Cancel import'));
    await tester.tap(find.text('Cancel import'));
    for (var i = 0; i < 50 && session.isBusy; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect(session.isBusy, isFalse);
    await tester.pumpWidget(const SizedBox());
  });
}
