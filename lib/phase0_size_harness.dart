// Debug-only native size qualification. No fabricated byte counts or errors.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'media/ffmpeg_media_engine.dart';
import 'media/ffmpeg_runtime.dart';
import 'media/media_engine.dart';
import 'media/result_artifact.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kDebugMode) throw StateError('Size qualification requires Debug');
  runApp(const MaterialApp(home: SizeHarness()));
}

/// Observe actual candidates before the engine can discard an over-cap file.
/// Forward every argument/result/capacity query without modifying them.
class ObservedSizeRuntime extends FfmpegRuntime {
  ObservedSizeRuntime(this.evidence);
  Directory evidence;
  final candidates = <Map<String, Object?>>[];
  final capacityAfterEncodes = <int>[];
  String? inputPath;
  MediaInfo? inputInfo;
  @override
  Future<MediaInfo> probe(String path) async {
    final info = await super.probe(path);
    if (path == inputPath) inputInfo = info;
    return info;
  }

  @override
  Future<int> availableBytes(Directory directory) async {
    final actual = await super.availableBytes(directory);
    capacityAfterEncodes.add(candidates.length);
    return actual;
  }

  @override
  Future<NativeCommandResult> execute(
    List<String> arguments, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    final result = await super.execute(
      arguments,
      duration: duration,
      onProgress: onProgress,
    );
    final encoding =
        arguments.contains('h264_mediacodec') ||
        arguments.contains('h264_videotoolbox');
    if (encoding && arguments.last.endsWith('.mp4')) {
      final file = File(arguments.last);
      final index = candidates.length + 1;
      final copy = File(p.join(evidence.path, 'candidate-$index.mp4'));
      final exists = await file.exists();
      if (exists) await file.copy(copy.path);
      candidates.add({
        'attempt': index,
        'nativeCode': result.code,
        'videoBitrate': int.parse(arguments[arguments.indexOf('-b:v') + 1]),
        'bytes': exists ? await copy.length() : 0,
        'sha256': exists ? await fileSha256(copy) : null,
      });
    }
    return result;
  }
}

class SizeHarness extends StatefulWidget {
  const SizeHarness({super.key});
  @override
  State<SizeHarness> createState() => _SizeHarnessState();
}

class _SizeHarnessState extends State<SizeHarness> {
  late Directory control, evidence;
  late ObservedSizeRuntime runtime;
  late FfmpegMediaEngine engine;
  late String runId;
  Timer? timer;
  bool busy = false;
  int seen = 0;
  String status = 'Preparing size qualification';
  File cache(String name) => File(p.join(control.path, name));
  Future<void> write(String name, Object value) async {
    final next = cache('$name.next');
    await next.writeAsString(jsonEncode(value), flush: true);
    await next.rename(cache('$name.json').path);
  }

  @override
  void initState() {
    super.initState();
    initialize();
  }

  Future<void> initialize() async {
    control = await Directory(
      p.join((await getTemporaryDirectory()).path, 'phase0-size-harness'),
    ).create(recursive: true);
    runId = '${DateTime.now().microsecondsSinceEpoch}-$pid';
    evidence = await Directory(
      p.join(
        (await getApplicationSupportDirectory()).path,
        'phase0-size-evidence',
        runId,
      ),
    ).create(recursive: true);
    runtime = ObservedSizeRuntime(evidence);
    engine = FfmpegMediaEngine(runtime: runtime);
    await engine.initialize();
    await write('bootstrap', {
      'run': runId,
      'pid': pid,
      'control': control.path,
      'evidence': evidence.path,
    });
    if (mounted) setState(() => status = 'Native size lab ready');
    timer = Timer.periodic(const Duration(milliseconds: 100), (_) => poll());
  }

  Future<void> poll() async {
    if (busy || !await cache('command.json').exists()) return;
    Map<String, dynamic> command;
    try {
      command = jsonDecode(
        await cache('command.json').readAsString(),
      ) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (command['run'] != runId ||
        command['sequence'] is! int ||
        command['sequence'] <= seen) {
      return;
    }
    busy = true;
    seen = command['sequence'] as int;
    try {
      final cap = command['cap'] as int;
      final name = command['fixture'] as String;
      if (cap <= 0 ||
          cap > 10000000 ||
          !RegExp(r'^[a-z0-9-]+\.(mp4|mov)$').hasMatch(name)) {
        throw StateError('Invalid size lab request');
      }
      final source = cache(name);
      if (await FileSystemEntity.type(source.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw StateError('Source must be a regular controlled fixture');
      }
      final before = await fileSha256(source);
      final caseRoot = await Directory(p.join(evidence.path, 'case-$seen'))
          .create();
      runtime.evidence = caseRoot;
      runtime.candidates.clear();
      runtime.capacityAfterEncodes.clear();
      runtime.inputPath = source.path;
      runtime.inputInfo = null;
      ConversionResult? result;
      MediaError? failure;
      try {
        result = await engine.convertVideo(
          input: source,
          outputDirectory: Directory(p.join(caseRoot.path, 'results')),
          settings: VideoSettings(targetBytes: cap),
        );
      } on MediaFailure catch (error) {
        failure = error.code;
      }
      final unchanged = await fileSha256(source) == before;
      final pending = await caseRoot
          .list(recursive: true, followLinks: false)
          .any(
            (entity) =>
                entity is Directory &&
                p.basename(entity.path).startsWith('pending-'),
          );
      final receipts = await caseRoot
          .list(recursive: true, followLinks: false)
          .where(
            (entity) =>
                entity is File && p.basename(entity.path) == 'artifact.json',
          )
          .length;
      final value = {
        'run': runId,
        'sequence': seen,
        'fixture': name,
        'cap': cap,
        'sourceSha256': before,
        'sourceDurationUs': runtime.inputInfo?.duration.inMicroseconds,
        'sourceHasAudio': runtime.inputInfo?.hasAudio,
        'sourceWidth': runtime.inputInfo?.video?.width,
        'sourceHeight': runtime.inputInfo?.video?.height,
        'sourceUnchanged': unchanged,
        'candidates': runtime.candidates,
        'capacityAfterEncodes': runtime.capacityAfterEncodes,
        'publishedReceipts': receipts,
        'error': failure?.name,
        'pendingRemaining': pending,
        'resultBytes': result?.bytes,
        'result': result == null
            ? null
            : p.relative(result.file.path, from: evidence.path),
        'resultSha256': result == null ? null : await fileSha256(result.file),
        'passedInvariants':
            unchanged &&
            !pending &&
            runtime.candidates.length <= 2 &&
            (result == null
                ? receipts == 0
                : receipts == 1 && result.bytes <= cap),
      };
      await write('outcome', value);
      await File(p.join(caseRoot.path, 'outcome.json'))
          .writeAsString(jsonEncode(value), flush: true);
      if (mounted) setState(() => status = 'Size case $seen finished');
    } catch (error, stack) {
      await write('outcome', {
        'run': runId,
        'sequence': seen,
        'harnessFailure': error.toString(),
      });
      await cache('failure.txt').writeAsString('$error\n$stack', flush: true);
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
    appBar: AppBar(title: const Text('Native size qualification')),
    body: Padding(padding: const EdgeInsets.all(24), child: Text(status)),
  );
}
