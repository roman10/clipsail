import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/inputs/input_controller.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/platform/file_types.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture fixture;
  late ResultController controller;
  late ConversionPlan plan;
  var ownedByApp = false;
  setUp(() async {
    ownedByApp = false;
    fixture = await SessionFixture.create();
    await fixture.session.acquire(InputKind.files);
    plan = ConversionPlan.mp4(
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
    await fixture.dispose(disposeSession: !ownedByApp);
  });

  test(
    'changed artifact bytes block playback and mark the job unavailable',
    () async {
      await controller.artifact!.result.file.writeAsBytes([5, 5, 5, 5]);
      await controller.open();
      expect(controller.artifact, isNull);
      expect(controller.error, contains('integrity'));
      expect(fixture.platform.openCount, 0);
      expect(fixture.session.currentJob!.state, JobState.failed);
    },
  );

  test('an empty result cannot be reopened even with a matching empty-file checksum', () async {
    final output = controller.artifact!.result.file;
    await output.writeAsBytes([]);
    final receipt = File('${output.parent.path}/artifact.json');
    final json =
        jsonDecode(await receipt.readAsString()) as Map<String, dynamic>;
    json['bytes'] = 0;
    json['sha256'] = await fileSha256(output);
    await receipt.writeAsString(jsonEncode(json));
    await controller.load();
    expect(controller.artifact, isNull);
    expect(controller.error, isNotNull);
    expect(fixture.platform.openCount, 0);
  });

  test(
    'viewer failure retains the verified result and gives a safe explanation',
    () async {
      fixture.platform.onOpen = () async =>
          throw const FileActionFailure(FileActionError.unavailableViewer);
      await controller.open();
      expect(controller.artifact, isNotNull);
      expect(controller.actionMessage, contains('No available app'));
      expect(fixture.session.currentJob!.state, JobState.completed);
      expect(fixture.platform.openedMime, 'video/mp4');
    },
  );

  test('opening owns the operation until callback drain and excludes imports and encoding', () async {
    final entered = Completer<void>(), release = Completer<void>();
    fixture.platform.onOpen = () {
      entered.complete();
      return release.future;
    };
    final opening = controller.open();
    await entered.future;
    var idle = false;
    final drain = fixture.session.jobs.whenIdle().then((_) => idle = true);
    final imports = fixture.input.acquireCount;
    await fixture.session.acquire(InputKind.files);
    await fixture.session.convertVideo(plan);
    await expectLater(
      fixture.session.jobs.openResult(controller.jobId),
      throwsA(
        isA<FileActionFailure>().having(
          (error) => error.code,
          'code',
          FileActionError.busy,
        ),
      ),
    );
    expect(fixture.input.acquireCount, imports);
    expect(fixture.engine.videoCount, 1);
    expect(idle, isFalse);
    release.complete();
    await opening;
    await drain;
    expect(idle, isTrue);
    expect(fixture.platform.openCount, 1);
  });

  test(
    'native callback path cannot replace the canonical committed result',
    () async {
      fixture.engine.onVideo = (input, directory, settings) async {
        await fixture.engine.publishVideo(input, directory, settings);
        return ConversionResult(
          file: File('${fixture.root.path}/uncommitted.mp4'),
          media: sampleVideo,
          bytes: 999,
        );
      };
      await fixture.session.convertVideo(plan);
      final result = fixture.session.result!;
      expect(result.file.path, contains('/result-'));
      expect(result.bytes, 4);
      expect(await result.file.exists(), isTrue);
    },
  );

  test(
    'relaunch reloads completed bytes without encoding or opening a provider',
    () async {
      final engine = TestMediaEngine();
      final restored = ConverterSession(
        inputs: InputController(
          InputStore(fixture.root),
          TestInputPlatform(fixture.root),
        ),
        jobs: JobController(
          JobStore(fixture.root),
          engine,
          platform: TestResultPlatform(),
        ),
        engine: engine,
      );
      await restored.initialize();
      final view = ResultController(restored, restored.jobs.records.single.id);
      await view.load();
      expect(view.artifact!.result.bytes, 4);
      expect(engine.videoCount, 0);
      expect((restored.inputs.platform as TestInputPlatform).acquireCount, 0);
      view.dispose();
      restored.dispose();
    },
  );

  testWidgets(
    'Library reopens a committed result without build-time notifications or autoplay',
    (tester) async {
      ownedByApp = true;
      await tester.pumpWidget(
        ConverterApp(loadSession: () async => fixture.session),
      );
      await tester.pumpAndSettle();
      // The Library has more than one scrollable (filters and results), so
      // reveal the row itself instead of choosing a scrollable.
      await tester.ensureVisible(find.text('Video conversion'));
      await tester.tap(find.text('Video conversion'));
      await tester.pump();
      for (
        var i = 0;
        i < 100 && find.byKey(const Key('result-open')).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byKey(const Key('result-open')), findsOneWidget);
      expect(fixture.platform.openCount, 0);
      expect(fixture.engine.videoCount, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('size comparison never describes a larger file as a reduction', () {
    expect(sizeDifference(1000, 1500), startsWith('50.0% larger'));
    expect(sizeDifference(1000, 500), '50.0% smaller · saved 500 bytes');
    expect(sizeDifference(1000, 1500), isNot(contains('saved')));
    expect(sizeDifference(1000, 1000), 'Same size as your original');
  });

  testWidgets('result shows actual facts, app location and a playback action', (
    tester,
  ) async {
    // The summary, actions and details together are taller than the default
    // test surface, and a list builds only what is near the viewport.
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(home: ResultView(controller: controller)),
    );
    expect(find.byKey(const Key('result-open')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('result-after')),
        matching: find.text('4 bytes'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('result-before')),
        matching: find.text('4 bytes'),
      ),
      findsOneWidget,
    );
    expect(find.text('Same size'), findsOneWidget);
    expect(find.text('Verified'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('Same size as your original')),
      findsOneWidget,
    );
    expect(find.text('Converted file'), findsNothing);
    expect(find.widgetWithText(ListTile, 'Media details'), findsOneWidget);
    expect(find.text('How saving works'), findsOneWidget);
    expect(find.bySemanticsLabel('Open video'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const Key('result-open')), 200);
    await tester.ensureVisible(find.byKey(const Key('result-open')));
    await tester.tap(find.byKey(const Key('result-open')));
    for (var i = 0; i < 500 && fixture.platform.openCount == 0; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(fixture.platform.openCount, 1);
    await tester.ensureVisible(find.text('How saving works'));
    await tester.tap(find.text('How saving works'));
    await tester.pumpAndSettle();
    expect(find.text('Location: in ClipSail'), findsOneWidget);
    expect(
      find.textContaining('Your original is unchanged. A result kept here'),
      findsOneWidget,
    );
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 500 && fixture.session.isBusy; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(fixture.session.isBusy, isFalse);
  });

  testWidgets(
    'missing output shows an explicit unavailable state with no playback action',
    (tester) async {
      await tester.runAsync(() async {
        await controller.artifact!.result.file.delete();
        await controller.load();
      });
      await tester.pumpWidget(
        MaterialApp(home: ResultView(controller: controller)),
      );
      expect(find.text('Result unavailable'), findsOneWidget);
      expect(find.byKey(const Key('result-open')), findsNothing);
      expect(find.text('Check again'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
