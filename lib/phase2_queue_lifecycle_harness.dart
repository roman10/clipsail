// Separate Debug entry point. Never imported by the product application.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app/feature_policy.dart';
import 'jobs/job_controller.dart';
import 'jobs/job_record.dart';
import 'jobs/job_store.dart';
import 'media/ffmpeg_media_engine.dart';
import 'media/ffmpeg_runtime.dart';
import 'media/media_engine.dart';
import 'queue/queue_controller.dart';
import 'queue/queue_store.dart';
import 'storage/application_support_root.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kDebugMode) throw StateError('Queue lifecycle lab requires Debug');
  runApp(const MaterialApp(home: QueueLifecycleLab()));
}

/// Existing lifecycle-lab timing pattern: real native reads, not fake progress.
class QueueLabRuntime extends FfmpegRuntime {
  bool active = false, slow = true;
  int encodes = 0;
  double positiveProgress = 0;
  @override
  Future<NativeCommandResult> execute(
    List<String> arguments, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    final encode = arguments.last.endsWith('.mp4');
    if (!encode) {
      return super.execute(
        arguments,
        duration: duration,
        onProgress: onProgress,
      );
    }
    active = true;
    positiveProgress = 0;
    encodes++;
    if (slow && duration != null && duration > const Duration(seconds: 1)) {
      final input = arguments.indexOf('-i');
      if (input < 0) throw StateError('Missing native input');
      arguments = [
        ...arguments.take(input),
        '-readrate',
        '0.1',
        ...arguments.skip(input),
      ];
    }
    try {
      return await super.execute(
        arguments,
        duration: duration,
        onProgress: (value) {
          positiveProgress = value;
          onProgress?.call(value);
        },
      );
    } finally {
      active = false;
    }
  }
}

class QueueLifecycleLab extends StatefulWidget {
  const QueueLifecycleLab({super.key});
  @override
  State<QueueLifecycleLab> createState() => _QueueLifecycleLabState();
}

class _QueueLifecycleLabState extends State<QueueLifecycleLab> {
  late Directory control, workspace;
  late JobController jobs;
  late QueueController queue;
  final runtime = QueueLabRuntime();
  late String run;
  Timer? timer;
  bool polling = false;
  int seen = 0;
  String? error;
  String status = 'Preparing queue lifecycle lab';
  Future<void>? operation;
  File file(String name) => File(p.join(control.path, name));
  Future<void> write(String name, Object value) async {
    final temporary = file('$name.next');
    await temporary.writeAsString(jsonEncode(value), flush: true);
    await temporary.rename(file('$name.json').path);
  }

  @override
  void initState() {
    super.initState();
    initialize();
  }

  Future<void> initialize() async {
    try {
      control = await Directory(
        p.join((await getTemporaryDirectory()).path, 'phase2-queue-lifecycle'),
      ).create(recursive: true);
      final deadline = DateTime.now().add(const Duration(seconds: 60));
      while (!await file('config.json').exists()) {
        if (DateTime.now().isAfter(deadline)) {
          throw StateError('Missing lab config');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final config =
          jsonDecode(await file('config.json').readAsString()) as Map;
      final suite = config['suite'] as String;
      if (!RegExp(r'^queue-[a-f0-9]{32}$').hasMatch(suite)) {
        throw StateError('Unsafe suite');
      }
      final support = await canonicalApplicationSupportRoot(
        await getApplicationSupportDirectory(),
      );
      workspace = await Directory(
        p.join(support.path, 'phase2-queue-lifecycle', suite),
      ).create(recursive: true);
      jobs = JobController(
        JobStore(workspace),
        FfmpegMediaEngine(runtime: runtime),
      );
      await jobs.initialize();
      queue = QueueController(
        store: QueueStore(Directory(p.join(workspace.path, 'queue'))),
        jobs: jobs,
        features: const FeaturePolicy(internalProEnabled: true),
        canContinue: () => true,
      );
      await queue.initialize();
      run = '$pid-${DateTime.now().microsecondsSinceEpoch}';
      await write('bootstrap', await snapshot());
      if (mounted) setState(() => status = 'Queue lifecycle lab ready');
      timer = Timer.periodic(const Duration(milliseconds: 100), (_) => poll());
    } catch (e) {
      if (mounted) {
        setState(() => status = 'Queue lifecycle initialization failed: $e');
      }
      rethrow;
    }
  }

  Future<Map<String, Object?>> snapshot() async => {
    'run': run,
    'pid': pid,
    'workspace': workspace.path,
    'nativeActive': runtime.active,
    'nativePositiveProgress': runtime.positiveProgress,
    'encodesThisProcess': runtime.encodes,
    'running': queue.isRunning,
    'error': error,
    'queue': queue.record?.toJson(),
    'jobs': jobs.retainedRecords.map((j) => j.toJson()).toList(),
  };
  Future<void> poll() async {
    if (polling) return;
    polling = true;
    try {
      if (!await file('command.json').exists()) return;
      final command =
          jsonDecode(await file('command.json').readAsString()) as Map;
      if (command['run'] != run ||
          command['sequence'] is! int ||
          command['sequence'] <= seen) {
        return;
      }
      seen = command['sequence'] as int;
      switch (command['operation']) {
        case 'prepare':
          if (queue.record != null || jobs.retainedRecords.isNotEmpty) {
            throw StateError('Already prepared');
          }
          final bytes = await rootBundle.load('assets/fixtures/landscape.mp4');
          final input = await File(
            p.join(workspace.path, 'inputs', 'known.mp4'),
          ).create(recursive: true);
          await input.writeAsBytes(
            bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
            flush: true,
          );
          final ids = <String>[];
          for (var i = 0; i < 3; i++) {
            final job = await jobs.store.create(
              input,
              JobRequest.video(
                VideoSettings(
                  maxLongEdge: 160,
                  maxShortEdge: 120,
                  frameRate: 15,
                  videoBitrate: 128000,
                  edits: MediaEdits(
                    trimEnd: Duration(milliseconds: i == 1 ? 2000 : 500),
                  ),
                ),
              ),
              snapshots: JobSnapshots(
                batch: BatchSnapshot(id: 'lifecycle', position: i, total: 3),
              ),
            );
            ids.add(job.id);
          }
          await jobs.initialize();
          await queue.create('lifecycle', ids);
        case 'start':
          if (queue.isRunning || operation != null) {
            throw StateError('Already running');
          }
          operation = queue
              .start()
              .catchError((Object e) {
                error = '$e';
              })
              .whenComplete(() {
                operation = null;
              });
        case 'cancel-running':
          if (!runtime.active ||
              runtime.positiveProgress <= 0 ||
              !queue.isRunning) {
            throw StateError('Native processing not observed');
          }
          await queue.setStopAfterCurrent(true);
          await queue.cancelCurrent();
          await operation;
        case 'retry-continue':
          if (runtime.active || queue.isRunning) {
            throw StateError('Still running');
          }
          final member = queue.record!.members[1];
          await queue.retry(member.jobId);
          runtime.slow = false;
          operation = queue
              .start()
              .catchError((Object e) {
                error = '$e';
              })
              .whenComplete(() {
                operation = null;
              });
        case 'snapshot':
          break;
        default:
          throw StateError('Unknown lab command');
      }
      await write('outcome', {
        'sequence': seen,
        'passed': true,
        ...await snapshot(),
      });
    } catch (e) {
      await write('outcome', {
        'sequence': seen,
        'passed': false,
        'commandError': '$e',
        ...await snapshot(),
      });
    } finally {
      polling = false;
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Scaffold(body: Center(child: Text(status)));
}
