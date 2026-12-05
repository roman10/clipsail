// Separate synthetic entry point. Normal builds always target lib/main.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'jobs/job_controller.dart';
import 'jobs/job_record.dart';
import 'jobs/job_store.dart';
import 'media/ffmpeg_media_engine.dart';
import 'media/generated_fixture.dart';
import 'media/media_engine.dart';
import 'media/result_artifact.dart';
import 'platform/media_platform.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(home: ExportHarness()));
}

class ExportHarness extends StatefulWidget {
  const ExportHarness({super.key});
  @override
  State<ExportHarness> createState() => _ExportHarnessState();
}

class _ExportHarnessState extends State<ExportHarness> {
  static const methods = MethodChannel('video_converter/media_platform');
  late Directory support, lab;
  late JobController jobs;
  Map<String, dynamic>? plan;
  Map<String, bool> before = {};
  String status = 'Preparing synthetic export test';
  bool ready = false;
  Timer? polling;

  File file(String name) => File(p.join(lab.path, '$name.json'));
  Future<void> write(String name, Object value) =>
      file(name).writeAsString(jsonEncode(value), flush: true);
  void show(String value) {
    if (mounted) setState(() => status = value);
  }

  @override
  void initState() {
    super.initState();
    initialize();
  }

  Future<void> initialize() async {
    try {
      support = await getApplicationSupportDirectory();
      lab = await Directory(p.join(support.path, 'phase0-export-harness'))
          .create(recursive: true);
      final engine = FfmpegMediaEngine();
      await engine.initialize();
      jobs = JobController(
        JobStore(support),
        engine,
        platform: MethodResultPlatform(),
      );
      await jobs.initialize();
      if (await file('plan').exists()) {
        plan = jsonDecode(
          await file('plan').readAsString(),
        ) as Map<String, dynamic>;
        final record = jobs.records.singleWhere((r) => r.id == plan!['job']);
        final artifact = await jobs.store.artifact(record);
        final gate = jsonDecode(
          await file('gate').readAsString(),
        ) as Map<String, dynamic>;
        final journal = jsonDecode(
          await File(
            p.join(
              support.path,
              'export-journal',
              '${record.exportAttemptId}.json',
            ),
          ).readAsString(),
        ) as Map<String, dynamic>;
        before = {
          'completedResultRetained':
              record.state == JobState.completed && artifact != null,
          'exportInterrupted':
              record.exportState == ExportState.interrupted &&
              !record.exportVerified,
          'attemptRetained': record.exportAttemptId == gate['attempt'],
          'nativeBoundaryObserved': gate['phase'] == plan!['stage'],
          'nativeReceiptBound':
              journal['sha256'] == artifact?.resultSha256 &&
              journal['bytes'] == artifact?.result.bytes,
          'nativePhaseRetained':
              journal['phase'] ==
              (plan!['stage'] == 'copied' ? 'writing' : plan!['stage']),
          'sourceUnchanged':
              await fileSha256(jobs.store.file(record.inputPath)) ==
              record.sourceSha256,
          'conversionNotRestarted': record.runCount == 1,
          'destinationRecordedBeforeCopy': plan!['stage'] == 'selected'
              ? record.exportDestination == null
              : record.exportDestination != null,
        };
        await write('before', {
          'stage': plan!['stage'],
          'checks': before,
          'passed': before.values.every((v) => v),
        });
        show('Recovery ready');
      } else {
        show('Ready for export test');
      }
      setState(() => ready = true);
    } catch (_) {
      show('Harness initialization failed');
    }
  }

  Future<void> start(String stage) async {
    setState(() => ready = false);
    try {
      if (await file('gate').exists()) await file('gate').delete();
      if (await file('before').exists()) await file('before').delete();
      if (await file('report').exists()) await file('report').delete();
      final source = await createToneFixture(
        Directory(p.join(support.path, 'inputs', 'export-recovery-tone')),
        seconds: 60,
      );
      await jobs.createAndRun(source, const JobRequest.audio(AudioTarget.mp3));
      final id = jobs.records.first.id;
      plan = {'job': id, 'stage': stage};
      await write('plan', plan!);
      await methods.invokeMethod<void>('configureExportTest', {'phase': stage});
      polling = Timer.periodic(const Duration(milliseconds: 250), (_) async {
        final value = await methods.invokeMethod<String>('exportTestStatus');
        if (value != null) {
          polling?.cancel();
          show('Native gate: $value');
        }
      });
      show('Choose the synthetic save destination');
      await jobs.saveResult(id);
      polling?.cancel();
      show('Host missed the native gate');
    } catch (_) {
      polling?.cancel();
      show('Save test stopped before host termination');
    }
  }

  Future<void> check() async {
    setState(() => ready = false);
    var outcome = 'unavailable';
    try {
      outcome = (await jobs.checkSavedCopy(plan!['job'] as String)).name;
    } on FileActionFailure {
      /* Provider absence/access is an uncertain outcome. */
    }
    final record = jobs.records.singleWhere((r) => r.id == plan!['job']);
    final stage = plan!['stage'];
    final expected = stage == 'copied' || stage == 'verified'
        ? outcome == 'verified'
        : stage == 'writing'
        ? outcome == 'incomplete'
        : Platform.isAndroid
        ? outcome == 'incomplete'
        : outcome == 'unavailable';
    final checks = {
      ...before,
      'expectedReadOnlyObservation': expected,
      'noFalseSavedState': record.exportVerified == (outcome == 'verified'),
      'resultStillRetained':
          record.state == JobState.completed &&
          await jobs.store.artifact(record) != null,
      'sameAttempt':
          record.exportAttemptId ==
          jsonDecode(await file('gate').readAsString())['attempt'],
    };
    await write('report', {
      'stage': stage,
      'attempt': record.exportAttemptId,
      'checkOutcome': outcome,
      'checks': checks,
      'passed': checks.values.every((v) => v),
      'method': 'Native worker boundary observed; real app process terminated and relaunched; explicit read-only reconciliation.',
    });
    await write(
      'report-$stage',
      jsonDecode(await file('report').readAsString()),
    );
    show('Check result: $outcome');
    setState(() => ready = true);
  }

  @override
  void dispose() {
    polling?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(status),
            const SizedBox(height: 24),
            for (final stage in ['selected', 'writing', 'copied', 'verified'])
              FilledButton(
                onPressed: ready ? () => start(stage) : null,
                child: Text('Save test: $stage'),
              ),
            if (plan != null)
              OutlinedButton(
                onPressed: ready ? check : null,
                child: const Text('Check earlier save'),
              ),
          ],
        ),
      ),
    ),
  );
}
