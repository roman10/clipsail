// Explicitly selected OS lifecycle qualification with generated local media.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ffmpeg_kit_next_flutter/ffmpeg_kit_config.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'jobs/job_controller.dart';
import 'jobs/job_record.dart';
import 'jobs/job_store.dart';
import 'media/ffmpeg_media_engine.dart';
import 'media/ffmpeg_runtime.dart';
import 'media/media_engine.dart';
import 'media/result_artifact.dart';
import 'platform/processing_lifecycle.dart';
import 'platform/processing_notifications.dart';
import 'platform/processing_notification_controls.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  const signedIosLab = bool.fromEnvironment('PROCESSING_LIFECYCLE_LAB');
  if (!kDebugMode && !(Platform.isIOS && signedIosLab)) {
    throw StateError('Lifecycle lab requires Debug or an opted-in iOS build');
  }
  runApp(const MaterialApp(home: LifecycleHarness()));
}

class _TimedRuntime extends FfmpegRuntime {
  bool encoding = false;
  int encodes = 0;
  int? lastExit;
  @override
  Future<NativeCommandResult> execute(
    List<String> arguments, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    final encode = arguments.last.endsWith('.mp4');
    if (encode) {
      encoding = true;
      encodes++;
      final index = arguments.indexOf('-i');
      // Real native input-rate limiting creates an observable OS test window.
      // It is timing control, never performance or native-error evidence.
      arguments = [
        ...arguments.take(index),
        '-readrate',
        '1',
        ...arguments.skip(index),
      ];
    }
    try {
      return await super.execute(
        arguments,
        duration: duration,
        onProgress: onProgress,
      );
    } finally {
      if (encode) {
        final session = await FFmpegKitConfig.getLastSession();
        lastExit = (await session?.getReturnCode())?.getValue();
        encoding = false;
      }
    }
  }
}

class LifecycleHarness extends StatefulWidget {
  const LifecycleHarness({super.key});
  @override
  State<LifecycleHarness> createState() => _LifecycleHarnessState();
}

class _LifecycleHarnessState extends State<LifecycleHarness> {
  final lifecycle = NativeProcessingLifecycle();
  final runtime = _TimedRuntime();
  late Directory control, workspace;
  late JobController jobs;
  late String run;
  int seen = 0;
  bool busy = false;
  String status = 'Preparing lifecycle lab';
  Timer? timer;
  Completer<void>? _start;
  bool _requiresStart = !kDebugMode;
  File file(String name) => File(p.join(control.path, name));
  Future<void> write(String name, Object value) async {
    final next = file('$name.next');
    await next.writeAsString(jsonEncode(value), flush: true);
    await next.rename(file('$name.json').path);
  }

  @override
  void initState() {
    super.initState();
    initialize();
  }

  Future<void> initialize() async {
    control = await Directory(
      p.join((await getTemporaryDirectory()).path, 'phase0-lifecycle-harness'),
    ).create(recursive: true);
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (!await file('config.json').exists()) {
      if (DateTime.now().isAfter(deadline)) {
        throw StateError('Missing lab configuration');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final config = jsonDecode(await file('config.json').readAsString()) as Map;
    _requiresStart = !kDebugMode || config['userStart'] == true;
    final suite = config['suite'] as String;
    if (!RegExp(r'^[a-z0-9-]{8,100}$').hasMatch(suite)) {
      throw StateError('Invalid lab namespace');
    }
    workspace = await Directory(
      p.join(
        (await getApplicationSupportDirectory()).path,
        'phase0-lifecycle-lab',
        suite,
      ),
    ).create(recursive: true);
    jobs = JobController(
      JobStore(workspace),
      FfmpegMediaEngine(runtime: runtime),
      lifecycle: lifecycle,
    );
    await jobs.initialize();
    run =
        '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32).toRadixString(16)}';
    await write('bootstrap', {
      'run': run,
      'pid': pid,
      'workspace': workspace.path,
      'control': control.path,
      'policy': (await lifecycle.policy()).name,
      'recovered': jobs.records
          .map(
            (j) => {'id': j.id, 'state': j.state.name, 'runCount': j.runCount},
          )
          .toList(),
      'encodes': runtime.encodes,
      'native': await snapshot(),
    });
    setState(() => status = 'Lifecycle lab ready');
    timer = Timer.periodic(const Duration(milliseconds: 100), (_) => poll());
  }

  Future<Map<dynamic, dynamic>> snapshot() async =>
      (await const MethodChannel('video_converter/processing_lifecycle')
          .invokeMapMethod<dynamic, dynamic>('snapshot'))!;
  Future<void> poll() async {
    if (busy || !await file('command.json').exists()) return;
    Map value;
    try {
      value = jsonDecode(await file('command.json').readAsString()) as Map;
    } catch (_) {
      return;
    }
    if (value['run'] != run ||
        value['sequence'] is! int ||
        value['sequence'] <= seen) {
      return;
    }
    seen = value['sequence'] as int;
    busy = true;
    try {
      final operation = value['operation'] as String;
      if (operation == 'ui-finish') {
        if (mounted) setState(() => status = 'Lifecycle lab finished');
        await write('outcome', {'run': run, 'sequence': seen, 'passed': true});
        return;
      }
      if (operation == 'snapshot') {
        await write('outcome', {
          'run': run,
          'sequence': seen,
          'passed': true,
          'native': await snapshot(),
        });
        return;
      }
      String id;
      if (operation == 'start') {
        final fixture = file('fixture.mp4');
        final source = File(p.join(workspace.path, 'inputs', 'synthetic.mp4'));
        if (await source.exists()) {
          if (await fileSha256(source) != await fileSha256(fixture)) {
            throw StateError('Original fixture changed');
          }
        } else {
          await source.parent.create(recursive: true);
          await fixture.copy(source.path);
        }
        final job = await jobs.store.create(
          source,
          const JobRequest.video(
            VideoSettings(videoBitrate: 64000, audioBitrate: 32000),
          ),
        );
        id = job.id;
        await jobs.initialize();
        await write('plan', {
          'run': run,
          'job': id,
          'request': job.request.toJson(),
          'source': job.inputPath,
          'sourceSha256': job.sourceSha256,
        });
      } else if (operation == 'retry') {
        id = value['job'] as String;
      } else {
        throw StateError('Unknown lifecycle operation');
      }
      var marked = false;
      var observed = -1.0;
      void progress() async {
        if (!runtime.encoding ||
            jobs.progress <= 0 ||
            jobs.progress == observed) {
          return;
        }
        observed = jobs.progress;
        file('stats.json').writeAsStringSync(
          jsonEncode({'run': run, 'pid': pid, 'job': id, 'fraction': observed}),
          flush: true,
        );
        if (marked) return;
        marked = true;
        if (value['recreate'] == true) {
          const MethodChannel('video_converter/processing_lifecycle')
              .invokeMethod<void>('recreateActivity')
              .ignore();
        }
        if (mounted) setState(() => status = 'Lifecycle encoding');
        write('live', {
          'run': run,
          'pid': pid,
          'job': id,
          'nativeProgress': true,
          'fraction': observed,
          'policy': jobs.processingPolicy?.name,
          'native': await snapshot(),
        }).ignore();
      }

      jobs.addListener(progress);
      Object? failure;
      try {
        if (_requiresStart) {
          final start = Completer<void>();
          setState(() {
            _start = start;
            status = 'Lifecycle conversion ready';
          });
          await start.future;
        }
        await jobs.run(id);
      } catch (error) {
        failure = error;
      } finally {
        jobs.removeListener(progress);
      }
      final current = jobs.records.singleWhere((j) => j.id == id);
      await write('outcome', {
        'run': run,
        'sequence': seen,
        'passed': true,
        'job': id,
        'state': current.state.name,
        'runCount': current.runCount,
        'error': failure is MediaFailure
            ? failure.code.name
            : failure == null
            ? null
            : 'failed',
        'sourceSha256': await fileSha256(jobs.store.file(current.inputPath)),
        'encodes': runtime.encodes,
        'nativeExit': runtime.lastExit,
        'result': current.resultPath,
        'resultSha256': current.resultSha256,
        'native': await snapshot(),
      });
      if (mounted) setState(() => status = 'Lifecycle ${current.state.name}');
    } catch (error, stack) {
      await file('failure.txt').writeAsString('$error\n$stack', flush: true);
      await write('outcome', {'run': run, 'sequence': seen, 'passed': false});
    } finally {
      busy = false;
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Column(
        children: [
          Text(status),
          ProcessingNotificationControls(
            platform: const NativeProcessingNotifications(),
            enabled: !busy,
          ),
          if (_start case final start?)
            ElevatedButton(
              onPressed: () {
                setState(() => _start = null);
                start.complete();
              },
              child: const Text('Start lifecycle conversion'),
            ),
        ],
      ),
    ),
  );
}
