// Explicitly opted-in Release measurements; never a product entry point.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kReleaseMode ||
      !(Platform.isIOS || Platform.isAndroid) ||
      !const bool.fromEnvironment('PERFORMANCE_LAB')) {
    throw StateError('Performance lab requires opted-in mobile Release');
  }
  runApp(const MaterialApp(home: PerformanceHarness()));
}

class _MeasuredRuntime extends FfmpegRuntime {
  final commands = <Map<String, Object?>>[];
  Directory? candidateDirectory;
  final candidates = <Map<String, Object?>>[];
  String? expectedCodecName;
  @override
  Future<NativeCommandResult> execute(
    List<String> arguments, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    final encoding =
        arguments.contains('h264_videotoolbox') ||
        arguments.contains('h264_mediacodec');
    if (encoding && expectedCodecName != null) {
      final index = arguments.indexOf('-codec_name');
      if (index < 0 || arguments[index + 1] != expectedCodecName) {
        throw StateError('Selected codec was not forwarded');
      }
    }
    final watch = Stopwatch()..start();
    final result = await super.execute(
      arguments,
      duration: duration,
      onProgress: onProgress,
    );
    watch.stop();
    if (encoding && candidateDirectory != null) {
      final file = File(arguments.last);
      final exists =
          await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.file;
      final copy = exists
          ? await file.copy(
              p.join(
                candidateDirectory!.path,
                'candidate-${candidates.length + 1}.mp4',
              ),
            )
          : null;
      candidates.add({
        'file': copy == null ? null : p.basename(copy.path),
        'bytes': copy == null ? 0 : await copy.length(),
        'sha256': copy == null ? null : await fileSha256(copy),
        'nativeCode': result.code,
        'videoBitrate': int.parse(arguments[arguments.indexOf('-b:v') + 1]),
      });
    }
    commands.add({
      'encode': encoding,
      if (encoding && arguments.contains('-codec_name'))
        'codecName': arguments[arguments.indexOf('-codec_name') + 1],
      if (encoding && arguments.contains('-ndk_codec'))
        'ndkCodec': arguments[arguments.indexOf('-ndk_codec') + 1],
      if (encoding && arguments.contains('-ndk_async'))
        'ndkAsync': arguments[arguments.indexOf('-ndk_async') + 1],
      if (encoding && arguments.contains('-header_probe'))
        'headerProbe': arguments[arguments.indexOf('-header_probe') + 1],
      'elapsedMicroseconds': watch.elapsedMicroseconds,
      'nativeCode': result.code,
    });
    return result;
  }
}

class PerformanceHarness extends StatefulWidget {
  const PerformanceHarness({super.key});
  @override
  State<PerformanceHarness> createState() => _PerformanceHarnessState();
}

class _PerformanceHarnessState extends State<PerformanceHarness> {
  static const channel = MethodChannel('video_converter/processing_lifecycle');
  late Directory control, evidence;
  late File source;
  late JobController controller;
  late _MeasuredRuntime runtime;
  late Map<String, dynamic> config;
  List<Map<String, dynamic>> codecInventory = [];
  Map<String, dynamic>? selectedCodec;
  String status = 'Preparing performance lab';
  bool ready = false, started = false;
  Timer? profilerWait;
  bool profilerCheckPending = false;
  Future<Map<String, dynamic>> metrics() async => Map<String, dynamic>.from(
    (await channel.invokeMethod<Map>('performanceMetrics'))!,
  );
  Future<void> write(String name, Object value) async {
    final temporary = File(p.join(control.path, '$name.next'));
    await temporary.writeAsString(jsonEncode(value), flush: true);
    await temporary.rename(p.join(control.path, '$name.json'));
  }

  @override
  void initState() {
    super.initState();
    initialize();
  }

  Future<void> initialize() async {
    try {
      control = Directory(
        p.join((await getTemporaryDirectory()).path, 'phase0-performance'),
      );
      config = jsonDecode(
        await File(p.join(control.path, 'config.json')).readAsString(),
      );
      final id = config['case'] as String;
      final fixture = config['fixture'] as String;
      if (!RegExp(r'^[a-z0-9-]{8,80}$').hasMatch(id) ||
          !RegExp(r'^[a-z0-9-]+\.mp4$').hasMatch(fixture) ||
          !['default', 'software', 'android-codec'].contains(config['route'])) {
        throw StateError('Invalid lab configuration');
      }
      if (Platform.isAndroid) {
        codecInventory = (await channel.invokeListMethod<dynamic>(
          'performanceCodecs',
        ))!.map((value) => Map<String, dynamic>.from(value as Map)).toList();
      }
      if (config['route'] == 'android-codec') {
        if (!Platform.isAndroid) throw StateError('Android codec route only');
        selectedCodec = codecInventory.singleWhere(
          (codec) => codec['name'] == config['codecName'],
        );
        if (selectedCodec!['alias'] == true ||
            selectedCodec!['softwareOnly'] ==
                selectedCodec!['hardwareAccelerated']) {
          throw StateError('Unclassified or aliased Android codec');
        }
      }
      evidence = await Directory(
        p.join(
          (await getApplicationSupportDirectory()).path,
          'phase0-performance',
          '$id-$pid-${DateTime.now().microsecondsSinceEpoch}',
        ),
      ).create(recursive: true);
      final staged = File(p.join(control.path, fixture));
      if (await FileSystemEntity.type(staged.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw StateError('Fixture must be a regular file');
      }
      source = await staged.copy(p.join(evidence.path, 'source.mp4'));
      if (await fileSha256(source) != config['sourceSha256']) {
        throw StateError('Fixture hash differs');
      }
      runtime = _MeasuredRuntime();
      runtime.expectedCodecName = selectedCodec?['name'] as String?;
      if (config['captureCandidates'] == true) {
        if (config['targetBytes'] is! int || config['route'] == 'software') {
          throw StateError('Candidate capture requires a supported cap route');
        }
        runtime.candidateDirectory = await Directory(
          p.join(evidence.path, 'candidates'),
        ).create();
      }
      final engine = FfmpegMediaEngine(runtime: runtime);
      await engine.initialize();
      controller = JobController(
        JobStore(evidence),
        engine,
        lifecycle: NativeProcessingLifecycle(),
      );
      await controller.initialize();
      await metrics(); // Require the independent native opt-in before enabling Start.
      await write('ready', {
        'case': id,
        'pid': pid,
        'evidence': evidence.path,
        'codecInventory': codecInventory,
        'selectedCodec': selectedCodec,
      });
      if (config['waitForProfiler'] == true) {
        if (!Platform.isIOS) throw StateError('iOS profiler only');
        if (mounted) setState(() => status = 'Waiting for profiler');
        profilerWait = Timer.periodic(const Duration(milliseconds: 200), (_) {
          checkProfilerPermit();
        });
      } else {
        enableStart();
      }
      if (Platform.isAndroid) {
        await channel.invokeMethod<void>('performanceReady', {'case': id});
      }
    } catch (_) {
      if (mounted) setState(() => status = 'Performance lab setup failed');
      rethrow;
    }
  }

  void enableStart() {
    if (mounted) {
      setState(() {
        ready = true;
        status = 'Performance lab ready';
      });
    }
  }

  Future<void> checkProfilerPermit() async {
    if (profilerCheckPending || ready || !mounted) return;
    profilerCheckPending = true;
    try {
      final permitFile = File(p.join(control.path, 'profiler-go.json'));
      if (await FileSystemEntity.type(permitFile.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return;
      }
      final permit = jsonDecode(await permitFile.readAsString());
      if (permit is! Map ||
          permit['case'] != config['case'] ||
          permit['pid'] != pid ||
          permit['evidence'] != evidence.path) {
        return;
      }
      profilerWait?.cancel();
      enableStart(); // The real UI Start is still required; never auto-run.
    } on FileSystemException {
      // The host may still be copying the private permit.
    } on FormatException {
      // An incomplete copy never enables Start.
    } finally {
      profilerCheckPending = false;
    }
  }

  @override
  void dispose() {
    profilerWait?.cancel();
    super.dispose();
  }

  Future<void> run() async {
    if (!ready || started) return;
    setState(() {
      started = true;
      status = 'Measuring conversion';
    });
    final samples = <Map<String, dynamic>>[];
    runtime.commands.clear();
    Future<void> sample() async => samples.add(await metrics());
    await sample();
    final capacityBefore = await runtime.availableBytes(evidence);
    final stopwatch = Stopwatch()..start();
    var sampling = false;
    Future<void>? pending;
    Object? samplingFailure;
    final timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (sampling) return;
      sampling = true;
      pending = sample()
          .catchError((Object error) {
            samplingFailure = error;
          })
          .whenComplete(() => sampling = false);
    });
    MediaError? error;
    try {
      await controller.createAndRun(
        source,
        JobRequest.video(
          VideoSettings(
            softwareEncoder: config['route'] == 'software',
            androidCodecName: selectedCodec?['name'] as String?,
            targetBytes: config['targetBytes'] as int?,
          ),
        ),
      );
    } on MediaFailure catch (failure) {
      error = failure.code;
    } finally {
      stopwatch.stop();
      timer.cancel();
      await pending;
      await sample();
    }
    final capacityAfter = await runtime.availableBytes(evidence);
    final report = {
      'case': config['case'],
      'pid': pid,
      'route': config['route'],
      'profilerWaitRequired': config['waitForProfiler'] == true,
      'platform': Platform.operatingSystem,
      'selectedCodec': selectedCodec,
      'codecInventory': codecInventory,
      'targetBytes': config['targetBytes'],
      'wallMicroseconds': stopwatch.elapsedMicroseconds,
      'capacityBeforeBytes': capacityBefore,
      'capacityAfterBytes': capacityAfter,
      'sourceSha256': await fileSha256(source),
      'sourceUnchanged': await fileSha256(source) == config['sourceSha256'],
      'error': error?.name,
      'samplingFailed': samplingFailure != null,
      'samples': samples,
      'commands': runtime.commands,
      'candidates': runtime.candidates,
      'candidateObservationIncludedInTiming':
          runtime.candidateDirectory != null,
      'processingPolicy': controller.processingPolicy?.name,
      'jobs': controller.records.map((record) => record.toJson()).toList(),
      'scope': 'Ready source through durable job publication; excludes import, engine initialization and export. Own-process metrics exclude codec daemons. Kernel peaks cover the process lifetime. Android RSS/HWM are not iOS footprint or PSS. Android named codecs use OS classification and strict name dispatch; default dispatch is unconfirmed. iOS ignores allow_sw/require_sw selection. No energy measurement.',
    };
    await File(p.join(evidence.path, 'measurement.json'))
        .writeAsString(jsonEncode(report), flush: true);
    await write('done', {'case': config['case'], 'evidence': evidence.path});
    if (mounted) setState(() => status = 'Performance measurement recorded');
    if (Platform.isAndroid) {
      await channel.invokeMethod<void>('performanceDone', {
        'case': config['case'],
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Release performance lab')),
    body: Column(
      children: [
        Text(status),
        ElevatedButton(
          onPressed: ready && !started ? run : null,
          child: const Text('Start performance conversion'),
        ),
      ],
    ),
  );
}
