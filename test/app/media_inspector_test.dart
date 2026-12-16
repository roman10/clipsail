import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/results/media_inspector_controller.dart';
import 'package:video_converter/features/results/media_inspector_page.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';

import '../support/session_fixture.dart';

const measured = MediaInfo(
  format: 'mov,mp4,m4a,3gp,3g2,mj2',
  duration: Duration(milliseconds: 12345),
  streams: [
    MediaStreamInfo(
      type: 'video',
      codec: 'hevc',
      width: 720,
      height: 1280,
      rotation: 90,
      frameRate: 23.976,
    ),
    MediaStreamInfo(
      type: 'audio',
      codec: 'aac',
      sampleRate: 48000,
      channels: 2,
    ),
  ],
);

void main() {
  late SessionFixture fixture;
  late MediaInspectorController controller;
  late DateTime now;
  late File source;
  late String attempt;
  late ResultArtifact reviewed;
  Future<Map<String, String>> fingerprint() async => {
    await for (final entity in fixture.root.list(
      recursive: true,
      followLinks: false,
    ))
      if (entity is File) entity.path: await fileSha256(entity),
  };
  setUp(() async {
    now = DateTime.now().toUtc();
    fixture = await SessionFixture.create(clock: () => now);
    fixture.input.displayName = 'Misleading MP3 name.mp3';
    await fixture.session.acquire(InputKind.files);
    source = fixture.session.source!.input.file;
    attempt = fixture.session.source!.input.attempt;
    final native = File('${fixture.root.path}/input-attempts/$attempt.json');
    await native.parent.create(recursive: true);
    await native.writeAsString(
      jsonEncode({
        'schemaVersion': 1,
        'attempt': attempt,
        'kind': 'files',
        'phase': 'staged',
      }),
    );
    await fixture.session.convertVideo(
      ConversionPlan.mp4(
        source: fixture.session.source!,
        capabilities: await fixture.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
      ),
    );
    reviewed = await fixture.session.jobs.readResult(
      fixture.session.currentJob!.id,
    );
    controller = MediaInspectorController(
      fixture.session,
      fixture.session.currentJob!.id,
      reviewed: reviewed,
    );
    fixture.engine.onProbe = (_) async => measured;
  });
  tearDown(() async {
    controller.dispose();
    await fixture.dispose();
  });

  test('Queue inspection withholds reviewed output until fresh admission and rejects a tools owner', () async {
    controller.dispose();
    controller = MediaInspectorController(
      fixture.session,
      fixture.session.currentJob!.id,
      reviewed: reviewed,
      queueOrigin: true,
    );
    expect(controller.output, isNull);
    final before = await fingerprint();
    final probes = fixture.engine.probeCount;
    final release = Completer<void>();
    final owner = fixture.session.withAppTools(() => release.future);
    try {
      await controller.load();
      expect(controller.output, isNull);
      expect(controller.outputError, isNotNull);
      expect(controller.originalState, OriginalDetailsState.busy);
      expect(fixture.engine.probeCount, probes);
      expect(await fingerprint(), before);
    } finally {
      release.complete();
      await owner;
    }
    await controller.load();
    expect(controller.output!.resultSha256, reviewed.resultSha256);
    expect(controller.originalState, OriginalDetailsState.available);
    expect(fixture.engine.probeCount, probes + 1);
    expect(await fingerprint(), before);
  });

  test('actual probe and verified artifact metadata, never filename; inspection writes nothing', () async {
    final before = await fingerprint();
    final selected = fixture.session.source;
    final queue = fixture.session.queue.record;
    final acquisitions = fixture.input.acquireCount;
    final encodes = fixture.engine.videoCount;
    await controller.load();
    expect(controller.original, same(measured));
    expect(controller.output!.result.media.video!.codec, 'h264');
    expect(controller.original!.video!.codec, 'hevc');
    expect(controller.originalBytes, 4);
    expect(await fingerprint(), before);
    expect(fixture.session.source, same(selected));
    expect(fixture.session.queue.record, same(queue));
    expect(fixture.input.acquireCount, acquisitions);
    expect(fixture.engine.videoCount, encodes);
  });

  for (final unavailable in ['missing', 'changed', 'expired']) {
    test(
      '$unavailable private original never blocks output or reacquires input',
      () async {
        final probes = fixture.engine.probeCount;
        if (unavailable == 'missing') await source.delete();
        if (unavailable == 'changed') await source.writeAsBytes([4, 3, 2, 1]);
        if (unavailable == 'expired') {
          await fixture.session.acquire(InputKind.files);
          now = now.add(const Duration(days: 8));
          await fixture.session.maintainRetention();
          expect(
            fixture.session
                .retainedInputStatus(fixture.session.currentJob!)!
                .expired,
            isTrue,
          );
        }
        final before = await fingerprint();
        final acquisitions = fixture.input.acquireCount;
        final expectedProbes = fixture.engine.probeCount;
        await controller.load();
        expect(controller.output, isNotNull);
        expect(controller.originalState, OriginalDetailsState.unavailable);
        expect(controller.original, isNull);
        expect(fixture.engine.probeCount, expectedProbes);
        expect(fixture.engine.probeCount, greaterThanOrEqualTo(probes));
        expect(fixture.input.acquireCount, acquisitions);
        expect(await fingerprint(), before);
      },
    );
  }

  test('committed expiry rejects a recreated original with unchanged bytes before probe', () async {
    final original = await source.readAsBytes();
    final receipt = await File('${source.parent.path}/input.json')
        .readAsString();
    await fixture.session.acquire(InputKind.files);
    now = now.add(const Duration(days: 8));
    await fixture.session.maintainRetention();
    await source.parent.create(recursive: true);
    await source.writeAsBytes(original);
    await File('${source.parent.path}/input.json').writeAsString(receipt);
    final probes = fixture.engine.probeCount;
    await controller.load();
    expect(controller.originalState, OriginalDetailsState.unavailable);
    expect(controller.output, isNotNull);
    expect(fixture.engine.probeCount, probes);
  });

  test('busy application owner never starts a competing probe and allows explicit recheck', () async {
    final probes = fixture.engine.probeCount;
    await fixture.session.withAppTools(() async {
      await controller.load();
      expect(controller.originalState, OriginalDetailsState.busy);
      expect(controller.output, same(reviewed));
      expect(fixture.engine.probeCount, probes);
    });
    await controller.load();
    expect(controller.originalState, OriginalDetailsState.available);
  });

  test('app-tools ownership blocks due expiry, import and timer maintenance without changing selection', () async {
    await fixture.session.acquire(InputKind.files);
    final selected = fixture.session.source;
    now = now.add(const Duration(days: 8));
    final entered = Completer<void>(), release = Completer<void>();
    fixture.engine.onProbe = (_) async {
      entered.complete();
      await release.future;
      return measured;
    };
    final loading = controller.load();
    await entered.future;
    expect(fixture.session.isBusy, isTrue);
    final acquisitions = fixture.input.acquireCount;
    final before = await fingerprint();
    await fixture.session
        .maintainRetention(); // Same guarded entry as hourly timer/resume.
    await fixture.session.acquire(InputKind.photos);
    expect(await source.exists(), isTrue);
    expect(await fingerprint(), before);
    expect(fixture.input.acquireCount, acquisitions);
    expect(fixture.session.source, same(selected));
    release.complete();
    await loading;
    expect(controller.originalState, OriginalDetailsState.available);
    await fixture.session.maintainRetention();
    expect(await source.exists(), isFalse); // Proves it really was eligible.
    expect(fixture.session.source, same(selected));
  });

  test(
    'native probe failure keeps output verified and shows no native error text',
    () async {
      fixture.engine.onProbe = (_) async =>
          throw StateError('private-path native log must not be presented');
      final before = await fingerprint();
      await controller.load();
      expect(controller.originalState, OriginalDetailsState.unavailable);
      expect(controller.output, isNotNull);
      expect(controller.outputError, isNull);
      expect(await fingerprint(), before);
    },
  );

  test('changed source during native probe discards stale metadata but retains output', () async {
    fixture.engine.onProbe = (_) async {
      await source.writeAsBytes([4, 3, 2, 1]);
      return measured;
    };
    await controller.load();
    expect(controller.original, isNull);
    expect(controller.originalState, OriginalDetailsState.unavailable);
    expect(controller.output, isNotNull);
  });

  test('durable source reference changed during probe discards the stale source binding', () async {
    final jobFile = File('${fixture.root.path}/jobs/${controller.jobId}.json');
    String? externallyChanged;
    fixture.engine.onProbe = (_) async {
      final json =
          jsonDecode(await jobFile.readAsString()) as Map<String, dynamic>;
      json['inputPath'] = 'inputs/import-other-reference/source.media';
      externallyChanged = jsonEncode(json);
      await jobFile.writeAsString(externallyChanged!);
      return measured;
    };
    await controller.load();
    expect(controller.original, isNull);
    expect(controller.originalState, OriginalDetailsState.unavailable);
    expect(controller.output, isNotNull);
    expect(await jobFile.readAsString(), externallyChanged);
  });

  test('changed output during probe discards inspection without recovering or writing job metadata', () async {
    final jobFile = File('${fixture.root.path}/jobs/${controller.jobId}.json');
    final before = await jobFile.readAsString();
    fixture.engine.onProbe = (_) async {
      await reviewed.result.file.writeAsBytes([9, 9, 9, 9]);
      return measured;
    };
    await controller.load();
    expect(controller.output, isNull);
    expect(controller.original, isNull);
    expect(controller.outputError, isNotNull);
    expect(await jobFile.readAsString(), before);
  });

  test(
    'stale reviewed output binding rejects before probing without job mutation',
    () async {
      controller.dispose();
      controller = MediaInspectorController(
        fixture.session,
        fixture.session.currentJob!.id,
        reviewed: ResultArtifact(
          result: reviewed.result,
          request: reviewed.request,
          sourceBytes: reviewed.sourceBytes,
          sourceSha256: reviewed.sourceSha256,
          resultSha256: '0' * 64,
        ),
      );
      final before = await fingerprint();
      final probes = fixture.engine.probeCount;
      await controller.load();
      expect(controller.output, isNull);
      expect(fixture.engine.probeCount, probes);
      expect(await fingerprint(), before);
    },
  );

  testWidgets('free result Details opens actual source/output inspector', (
    tester,
  ) async {
    final result = ResultController(fixture.session, controller.jobId);
    await tester.runAsync(result.load);
    await tester.pumpWidget(MaterialApp(home: ResultView(controller: result)));
    final details = find.widgetWithText(ListTile, 'Media details');
    await tester.scrollUntilVisible(details, 300);
    await tester.pump();
    expect(details.hitTestable(), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(details);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final inspector = tester
          .widget<MediaInspectorView>(find.byType(MediaInspectorView))
          .controller;
      for (var count = 0; inspector.loading && count < 100; count++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(inspector.loading, isFalse);
    });
    await tester.pumpAndSettle();
    expect(find.text('Media details'), findsOneWidget);
    expect(find.text('Output'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Video 1 codec: hevc'), 300);
    expect(find.text('Video 1 codec: hevc'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    result.dispose();
  });

  for (final dark in [false, true]) {
    testWidgets(
      'details 320x640 200% ${dark ? 'dark' : 'light'} is readable with semantic units',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(controller.load);
        final semantics = tester.ensureSemantics();

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              brightness: dark ? Brightness.dark : Brightness.light,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(2)),
              child: child!,
            ),
            home: MediaInspectorView(controller: controller),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Video 1 codec: hevc'), 300);
        await tester.pump();
        expect(find.bySemanticsLabel('Video 1 codec: hevc'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Audio 1 sample rate: 48000 Hz'),
          300,
        );
        expect(
          find.bySemanticsLabel('Audio 1 sample rate: 48000 Hz'),
          findsOneWidget,
        );
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        semantics.dispose();
      },
    );
  }

  testWidgets(
    'unknown audio properties remain honest and original unavailable retains output details',
    (tester) async {
      await tester.runAsync(() async {
        await source.delete();
        await controller.load();
      });
      await tester.pumpWidget(
        MaterialApp(home: MediaInspectorView(controller: controller)),
      );
      expect(find.text('Audio 1 sample rate: Unknown'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.textContaining('Original unavailable.'),
        300,
      );
      expect(find.textContaining('Original unavailable.'), findsOneWidget);
      expect(find.textContaining('inputs/'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
