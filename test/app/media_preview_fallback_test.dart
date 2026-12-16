// Platform-interface fake uses the already pinned video_player dependency.
// ignore_for_file: depend_on_referenced_packages

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:video_converter/features/configure/media_preview.dart';
import 'package:video_converter/features/configure/trim_timeline.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_edits.dart';
import 'package:video_converter/media/media_filmstrip.dart';

import '../support/session_fixture.dart';

class UnsupportedPlayer extends VideoPlayerPlatform {
  int creates = 0;
  final failed = <int, StreamController<VideoEvent>>{};
  final initializationGates = <int, Completer<void>>{};
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = ++creates;
    failed[id] = StreamController<VideoEvent>();
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    final events = failed[playerId]!;
    scheduleMicrotask(
      () => events.addError(
        PlatformException(
          code: 'fixture-player-unavailable',
          message: 'Generated player failure',
        ),
      ),
    );
    return events.stream;
  }

  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
    int playerId,
    bool preventsDisplaySleepDuringVideoPlayback,
  ) async {
    await initializationGates[playerId]?.future;
  }

  @override
  Future<void> dispose(int playerId) async {
    await failed.remove(playerId)?.close();
  }
}

class TestFilmstrip extends MediaFilmstrip {
  int calls = 0, active = 0, maximumActive = 0;
  void Function()? onExtract;
  Completer<void>? gate;
  @override
  Future<List<Uint8List>> extract({
    required File input,
    required Directory temporaryRoot,
  }) async {
    calls++;
    active++;
    if (active > maximumActive) maximumActive = active;
    onExtract?.call();
    try {
      await gate?.future;
      return [
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        ),
      ];
    } finally {
      active--;
    }
  }
}

void main() {
  late SessionFixture fixture;
  late TestFilmstrip frames;
  late UnsupportedPlayer player;
  late VideoPlayerPlatform originalPlatform;
  setUp(() async {
    originalPlatform = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = player = UnsupportedPlayer();
    frames = TestFilmstrip();
    fixture = await SessionFixture.create(previewFilmstrip: frames);
    await fixture.session.acquire(InputKind.files);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => fixture.root.path,
        );
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    VideoPlayerPlatform.instance = originalPlatform;
    await fixture.dispose();
  });
  Widget preview() => MaterialApp(
    home: Scaffold(
      body: MediaPreview(
        session: fixture.session,
        source: fixture.session.source!,
        edits: const MediaEdits(),
        enabled: true,
      ),
    ),
  );
  Future<void> drain(WidgetTester tester, {bool expectFrames = true}) async {
    await tester.runAsync(() async {
      for (
        var index = 0;
        index < 100 &&
            (player.creates == 0 ||
                (expectFrames && (frames.calls == 0 || frames.active > 0)));
        index++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // Let real filesystem receipt checks and image decoding settle too.
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
  }

  testWidgets(
    'player initialization failure still extracts frames under the session lease',
    (tester) async {
      frames.onExtract = () => expect(fixture.session.isBusy, isTrue);
      await tester.runAsync(() => tester.pumpWidget(preview()));
      await drain(tester);
      expect(
        find.textContaining('Preview is unavailable for this file'),
        findsOneWidget,
      );
      expect(find.byType(TrimStrip), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-frame-0')), findsOneWidget);
      expect(frames.calls, 1);
      expect(frames.maximumActive, 1);
      expect(fixture.engine.videoCount, 0);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
    },
  );

  testWidgets(
    'scrolling a preview out and back retains its player and frame strip',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.runAsync(
        () => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                controller: scroll,
                children: [
                  MediaPreview(
                    session: fixture.session,
                    source: fixture.session.source!,
                    edits: const MediaEdits(),
                    enabled: true,
                  ),
                  const SizedBox(height: 1800),
                  const Text('End of setup'),
                ],
              ),
            ),
          ),
        ),
      );
      await drain(tester);
      expect(player.creates, 1);
      expect(frames.calls, 1);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('End of setup').hitTestable(), findsOneWidget);
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      await drain(tester);
      expect(player.creates, 1);
      expect(frames.calls, 1);
      expect(find.byType(TrimStrip), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-frame-0')), findsOneWidget);
      expect(fixture.session.isBusy, isFalse);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
      expect(player.failed, isEmpty);
    },
  );

  testWidgets(
    'another app-tools owner prevents fallback extraction after player failure',
    (tester) async {
      await fixture.session.withAppTools(() async {
        await tester.runAsync(() => tester.pumpWidget(preview()));
        await drain(tester, expectFrames: false);
        expect(frames.calls, 0);
      });
      // Without frames the same strip shows a plain track.
      expect(find.byType(TrimStrip), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-frame-0')), findsNothing);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
    },
  );

  testWidgets(
    'old initialize failure after source replacement cannot extract for the replacement',
    (tester) async {
      final oldInitialization = Completer<void>();
      player.initializationGates[1] = oldInitialization;
      await tester.runAsync(() => tester.pumpWidget(preview()));
      expect(player.creates, 1);
      expect(frames.calls, 0);
      await tester.runAsync(() async {
        await fixture.session.acquire(InputKind.files);
        await tester.pumpWidget(preview());
      });
      await drain(tester);
      expect(player.creates, 2);
      expect(frames.calls, 1);
      oldInitialization.completeError(
        PlatformException(
          code: 'old-player',
          message: 'Late old-source failure',
        ),
      );
      await drain(tester);
      expect(frames.calls, 1);
      expect(frames.maximumActive, 1);
      expect(find.byType(TrimStrip), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-frame-0')), findsOneWidget);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'disposing during fallback retains operation ownership until extractor drains',
    (tester) async {
      frames.gate = Completer<void>();
      await tester.runAsync(() => tester.pumpWidget(preview()));
      await tester.runAsync(() async {
        for (var index = 0; frames.calls == 0 && index < 100; index++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      expect(frames.calls, 1);
      expect(fixture.session.isBusy, isTrue);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
      expect(fixture.session.isBusy, isTrue);
      frames.gate!.complete();
      await drain(tester);
      expect(fixture.session.isBusy, isFalse);
      expect(frames.maximumActive, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
