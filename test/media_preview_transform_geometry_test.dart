// Uses the platform-interface fake from the pinned player dependency.
// ignore_for_file: depend_on_referenced_packages
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:video_converter/features/configure/media_preview.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_edits.dart';

import 'app/media_preview_fallback_test.dart' show TestFilmstrip;
import 'app/media_preview_playback_test.dart' show ReadyPreviewPlayer;
import 'support/session_fixture.dart';

// Deliberately asymmetric inset corners: a reversed axis or wrong transform
// order cannot pass by swapping two identical points around the center.
const _landmarks = <String, Offset>{
  'red upper-left': Offset(.09, .14),
  'green upper-right': Offset(.83, .21),
  'blue lower-right': Offset(.91, .79),
  'amber lower-left': Offset(.18, .88),
};
const _planeKey = ValueKey('fake-video-source-plane');

class _CornerPlayer extends ReadyPreviewPlayer {
  @override
  Widget buildView(int playerId) => LayoutBuilder(
    builder: (context, constraints) => SizedBox.expand(
      key: _planeKey,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final point in _landmarks.entries)
            Positioned(
              left: constraints.maxWidth * point.value.dx - 4,
              top: constraints.maxHeight * point.value.dy - 4,
              child: SizedBox(
                key: ValueKey(point.key),
                width: 8,
                height: 8,
                child: Text(point.key, maxLines: 1),
              ),
            ),
        ],
      ),
    ),
  );
}

// An explicit unit-square truth table, independent of Flutter transform
// widgets/matrices and the production FFmpeg filter strings. Screen y is down.
Offset _displayPoint(Offset source, int clockwiseTurns, bool h, bool v) {
  final rotated = switch (clockwiseTurns) {
    0 => source,
    1 => Offset(1 - source.dy, source.dx),
    2 => Offset(1 - source.dx, 1 - source.dy),
    3 => Offset(source.dy, 1 - source.dx),
    _ => throw ArgumentError.value(clockwiseTurns),
  };
  return Offset(
    h ? 1 - rotated.dx : rotated.dx,
    v ? 1 - rotated.dy : rotated.dy,
  );
}

Rect _renderedBounds(RenderBox box) {
  final corners = [
    Offset.zero,
    Offset(box.size.width, 0),
    Offset(0, box.size.height),
    Offset(box.size.width, box.size.height),
  ].map(box.localToGlobal).toList();
  return Rect.fromLTRB(
    corners.map((p) => p.dx).reduce(math.min),
    corners.map((p) => p.dy).reduce(math.min),
    corners.map((p) => p.dx).reduce(math.max),
    corners.map((p) => p.dy).reduce(math.max),
  );
}

void main() {
  testWidgets(
    'preview renders rotate then displayed-axis flips in every orientation',
    (tester) async {
      final previous = VideoPlayerPlatform.instance;
      final player = _CornerPlayer();
      VideoPlayerPlatform.instance = player;
      final frames = TestFilmstrip();
      final fixture = (await tester.runAsync(() async {
        final fixture = await SessionFixture.create(previewFilmstrip: frames);
        await fixture.session.acquire(InputKind.files);
        return fixture;
      }))!;
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => fixture.root.path);
      try {
        Widget preview(MediaEdits edits) => MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MediaPreview(
                session: fixture.session,
                source: fixture.session.source!,
                edits: edits,
                enabled: true,
              ),
            ),
          ),
        );
        await tester.pumpWidget(preview(const MediaEdits()));
        // Drain real file/filmstrip work and fake-frame player initialization
        // separately; no play, seek gesture, or native media operation is issued.
        for (var i = 0; i < 100; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          if (find.byKey(_planeKey).evaluate().isNotEmpty &&
              frames.calls > 0 &&
              frames.active == 0) {
            break;
          }
        }
        await tester.pump();
        expect(find.byKey(_planeKey), findsOneWidget);
        expect(fixture.session.isBusy, isFalse);

        for (var turns = 0; turns < 4; turns++) {
          for (final h in [false, true]) {
            for (final v in [false, true]) {
              final reason = 'clockwise=$turns, horizontal=$h, vertical=$v';
              await tester.pumpWidget(
                preview(
                  MediaEdits(
                    quarterTurns: turns,
                    flipHorizontal: h,
                    flipVertical: v,
                  ),
                ),
              );
              await tester.pump();
              final plane = tester.renderObject<RenderBox>(
                find.byKey(_planeKey),
              );
              final stageFinder = find.ancestor(
                of: find.byKey(_planeKey),
                matching: find.byWidgetPredicate(
                  (widget) => widget is SizedBox && widget.height == 180,
                ),
              );
              expect(stageFinder, findsOneWidget, reason: reason);
              final stage = tester.getRect(stageFinder);
              // The fake reports 1920x1080. Derive fitted displayed dimensions
              // from that source and the actual viewport, not the transformed box.
              final aspect = turns.isOdd ? 1080 / 1920 : 1920 / 1080;
              final width = math.min(stage.width, stage.height * aspect);
              final height = width / aspect;
              final expected = Rect.fromCenter(
                center: stage.center,
                width: width,
                height: height,
              );
              final actual = _renderedBounds(plane);
              expect(actual.left, closeTo(expected.left, .001), reason: reason);
              expect(actual.top, closeTo(expected.top, .001), reason: reason);
              expect(actual.width, closeTo(width, .001), reason: reason);
              expect(actual.height, closeTo(height, .001), reason: reason);
              for (final point in _landmarks.entries) {
                final marker = tester.renderObject<RenderBox>(
                  find.byKey(ValueKey(point.key)),
                );
                final actualCenter = marker.localToGlobal(
                  marker.size.center(Offset.zero),
                );
                final normalized = _displayPoint(point.value, turns, h, v);
                expect(
                  actualCenter.dx,
                  closeTo(expected.left + normalized.dx * width, .001),
                  reason: '$reason: ${point.key} x',
                );
                expect(
                  actualCenter.dy,
                  closeTo(expected.top + normalized.dy * height, .001),
                  reason: '$reason: ${point.key} y',
                );
              }
              expect(
                player.plays,
                0,
                reason: 'Geometry edits never autoplay: $reason',
              );
              expect(tester.takeException(), isNull, reason: reason);
            }
          }
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.runAsync(() async {
          for (var i = 0; i < 100 && frames.active > 0; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          await fixture.dispose();
        });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        VideoPlayerPlatform.instance = previous;
      }
    },
  );
}
