// Uses the platform-interface fake from the pinned player dependency.
// ignore_for_file: depend_on_referenced_packages
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:video_converter/features/configure/media_preview.dart';
import 'package:video_converter/features/configure/trim_timeline.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_edits.dart';

import '../support/session_fixture.dart';
import 'media_preview_fallback_test.dart' show TestFilmstrip, UnsupportedPlayer;

class ReadyPreviewPlayer extends UnsupportedPlayer {
  final positions = <int, Duration>{};
  Completer<void>? heldSeek;
  Completer<void>? seekEntered;
  Completer<void>? heldVolume;
  Completer<void>? volumeEntered;
  int? holdVolumeCall;
  int volumeCalls = 0;
  final volumes = <int, double>{};
  final playedVolumes = <double?>[];
  int plays = 0;
  int pauses = 0;
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    positions[playerId] = Duration.zero;
    final events = failed[playerId]!;
    scheduleMicrotask(() {
      if (events.isClosed) return;
      events.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          duration: sampleVideo.duration,
          size: const Size(1920, 1080),
        ),
      );
    });
    return events.stream;
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {
    if (++volumeCalls == holdVolumeCall) {
      volumeEntered?.complete();
      await heldVolume?.future;
    }
    volumes[playerId] = volume;
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    if (seekEntered?.isCompleted == false) seekEntered!.complete();
    await heldSeek?.future;
    positions[playerId] = position;
  }

  @override
  Future<Duration> getPosition(int playerId) async => positions[playerId]!;
  @override
  Future<void> play(int playerId) async {
    plays++;
    playedVolumes.add(volumes[playerId]);
  }

  @override
  Future<void> pause(int playerId) async {
    pauses++;
  }

  @override
  Widget buildView(int playerId) => const ColoredBox(color: Colors.black);
}

void main() {
  late SessionFixture fixture;
  late ReadyPreviewPlayer player;
  late TestFilmstrip frames;
  late VideoPlayerPlatform previous;
  setUp(() async {
    previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = player = ReadyPreviewPlayer();
    frames = TestFilmstrip();
    fixture = await SessionFixture.create(previewFilmstrip: frames);
    await fixture.session.acquire(InputKind.files);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => fixture.root.path,
        );
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    VideoPlayerPlatform.instance = previous;
    await fixture.dispose();
  });
  Widget preview({
    bool enabled = true,
    MediaEdits edits = const MediaEdits(),
    bool tickerEnabled = true,
  }) => MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: TickerMode(
          enabled: tickerEnabled,
          child: MediaPreview(
            session: fixture.session,
            source: fixture.session.source!,
            edits: edits,
            enabled: enabled,
          ),
        ),
      ),
    ),
  );
  Future<void> pumpPlayer(WidgetTester tester) async {
    // Initialization uses real async I/O. Drain both its Future continuations
    // and subsequent fake-time widget callbacks without releasing held gates.
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    await tester.pump();
  }

  Future<void> waitForPlayer(
    WidgetTester tester,
    bool Function() observed,
  ) async {
    for (var i = 0; i < 100 && !observed(); i++) {
      await pumpPlayer(tester);
    }
    expect(observed(), isTrue, reason: 'Expected native player callback');
  }

  Future<void> initialize(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(preview());
      for (
        var i = 0;
        i < 100 && (frames.calls == 0 || frames.active > 0);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await pumpPlayer(tester);
    expect(find.byTooltip('Play selected range'), findsOneWidget);
    expect(frames.calls, 1);
    expect(fixture.session.isBusy, isFalse);
  }

  Future<void> ready(WidgetTester tester) async {
    await initialize(tester);
    // Reach the range end through the real enabled seek callback, then hold
    // the restart seek while a separate lifecycle/settings event invalidates it.
    final strip = tester.widget<TrimStrip>(find.byType(TrimStrip));
    strip.onSeek!(fixture.session.source!.media.duration);
    await pumpPlayer(tester);
    player.heldSeek = Completer<void>();
    player.seekEntered = Completer<void>();
    await tester.ensureVisible(find.byTooltip('Play selected range'));
    await pumpPlayer(tester);
    await tester.tap(find.byTooltip('Play selected range'));
    await pumpPlayer(tester);
    await waitForPlayer(tester, () => player.seekEntered!.isCompleted);
    expect(player.plays, 0);
  }

  testWidgets('initial held volume applies latest mute before playback', (
    tester,
  ) async {
    try {
      // The pinned player sends its default volume once during initialization;
      // hold the next call, owned by MediaPreview's explicit edit setup.
      player.holdVolumeCall = 2;
      player.heldVolume = Completer<void>();
      player.volumeEntered = Completer<void>();
      await tester.runAsync(() async {
        await tester.pumpWidget(preview());
        for (var i = 0; i < 100 && !player.volumeEntered!.isCompleted; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      await waitForPlayer(tester, () => player.volumeEntered!.isCompleted);
      await tester.pumpWidget(preview(edits: const MediaEdits(mute: true)));
      await tester.runAsync(() async {
        player.heldVolume!.complete();
        for (var i = 0; i < 100 && frames.calls == 0; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      await pumpPlayer(tester);
      expect(player.volumes.values.single, 0);
      await tester.ensureVisible(find.byTooltip('Play selected range'));
      await tester.tap(find.byTooltip('Play selected range'));
      await pumpPlayer(tester);
      await waitForPlayer(tester, () => player.playedVolumes.isNotEmpty);
      expect(player.playedVolumes, [0]);
      expect(fixture.engine.videoCount, 0);
    } finally {
      final held = player.heldVolume;
      if (held != null && !held.isCompleted) held.complete();
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await Future<void>.delayed(Duration.zero);
      });
    }
  });

  for (final finalStart in [Duration.zero, const Duration(seconds: 2)]) {
    testWidgets(
      finalStart == Duration.zero
          ? 'ready edits restore original settings after a held stale write'
          : 'ready edits drain old volume and seek before latest playback',
      (tester) async {
        try {
          await initialize(tester);
          player.holdVolumeCall = player.volumeCalls + 1;
          player.heldVolume = Completer<void>();
          player.volumeEntered = Completer<void>();
          await tester.pumpWidget(
            preview(
              edits: const MediaEdits(
                mute: true,
                trimStart: Duration(seconds: 1),
              ),
            ),
          );
          await pumpPlayer(tester);
          await waitForPlayer(tester, () => player.volumeEntered!.isCompleted);
          await tester.pumpWidget(
            preview(edits: MediaEdits(trimStart: finalStart)),
          );
          await tester.ensureVisible(find.byTooltip('Play selected range'));
          await tester.tap(find.byTooltip('Play selected range'));
          await pumpPlayer(tester);
          final playsBeforeDrain = player.plays;
          player.heldVolume!.complete();
          await pumpPlayer(tester);
          await waitForPlayer(tester, () => player.playedVolumes.isNotEmpty);
          expect(playsBeforeDrain, 0);
          expect(player.volumes.values.single, 1);
          expect(player.positions.values.single, finalStart);
          expect(player.playedVolumes, [1]);
          expect(fixture.engine.videoCount, 0);
        } finally {
          final held = player.heldVolume;
          if (held != null && !held.isCompleted) held.complete();
          await tester.runAsync(() async {
            await tester.pumpWidget(const SizedBox());
            await Future<void>.delayed(Duration.zero);
          });
        }
      },
    );
  }

  for (final replace in [false, true]) {
    testWidgets('held edit cannot affect a disposed player replace=$replace', (
      tester,
    ) async {
      try {
        await initialize(tester);
        player.holdVolumeCall = player.volumeCalls + 1;
        player.heldVolume = Completer<void>();
        player.volumeEntered = Completer<void>();
        await tester.pumpWidget(preview(edits: const MediaEdits(mute: true)));
        await pumpPlayer(tester);
        await waitForPlayer(tester, () => player.volumeEntered!.isCompleted);
        if (replace) {
          final oldSource = fixture.session.source;
          await tester.runAsync(() => fixture.session.acquire(InputKind.files));
          expect(identical(oldSource, fixture.session.source), isFalse);
          await tester.runAsync(() async {
            await tester.pumpWidget(preview());
            for (var i = 0; i < 100 && frames.calls < 2; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
          });
          await pumpPlayer(tester);
          expect(frames.calls, 2);
        } else {
          await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
        }
        player.heldVolume!.complete();
        await pumpPlayer(tester);
        if (replace) {
          expect(player.volumes[player.creates], 1);
          expect(player.positions[player.creates], Duration.zero);
          expect(find.byTooltip('Play selected range'), findsOneWidget);
        }
        expect(player.plays, 0);
        expect(tester.takeException(), isNull);
        expect(fixture.engine.videoCount, 0);
      } finally {
        final held = player.heldVolume;
        if (held != null && !held.isCompleted) held.complete();
        await tester.runAsync(() async {
          await tester.pumpWidget(const SizedBox());
          await Future<void>.delayed(Duration.zero);
        });
      }
    });
  }

  testWidgets(
    'pending trim-preview seek respects a live app-tools owner before rebuild',
    (tester) async {
      await ready(tester);
      final releaseOwner = Completer<void>();
      final owner = fixture.session.withAppTools(() => releaseOwner.future);
      expect(fixture.session.isBusy, isTrue);
      // Do not build a frame: the rendered preview still has enabled=true.
      player.heldSeek!.complete();
      await tester.idle();
      expect(player.plays, 0);
      releaseOwner.complete();
      await owner;
      await pumpPlayer(tester);
      expect(fixture.session.isBusy, isFalse);
      await tester.tap(find.byTooltip('Play selected range'));
      await pumpPlayer(tester);
      expect(player.plays, 1);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('disabling ticker pauses playback without automatic resume', (
    tester,
  ) async {
    await initialize(tester);
    await tester.ensureVisible(find.byTooltip('Play selected range'));
    await tester.tap(find.byTooltip('Play selected range'));
    await pumpPlayer(tester);
    expect(player.plays, 1);
    final pauses = player.pauses;
    await tester.pumpWidget(preview(tickerEnabled: false));
    await pumpPlayer(tester);
    expect(player.pauses, greaterThan(pauses));
    await tester.pumpWidget(preview());
    await pumpPlayer(tester);
    expect(player.plays, 1);
    await tester.ensureVisible(find.byTooltip('Play selected range'));
    await tester.tap(find.byTooltip('Play selected range'));
    await pumpPlayer(tester);
    expect(player.plays, 2);
    await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
  });

  for (final opaque in [false, true]) {
    testWidgets(
      'covered preview pauses and never auto resumes opaque=$opaque',
      (tester) async {
        await initialize(tester);
        await tester.ensureVisible(find.byTooltip('Play selected range'));
        await tester.tap(find.byTooltip('Play selected range'));
        await pumpPlayer(tester);
        expect(player.plays, 1);
        final pauses = player.pauses;
        final context = tester.element(find.byType(MediaPreview));
        final navigator = Navigator.of(context);
        final covered = opaque
            ? navigator.push<void>(
                MaterialPageRoute(
                  builder: (_) => const Scaffold(body: Text('Preset review')),
                ),
              )
            : showDialog<void>(
                context: context,
                builder: (_) =>
                    const AlertDialog(title: Text('Advanced settings')),
              );
        await tester.pumpAndSettle();
        expect(player.pauses, greaterThan(pauses));
        navigator.pop();
        await covered;
        await tester.pumpAndSettle();
        expect(player.plays, 1);
        await tester.ensureVisible(find.byTooltip('Play selected range'));
        await tester.tap(find.byTooltip('Play selected range'));
        await pumpPlayer(tester);
        expect(player.plays, 2);
        await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
      },
    );
    testWidgets('covered held seek cannot play after return opaque=$opaque', (
      tester,
    ) async {
      await ready(tester);
      final context = tester.element(find.byType(MediaPreview));
      final navigator = Navigator.of(context);
      final covered = opaque
          ? navigator.push<void>(
              MaterialPageRoute(
                builder: (_) => const Scaffold(body: Text('Preset review')),
              ),
            )
          : showDialog<void>(
              context: context,
              builder: (_) =>
                  const AlertDialog(title: Text('Advanced settings')),
            );
      await tester.pumpAndSettle();
      navigator.pop();
      await covered;
      await tester.pumpAndSettle();
      player.heldSeek!.complete();
      await pumpPlayer(tester);
      expect(player.plays, 0);
      await tester.ensureVisible(find.byTooltip('Play selected range'));
      await tester.tap(find.byTooltip('Play selected range'));
      await pumpPlayer(tester);
      expect(player.plays, 1);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
    });
  }
  testWidgets(
    'live covered route rejects pending play before dependency rebuild',
    (tester) async {
      await ready(tester);
      final context = tester.element(find.byType(MediaPreview));
      final navigator = Navigator.of(context);
      final covered = showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(title: Text('Advanced settings')),
      );
      // No pump/rebuild: the stored visibility remains true, but route.isCurrent
      // has already changed synchronously through the actual Navigator push.
      player.heldSeek!.complete();
      await tester.idle();
      expect(player.plays, 0);
      await tester.pumpAndSettle();
      navigator.pop();
      await covered;
      await tester.pumpAndSettle();
      expect(player.plays, 0);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
    },
  );

  for (final event in [
    'background and resume',
    'disable and enable',
    'edit change',
    'ticker disable and enable',
  ]) {
    testWidgets('pending trim-preview seek cannot play after $event', (
      tester,
    ) async {
      await ready(tester);
      if (event == 'background and resume') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      } else if (event == 'disable and enable') {
        await tester.pumpWidget(preview(enabled: false));
        await tester.pumpWidget(preview());
      } else if (event == 'ticker disable and enable') {
        await tester.pumpWidget(preview(tickerEnabled: false));
        await tester.pumpWidget(preview());
      } else {
        await tester.pumpWidget(
          preview(edits: const MediaEdits(trimStart: Duration(seconds: 1))),
        );
      }
      player.heldSeek!.complete();
      await pumpPlayer(tester);
      expect(player.plays, 0);
      // Returning to a valid route permits a NEW explicit gesture only.
      await tester.ensureVisible(find.byTooltip('Play selected range'));
      await pumpPlayer(tester);
      await tester.tap(find.byTooltip('Play selected range'));
      await pumpPlayer(tester);
      expect(player.plays, 1);
      expect(fixture.engine.videoCount, 0);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
      expect(tester.takeException(), isNull);
    });
  }
}
