import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/queue/now_card.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/platform/processing_lifecycle.dart';

import '../support/session_fixture.dart';
import '../support/widget_session_disposal.dart';

class _ForegroundLease implements ProcessingLifecycle {
  @override
  Future<ProcessingPolicy> begin(
    String token,
    void Function(ProcessingStop) stop,
  ) async => ProcessingPolicy.foregroundOnly;
  @override
  void progress(String token, double fraction, MediaStage stage) {}
  @override
  Future<ProcessingStop?> stopReason(String token) async => null;
  @override
  Future<void> finish(String token, {required bool success}) async {}
}

void main() {
  testWidgets('a completed job still shown busy never regresses to step 1', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(
      () => SessionFixture.create(lifecycle: _ForegroundLease()),
    ))!;
    late Completer<void> entered;
    late Completer<ConversionResult> finish;
    Future<void>? running;
    addTearDown(() async {
      await tester.runAsync(() async {
        if (!finish.isCompleted) {
          finish.completeError(const MediaFailure(MediaError.canceled));
        }
        await running;
      });
      await disposeWidgetSession(tester, fixture);
    });
    await tester.runAsync(() async {
      entered = Completer<void>();
      finish = Completer<ConversionResult>();
      await fixture.session.acquire(InputKind.files);
      final plan = ConversionPlan.mp4(
        source: fixture.session.source!,
        capabilities: await fixture.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
      );
      fixture.engine.onVideo = (input, directory, settings) {
        entered.complete();
        return finish.future;
      };
      running = fixture.session.convertVideo(plan);
      await entered.future.timeout(const Duration(seconds: 10));
    });
    expect(fixture.session.isConverting, isTrue);
    final completed = fixture.session.currentJob!.update(
      state: JobState.completed,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: NowCard(
              session: fixture.session,
              job: completed,
              stopLabel: 'Cancel conversion',
              progressLabel: 'Processing media',
            ),
          ),
        ),
      ),
    );
    expect(find.textContaining('Step 3 of 3'), findsOneWidget);
    expect(find.textContaining('Step 1 of 3'), findsNothing);
    expect(find.text('File checked'), findsOneWidget);
    expect(find.text('Checking the file'), findsNothing);
    expect(find.text('Result checked'), findsOneWidget);
  });
}
