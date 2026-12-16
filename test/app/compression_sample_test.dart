// Uses the platform-interface fake supplied by the pinned player dependency.
// ignore_for_file: depend_on_referenced_packages
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:video_converter/features/configure/compression_sample_controller.dart';
import 'package:video_converter/features/configure/compression_sample_page.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/shared/media_labels.dart';

import '../support/compression_sample_fixture.dart';
import '../support/media_setup_fixture.dart';

class ComparisonPlayers extends VideoPlayerPlatform {
  int creates = 0;
  bool failInitialize = false;
  final events = <int, StreamController<VideoEvent>>{};
  final playing = <int, bool>{};
  final positions = <int, Duration>{};
  final volumes = <int, double>{};
  final disposed = <int>[];
  final calls = <String>[];
  Completer<void>? disposal, heldSeek;
  Completer<void>? seekEntered;
  int maximumPlaying = 0;
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = ++creates;
    events[id] = StreamController<VideoEvent>();
    positions[id] = Duration.zero;
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    scheduleMicrotask(() {
      if (failInitialize) {
        events[playerId]!.addError(
          PlatformException(
            code: 'unavailable',
            message: 'private /do/not/render/path',
          ),
        );
      } else {
        events[playerId]!.add(
          VideoEvent(
            eventType: VideoEventType.initialized,
            duration: Duration(seconds: playerId == 1 ? 102 : 3),
            size: const Size(1920, 1080),
          ),
        );
      }
    });
    return events[playerId]!.stream;
  }

  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
    int playerId,
    bool value,
  ) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {
    volumes[playerId] = volume;
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    calls.add('seek $playerId');
    if (seekEntered?.isCompleted == false) seekEntered!.complete();
    await heldSeek?.future;
    positions[playerId] = position;
  }

  @override
  Future<void> play(int playerId) async {
    calls.add('play $playerId');
    playing[playerId] = true;
    final active = playing.values.where((value) => value).length;
    if (active > maximumPlaying) maximumPlaying = active;
  }

  @override
  Future<void> pause(int playerId) async {
    calls.add('pause $playerId');
    playing[playerId] = false;
  }

  @override
  Future<Duration> getPosition(int playerId) async => positions[playerId]!;
  @override
  Widget buildView(int playerId) => const ColoredBox(color: Colors.blue);
  @override
  Future<void> dispose(int playerId) async {
    await disposal?.future;
    playing[playerId] = false;
    disposed.add(playerId);
    await events.remove(playerId)?.close();
  }
}

void main() {
  late SampleFixture fixture;
  late ComparisonPlayers players;
  late VideoPlayerPlatform previous;
  setUp(() async {
    previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = players = ComparisonPlayers();
    fixture = await SampleFixture.create();
  });
  tearDown(() async {
    VideoPlayerPlatform.instance = previous;
    await fixture.dispose();
  });

  testWidgets('sample entry is internal Pro and compression Setup only', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Widget setup({required bool compression}) => MaterialApp(
      home: ConfigurePage(
        session: fixture.session,
        compression: compression,
        onStart: (_) async {},
      ),
    );
    await pumpMediaSetup(tester, fixture.session, setup(compression: false));
    expect(find.text('Compare a sample'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await pumpMediaSetup(tester, fixture.session, setup(compression: true));
    expect(find.text('Compare a sample'), findsOneWidget);
    expect(fixture.engine.sampleCount, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await fixture.dispose();
      fixture = await SampleFixture.create(features: const FeaturePolicy());
    });
    await pumpMediaSetup(tester, fixture.session, setup(compression: true));
    expect(find.text('Compare a sample'), findsNothing);
    await expectLater(
      fixture.session.withCompressionSample(await fixture.plan(), (_) async {}),
      throwsA(isA<FeatureUnavailable>()),
    );
    expect(fixture.engine.sampleCount, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'explicit sample, common-canvas A/B time mapping and one playing stream',
    (tester) async {
      final reviewed = await fixture.plan();
      await tester.runAsync(
        () => fixture.session.withCompressionSample(reviewed, (lease) async {
          final controller = CompressionSampleController(lease);
          await controller.open();
          expect(fixture.engine.sampleCount, 0);
          expect(controller.originalReady, isTrue);
          await controller.generate();
          expect(fixture.engine.sampleCount, 1);
          expect(controller.sampleReady, isTrue);
          await controller.seek(const Duration(seconds: 1));
          await controller.togglePlayback();
          expect(
            players.positions[1],
            lease.plan.sourceStart + const Duration(seconds: 1),
          );
          // Controller value is updated by seek, while only the original is playing.
          players.calls.clear();
          await controller.select(CompressionSampleSide.sample);
          expect(
            players.calls.indexOf('pause 1'),
            lessThan(players.calls.indexOf('play 2')),
          );
          expect(players.positions[2], const Duration(seconds: 1));
          expect(players.maximumPlaying, 1);
          expect(players.volumes.values, everyElement(1));
          await controller.close();
          expect(players.disposed, unorderedEquals([1, 2]));
        }),
      );
    },
  );

  testWidgets(
    'chosen mute applies to both and background pauses without replay',
    (tester) async {
      final reviewed = await fixture.plan(edits: const MediaEdits(mute: true));
      await tester.runAsync(
        () => fixture.session.withCompressionSample(reviewed, (lease) async {
          final controller = CompressionSampleController(lease);
          await controller.open();
          await controller.generate();
          expect(players.volumes.values, everyElement(0));
          await controller.select(CompressionSampleSide.sample);
          await controller.togglePlayback();
          expect(players.playing[2], isTrue);
          controller.background();
          await Future<void>.delayed(Duration.zero);
          expect(players.playing.values, everyElement(isFalse));
          expect(fixture.engine.sampleCount, 1);
          await controller.close();
        }),
      );
    },
  );

  for (final action in ['switch', 'restartRange']) {
    testWidgets('$action held seek cannot replay after background and resume', (
      tester,
    ) async {
      final reviewed = await fixture.plan();
      await tester.runAsync(
        () => fixture.session.withCompressionSample(reviewed, (lease) async {
          final controller = CompressionSampleController(lease);
          await controller.open();
          await controller.generate();
          await controller.seek(
            action == 'switch'
                ? const Duration(seconds: 1)
                : lease.plan.duration,
          );
          if (action == 'switch') await controller.togglePlayback();
          players.calls.clear();
          players.heldSeek = Completer<void>();
          players.seekEntered = Completer<void>();
          final work = action == 'switch'
              ? controller.select(CompressionSampleSide.sample)
              : controller.togglePlayback();
          await players.seekEntered!.future;
          controller.background();
          controller.resume();
          players.heldSeek!.complete();
          await work;
          await Future<void>.delayed(Duration.zero);
          expect(
            players.calls.where((call) => call.startsWith('play ')),
            isEmpty,
          );
          expect(players.playing.values, everyElement(isFalse));
          expect(
            controller.relativePosition,
            action == 'switch' ? const Duration(seconds: 1) : Duration.zero,
          );
          await controller.togglePlayback();
          expect(players.playing.values.where((playing) => playing).length, 1);
          expect(players.maximumPlaying, 1);
          await controller.close();
        }),
      );
    });
  }

  test('sample times show tenths only when they matter', () {
    String at(int ms) => sampleTime(Duration(milliseconds: ms));
    expect(at(0), '0:00');
    expect(at(1500), '0:01.5');
    expect(at(2967), '0:03');
    expect(at(59960), '1:00');
    expect(at(604500), '10:04.5');
  });

  testWidgets('a drag keeps only its latest waiting seek', (tester) async {
    final reviewed = await fixture.plan();
    await tester.runAsync(
      () => fixture.session.withCompressionSample(reviewed, (lease) async {
        final controller = CompressionSampleController(lease);
        await controller.open();
        await controller.generate();
        players.calls.clear();
        players.heldSeek = Completer<void>();
        players.seekEntered = Completer<void>();
        final first = controller.seek(const Duration(milliseconds: 2500));
        await players.seekEntered!.future;
        final rest = [
          for (final ms in [2000, 1500, 1000, 300])
            controller.seek(Duration(milliseconds: ms)),
        ];
        players.heldSeek!.complete();
        await first;
        await Future.wait(rest);
        expect(
          players.calls.where((call) => call.startsWith('seek ')),
          hasLength(2),
        );
        expect(controller.relativePosition, const Duration(milliseconds: 300));
        await controller.close();
      }),
    );
  });

  testWidgets('Generate and A/B controls act only after explicit taps', (
    tester,
  ) async {
    final reviewed = await fixture.plan();
    await tester.runAsync(
      () => fixture.session.withCompressionSample(reviewed, (lease) async {
        final controller = CompressionSampleController(lease);
        await tester.pumpWidget(
          MaterialApp(home: CompressionSamplePage(controller: controller)),
        );
        await controller.open();
        await tester.pump();
        expect(fixture.engine.sampleCount, 0);
        expect(find.textContaining('Keep the app open'), findsOneWidget);
        await tester.ensureVisible(find.text('Create sample'));
        await tester.pump();
        expect(find.text('Create sample').hitTestable(), findsOneWidget);
        await tester.tap(find.text('Create sample'));
        for (var i = 0; i < 100 && !controller.sampleReady; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await tester.pump();
        expect(controller.sampleReady, isTrue);
        expect(fixture.engine.sampleCount, 1);
        expect(fixture.jobs.records, isEmpty);
        // Readable size and time, never raw bytes or microseconds.
        final output = controller.lease.output!;
        expect(
          find.text(
            'Sample: ${mediaSize(output.bytes)} · ${sampleTime(output.media.duration)}',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('000000'), findsNothing);
        expect(find.textContaining('Keep the app open'), findsNothing);
        await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Sample'));
        await tester.pump();
        expect(
          find.widgetWithText(ChoiceChip, 'Sample').hitTestable(),
          findsOneWidget,
        );
        await tester.tap(find.widgetWithText(ChoiceChip, 'Sample'));
        await Future<void>.delayed(Duration.zero);
        await tester.pump();
        expect(controller.side, CompressionSampleSide.sample);
        expect(players.playing.values.where((value) => value), isEmpty);
        await tester.pumpWidget(const SizedBox());
        await controller.close();
      }),
    );
  });

  testWidgets(
    'failed platform playback is honest, does not encode or reveal paths',
    (tester) async {
      players.failInitialize = true;
      final reviewed = await fixture.plan();
      await tester.runAsync(
        () => fixture.session.withCompressionSample(reviewed, (lease) async {
          final controller = CompressionSampleController(lease);
          await tester.pumpWidget(
            MaterialApp(home: CompressionSamplePage(controller: controller)),
          );
          await controller.open();
          await tester.pump();
          expect(find.textContaining('Comparison unavailable'), findsOneWidget);
          expect(find.textContaining('/do/not/render'), findsNothing);
          expect(fixture.engine.sampleCount, 0);
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'Create sample'),
                )
                .onPressed,
            isNull,
          );
          await tester.pumpWidget(const SizedBox());
          await controller.close();
        }),
      );
      expect(fixture.session.isBusy, isFalse);
      expect(fixture.jobs.records, isEmpty);
    },
  );

  testWidgets(
    'exit retains app owner and sample until both player disposals drain',
    (tester) async {
      final reviewed = await fixture.plan();
      await tester.runAsync(
        () => fixture.session.withCompressionSample(reviewed, (lease) async {
          final controller = CompressionSampleController(lease);
          await controller.open();
          await controller.generate();
          final output = lease.output!.file;
          players.disposal = Completer<void>();
          final close = controller.close();
          await Future<void>.delayed(Duration.zero);
          expect(fixture.session.isBusy, isTrue);
          expect(await output.exists(), isTrue);
          players.disposal!.complete();
          await close;
          expect(players.disposed, unorderedEquals([1, 2]));
          expect(await output.exists(), isFalse);
        }),
      );
    },
  );

  testWidgets(
    '320 by 640 at 200 percent keeps warnings and Return accessible',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final reviewed = await fixture.plan();
      await tester.runAsync(
        () => fixture.session.withCompressionSample(reviewed, (lease) async {
          final controller = CompressionSampleController(lease);
          await tester.pumpWidget(
            MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: CompressionSamplePage(controller: controller),
            ),
          );
          await controller.open();
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(
            find.textContaining('This sample is approximate'),
            findsOneWidget,
          );
          await tester.scrollUntilVisible(find.text('Done'), 200);
          expect(find.text('Done').hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await controller.close();
        }),
      );
    },
  );
}
