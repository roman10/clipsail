import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/processing/processing_page.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_types.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture f;
  late DateTime now;
  setUp(() async {
    now = DateTime.now().toUtc();
    f = await SessionFixture.create(clock: () => now);
    await f.session.acquire(InputKind.files);
    final input = f.session.source!.input;
    await File('${f.root.path}/input-attempts/${input.attempt}.json').parent
        .create(recursive: true);
    await File('${f.root.path}/input-attempts/${input.attempt}.json')
        .writeAsString(
          jsonEncode({
            'schemaVersion': 1,
            'attempt': input.attempt,
            'kind': 'files',
            'phase': 'staged',
          }),
        );
    f.engine.onAudio = (_, _, _) async =>
        throw const MediaFailure(MediaError.canceled);
    await f.session.convertAudio(
      AudioConversionPlan.create(
        source: f.session.source!,
        capabilities: await f.engine.initialize(),
        target: AudioTarget.mp3,
      ),
    );
  });
  tearDown(() => f.dispose());

  testWidgets(
    'retry warning precedes expiry; selected input survives; replacing it permits expiry and removes stale restart',
    (tester) async {
      final job = f.session.currentJob!;
      final source = f.session.source!.input.file;
      await tester.pumpWidget(
        MaterialApp(
          home: ProcessingPage(session: f.session, jobId: job.id),
        ),
      );
      expect(find.textContaining('eligible for cleanup after'), findsOneWidget);
      expect(find.text('Restart conversion'), findsOneWidget);
      now = now.add(const Duration(days: 8));
      await tester.runAsync(f.session.maintainRetention);
      expect(await tester.runAsync(source.exists), isTrue);
      await tester.runAsync(() => f.session.acquire(InputKind.files));
      await tester.runAsync(f.session.maintainRetention);
      await tester.pumpAndSettle();
      expect(await tester.runAsync(source.exists), isFalse);
      expect(
        find.textContaining('The staged input has expired'),
        findsOneWidget,
      );
      expect(find.text('Restart conversion'), findsNothing);
      expect(find.text('Back to Library'), findsOneWidget);
      final encodes = f.engine.audioCount;
      // Even a stale direct restart command cannot bypass the durable expiry.
      await tester.runAsync(() => f.session.restartJob(job.id));
      expect(f.engine.audioCount, encodes);
      expect(f.session.conversionError, MediaError.inputUnavailable);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'completed receipt remains openable after staged input expires',
    () async {
      f.engine.onAudio = null;
      await f.session.convertAudio(
        AudioConversionPlan.create(
          source: f.session.source!,
          capabilities: await f.engine.initialize(),
          target: AudioTarget.mp3,
        ),
      );
      final job = f.session.currentJob!;
      expect(job.state, JobState.completed);
      final result = f.session.result!.file;
      final bytes = await result.readAsBytes();
      now = now.add(const Duration(days: 8));
      await f.session.acquire(InputKind.files);
      await f.session.maintainRetention();
      expect(f.session.retainedInputStatus(job)!.expired, isTrue);
      final artifact = await f.session.jobs.readResult(job.id);
      expect(await artifact.result.file.readAsBytes(), bytes);
      expect(
        (await f.session.jobs.store.load(job.id)).state,
        JobState.completed,
      );
      expect(f.session.preferredAudioTarget, AudioTarget.mp3);
    },
  );
}
