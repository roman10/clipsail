// Synthetic, separate-entry-point process-death test. Never used by main.dart.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'jobs/job_controller.dart';
import 'jobs/job_record.dart';
import 'jobs/job_store.dart';
import 'media/ffmpeg_media_engine.dart';
import 'media/generated_fixture.dart';
import 'media/media_engine.dart';
import 'media/result_artifact.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const MaterialApp(
      home: Scaffold(
        body: Center(child: Text('Phase 0 synthetic recovery test')),
      ),
    ),
  );
  final support = await getApplicationSupportDirectory();
  final root = await Directory(p.join(support.path, 'phase0-harness'))
      .create(recursive: true);
  final planFile = File(p.join(root.path, 'plan.json'));
  final marker = File(p.join(root.path, 'marker.json'));
  final report = File(p.join(root.path, 'report.json'));
  try {
    final store = JobStore(root);
    final engine = FfmpegMediaEngine();
    await engine.initialize();
    final jobs = JobController(store, engine);
    await jobs.initialize();
    if (await planFile.exists()) {
      final plan =
          jsonDecode(await planFile.readAsString()) as Map<String, dynamic>;
      final completed = jobs.records.singleWhere(
        (r) => r.id == plan['completedId'],
      );
      final interrupted = jobs.records.singleWhere(
        (r) => r.id == plan['interruptedId'],
      );
      final artifact = await store.artifact(completed);
      final source = store.file(interrupted.inputPath);
      final partials = await store.outputDirectory(interrupted.id).exists()
          ? await store.outputDirectory(interrupted.id).list().length
          : 0;
      final checks = {
        'completedResultRetained':
            completed.state == JobState.completed && artifact != null,
        'interruptedNotCompleted': interrupted.state == JobState.interrupted,
        'sourceUnchanged': await fileSha256(source) == interrupted.sourceSha256,
        'incompleteOutputRemoved': partials == 0,
        'exportOutcomeUnknown':
            completed.exportState == ExportState.interrupted,
        'exportAttemptRetained':
            completed.exportAttemptId == 'synthetic-export-1',
        'requestUnchanged': interrupted.request.audioTarget == AudioTarget.mp3,
        'noAutomaticRestart': interrupted.runCount == 1,
      };
      await report.writeAsString(
        jsonEncode({
          'platform': Platform.operatingSystem,
          'passed': checks.values.every((v) => v),
          'checks': checks,
          'method': 'Native FFmpeg progress observed, host terminated app, same installed app relaunched.',
        }),
        flush: true,
      );
      return;
    }
    final short = await createToneFixture(
      Directory(p.join(root.path, 'inputs', 'short')),
    );
    await jobs.createAndRun(short, const JobRequest.audio(AudioTarget.m4a));
    final completedId = jobs.records.single.id;
    final long = await createToneFixture(
      Directory(p.join(root.path, 'inputs', 'long')),
      seconds: 600,
    );
    final pending = await store.create(
      long,
      const JobRequest.audio(AudioTarget.mp3),
    );
    await planFile.writeAsString(
      jsonEncode({'completedId': completedId, 'interruptedId': pending.id}),
      flush: true,
    );
    await jobs.initialize();
    final completed = jobs.records.singleWhere((r) => r.id == completedId).update(
      exportState: ExportState.writing,
      exportAttemptId: 'synthetic-export-1',
      exportDestination: 'synthetic:unknown',
    );
    await store.save(completed);
    var marked = false;
    jobs.addListener(() {
      if (!marked && jobs.progress > 0 && jobs.progress < .9) {
        marked = true;
        marker
            .writeAsString(
              jsonEncode({'nativeProgress': jobs.progress}),
              flush: true,
            )
            .ignore();
      }
    });
    await jobs.run(pending.id);
    // If the host did not terminate inside the native processing window, the
    // next launch must fail the interrupted-state assertion rather than fake it.
    await report.writeAsString(
      jsonEncode({
        'passed': false,
        'reason': 'Host missed native processing window',
      }),
      flush: true,
    );
  } catch (_) {
    await report.writeAsString(
      jsonEncode({'passed': false, 'reason': 'Harness operation failed'}),
      flush: true,
    );
  }
}
