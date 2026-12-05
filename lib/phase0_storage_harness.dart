// Synthetic bounded-volume qualification. Never the product entry point.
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

import 'inputs/input_platform.dart';
import 'inputs/input_store.dart';
import 'platform/media_platform.dart';
import 'jobs/job_controller.dart';
import 'jobs/job_record.dart';
import 'jobs/job_store.dart';
import 'media/ffmpeg_media_engine.dart';
import 'media/ffmpeg_runtime.dart';
import 'media/media_engine.dart';
import 'media/result_artifact.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kDebugMode) throw StateError('Storage qualification requires Debug');
  runApp(const MaterialApp(home: StorageFaultHarness()));
}

/// All native work/capacity values are real. A timing barrier can delay one
/// capacity query so a competing writer reaches ENOSPC before monitoring does.
class _ObservedRuntime extends FfmpegRuntime {
  _ObservedRuntime(this.control);
  final Directory control;
  bool hold = false, executing = false, canceled = false;
  bool nativeEnospc = false;
  int? nativeCode;
  int commandCount = 0;
  void mark(String name, Object value) =>
      File(p.join(control.path, '$name.json'))
          .writeAsStringSync(jsonEncode(value), flush: true);
  @override
  Future<int> availableBytes(Directory directory) async {
    if (hold && executing) {
      hold = false;
      mark('held', {'held': true});
      final release = File(p.join(control.path, 'release'));
      final deadline = DateTime.now().add(const Duration(seconds: 45));
      while (!await release.exists()) {
        if (DateTime.now().isAfter(deadline)) {
          throw const MediaFailure(MediaError.storageUnavailable);
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    }
    return super.availableBytes(directory);
  }

  @override
  Future<NativeCommandResult> execute(
    List<String> arguments, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    commandCount++;
    final encode = arguments.last.endsWith('.mp4');
    if (encode) executing = true;
    try {
      final result = await super.execute(
        arguments,
        duration: duration,
        onProgress: onProgress,
      );
      if (encode) {
        nativeEnospc =
            result.code != 0 &&
            result.output.contains('No space left on device');
        if (nativeEnospc) {
          await File(p.join(control.path, 'native-error.txt'))
              .writeAsString(result.output, flush: true);
        }
      }
      return result;
    } finally {
      if (encode) {
        final session = await FFmpegKitConfig.getLastSession();
        nativeCode = (await session?.getReturnCode())?.getValue();
        executing = false;
        mark('native-complete', {'code': nativeCode, 'enospc': nativeEnospc});
      }
    }
  }

  @override
  Future<void> cancel() async {
    canceled = true;
    await super.cancel();
  }

  void reset() {
    hold = false;
    executing = false;
    canceled = false;
    nativeEnospc = false;
    nativeCode = null;
  }
}

/// Hold only the job metadata write after the real engine has atomically
/// committed and validated its result. Never fabricate a result or receipt.
class _CrashJobStore extends JobStore {
  _CrashJobStore(super.root);
  Future<void> Function(JobRecord)? beforeCompletedSave;
  @override
  Future<void> save(JobRecord record) async {
    if (record.state == JobState.completed) {
      await beforeCompletedSave?.call(record);
    }
    await super.save(record);
  }
}

class _CopyResultPlatform extends MethodResultPlatform {
  _CopyResultPlatform(this.before);
  final Future<void> Function(String) before;
  int chooseCalls = 0, writeCalls = 0, checkCalls = 0;
  int get calls => chooseCalls + writeCalls + checkCalls;
  @override
  Future<SavedCopy> writeCopy({
    required File source,
    required String destination,
    required String attempt,
    required int bytes,
    required String sha256,
    void Function(int, int)? onProgress,
  }) {
    writeCalls++;
    return super.writeCopy(
      source: source,
      destination: destination,
      attempt: attempt,
      bytes: bytes,
      sha256: sha256,
      onProgress: onProgress,
    );
  }

  @override
  Future<SaveCheck> checkSave({
    required File source,
    required String attempt,
    required int bytes,
    required String sha256,
  }) {
    checkCalls++;
    return super.checkSave(
      source: source,
      attempt: attempt,
      bytes: bytes,
      sha256: sha256,
    );
  }

  @override
  Future<String?> chooseSave({
    SaveTarget target = SaveTarget.files,
    bool rememberFolder = false,
    bool useRememberedFolder = true,
    required File source,
    required String name,
    required String mime,
    required String attempt,
    required int bytes,
    required String sha256,
  }) async {
    chooseCalls++;
    await before(attempt);
    return super.chooseSave(
      rememberFolder: rememberFolder,
      useRememberedFolder: useRememberedFolder,
      target: target,
      source: source,
      name: name,
      mime: mime,
      attempt: attempt,
      bytes: bytes,
      sha256: sha256,
    );
  }
}

class StorageFaultHarness extends StatefulWidget {
  const StorageFaultHarness({super.key});
  @override
  State<StorageFaultHarness> createState() => _StorageFaultHarnessState();
}

class _StorageFaultHarnessState extends State<StorageFaultHarness> {
  late Directory support, control;
  late JobStore store;
  late JobController jobs;
  late _ObservedRuntime runtime;
  late FfmpegMediaEngine engine;
  late String runId;
  static const ioMethods = MethodChannel('video_converter/media_platform');
  File? shortSource, longSource;
  bool copyMode = false, armExport = false;
  final stagedIds = <String>{};
  final extraProtected = <String>{};
  String? copyOperation;
  String? crashAttempt, crashPhase;
  String? crashJob, crashJobMode;
  String? crashExportPhase;
  late _CopyResultPlatform resultPlatform;
  Future<void> checkpointCrash() async {
    await write('crash-plan', {
      'schemaVersion': 1,
      'baseline': baseline!.id,
      'short': store.relative(shortSource!.path),
      'long': store.relative(longSource!.path),
      'completed': completed,
      'staged': stagedIds.toList(),
      'extraProtected': extraProtected.toList(),
      'protected': protected,
      'attempt': crashAttempt,
      'phase': crashPhase,
      'job': crashJob,
      'jobMode': crashJobMode,
      'exportPhase': crashExportPhase,
    });
  }

  Future<void> restoreCrash() async {
    final marker = jsonDecode(
      await File(p.join(support.path, '.phase0-bounded-volume.json'))
          .readAsString(),
    ) as Map;
    require(
      marker['run'] == runId && marker['maximumBytes'] == 64 * 1024 * 1024,
      'Missing current bounded mount marker',
    );
    final plan =
        jsonDecode(await cache('crash-plan.json').readAsString()) as Map;
    require(
      plan['schemaVersion'] == 1 &&
          plan['short'] == 'inputs/storage-source.mp4' &&
          plan['long'] == 'inputs/storage-long.mp4',
      'Invalid crash checkpoint',
    );
    copyMode = true;
    baseline = await store.load(plan['baseline'] as String);
    require(
      baseline!.state == JobState.completed && baseline!.runCount == 1,
      'Committed baseline lost',
    );
    shortSource = store.file(plan['short'] as String);
    longSource = store.file(plan['long'] as String);
    completed = plan['completed'] as int;
    stagedIds.addAll((plan['staged'] as List).cast<String>());
    extraProtected.addAll((plan['extraProtected'] as List).cast<String>());
    protected = (plan['protected'] as Map).cast<String, String>();
    crashAttempt = plan['attempt'] as String?;
    crashPhase = plan['phase'] as String?;
    crashJob = plan['job'] as String?;
    crashJobMode = plan['jobMode'] as String?;
    crashExportPhase = plan['exportPhase'] as String?;
    initialized = true;
    final current = await fingerprints();
    require(
      mapEquals(current, protected),
      'Checkpoint references changed private bytes',
    );
  }

  Completer<void>? pickerReady;
  Future<void> preparePicker(String text) async {
    final ready = Completer<void>();
    pickerReady = ready;
    show(text);
    await ready.future.timeout(const Duration(seconds: 45));
    pickerReady = null;
  }

  void show(String text) {
    if (mounted) setState(() => status = text);
  }

  Future<void> beforeSave(String attempt) async {
    if (crashExportPhase != null) {
      crashAttempt = attempt;
      await checkpointCrash();
      await write('export-plan', {
        'run': runId,
        'pid': pid,
        'attempt': attempt,
        'phase': crashExportPhase,
        'job': baseline!.id,
      });
      await ioMethods.invokeMethod<void>('configureExportTest', {
        'phase': crashExportPhase,
      });
      if (Platform.isIOS) {
        await preparePicker('Choose export crash: $crashExportPhase');
      }
      return;
    }
    await write('io-plan', {
      'kind': 'export',
      'attempt': attempt,
      'operation': copyOperation,
    });
    if (armExport || Platform.isIOS) {
      await ioMethods.invokeMethod<void>('configureStorageIoTest', {
        'kind': 'export',
        'attempt': attempt,
        'pause': armExport,
        'boundedDestination': Platform.isIOS,
      });
    }
    await preparePicker('Choose storage destination: $copyOperation');
  }

  JobRecord? baseline;
  Map<String, String> protected = {};
  bool busy = false, initialized = false;
  int seen = 0, completed = 0;
  Timer? timer;
  String status = 'Preparing bounded storage qualification';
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
    support = await getApplicationSupportDirectory();
    control = await Directory(
      p.join((await getTemporaryDirectory()).path, 'phase0-storage-harness'),
    ).create(recursive: true);
    runId =
        '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32).toRadixString(16)}';
    runtime = _ObservedRuntime(control);
    engine = FfmpegMediaEngine(runtime: runtime);
    store = _CrashJobStore(support);
    resultPlatform = _CopyResultPlatform(beforeSave);
    jobs = JobController(store, engine, platform: resultPlatform);
    if (Platform.isIOS) {
      final documents = await getApplicationDocumentsDirectory();
      final fixture = File(
        p.join(documents.path, 'Phase0 Storage Copy Fixture.mp4'),
      );
      final bytes = await rootBundle.load('assets/fixtures/uhd.mp4');
      final expected = bytes.buffer.asUint8List(
        bytes.offsetInBytes,
        bytes.lengthInBytes,
      );
      if (await fixture.exists()) {
        require(
          listEquals(await fixture.readAsBytes(), expected),
          'Unexpected storage fixture',
        );
      } else {
        await fixture.writeAsBytes(expected, flush: true);
      }
      await Directory(p.join(documents.path, 'Exports'))
          .create(recursive: true);
    }
    await write('bootstrap', {
      'run': runId,
      'pid': pid,
      'support': support.path,
      'control': control.path,
      'readyForMount': true,
    });
    if (mounted) setState(() => status = 'Ready for bounded volume');
    timer = Timer.periodic(const Duration(milliseconds: 100), (_) => poll());
  }

  Future<void> poll() async {
    if (busy) return;
    final command = cache('command.json');
    if (!await command.exists()) return;
    Map<String, dynamic> value;
    try {
      value = jsonDecode(await command.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (value['run'] != runId ||
        value['sequence'] is! int ||
        value['sequence'] <= seen) {
      return;
    }
    busy = true;
    seen = value['sequence'] as int;
    final operation = value['operation'] as String;
    if (mounted) setState(() => status = 'Running $operation');
    try {
      final outcome = await execute(operation);
      await write('outcome', {
        'run': runId,
        'sequence': seen,
        'operation': operation,
        'passed': true,
        ...outcome,
      });
      if (mounted && operation != 'ui-finish') {
        setState(() => status = 'Passed $operation');
      }
    } catch (error, stack) {
      await write('outcome', {
        'run': runId,
        'sequence': seen,
        'operation': operation,
        'passed': false,
        'failure': error.toString(),
      });
      await cache('failure.txt').writeAsString('$error\n$stack', flush: true);
      if (mounted) setState(() => status = 'Failed $operation');
    } finally {
      busy = false;
    }
  }

  void require(bool condition, String reason) {
    if (!condition) throw StateError(reason);
  }

  Future<Map<String, String>> fingerprints() async {
    final result = <String, String>{};
    if (shortSource != null) {
      result[store.relative(shortSource!.path)] = await fileSha256(
        shortSource!,
      );
    }
    if (longSource != null) {
      result[store.relative(longSource!.path)] = await fileSha256(longSource!);
    }
    if (baseline != null) {
      final artifact = await store.artifact(baseline!);
      require(artifact != null, 'Baseline result lost');
      result[store.relative(artifact!.result.file.path)] = await fileSha256(
        artifact.result.file,
      );
      if (!copyMode) {
        result['jobs/${baseline!.id}.json'] = await fileSha256(
          File(p.join(support.path, 'jobs', '${baseline!.id}.json')),
        );
      }
    }
    final journal = File(
      p.join(support.path, 'export-journal', 'storage-retained-attempt.json'),
    );
    if (await journal.exists()) {
      result[store.relative(journal.path)] = await fileSha256(journal);
    }
    for (final path in extraProtected) {
      result[path] = await fileSha256(store.file(path));
    }
    return result;
  }

  Future<void> preserved() async {
    final current = await fingerprints();
    require(
      mapEquals(current, protected),
      'Earlier source/result/journal changed',
    );
    require(
      jobs.records.where((j) => j.state == JobState.completed).length ==
          completed,
      'Invented completion',
    );
    await for (final entity in Directory(
      p.join(support.path, 'results'),
    ).list(recursive: true, followLinks: false)) {
      require(
        !(entity is Directory &&
            p.basename(entity.path).startsWith('pending-')),
        'Pending result remains',
      );
    }
  }

  Future<Map<String, Object?>> execute(String operation) async {
    if (operation == 'baseline' || operation == 'baseline-copy') {
      copyMode = operation == 'baseline-copy';
      final marker = jsonDecode(
        await File(p.join(support.path, '.phase0-bounded-volume.json'))
            .readAsString(),
      ) as Map;
      require(
        marker['run'] == runId && marker['maximumBytes'] == 64 * 1024 * 1024,
        'Missing owned bounded-volume marker',
      );
      final capacity = await runtime.availableBytes(support);
      require(
        capacity > 32 * 1024 * 1024 && capacity <= 64 * 1024 * 1024,
        'App does not see the bounded filesystem',
      );
      final fixture = await rootBundle.load('assets/fixtures/landscape.mp4');
      shortSource = await File(
        p.join(support.path, 'inputs', 'storage-source.mp4'),
      ).create(recursive: true);
      await shortSource!.writeAsBytes(
        fixture.buffer.asUint8List(
          fixture.offsetInBytes,
          fixture.lengthInBytes,
        ),
        flush: true,
      );
      longSource = await cache('pressure-120s.mp4')
          .copy(p.join(support.path, 'inputs', 'storage-long.mp4'));
      final media = await engine.probe(longSource!.path);
      require(
        media.duration > const Duration(seconds: 115),
        'Pressure fixture too short',
      );
      await jobs.initialize();
      await jobs.createAndRun(
        copyMode ? longSource! : shortSource!,
        JobRequest.video(
          copyMode
              ? const VideoSettings(videoBitrate: 64000, audioBitrate: 32000)
              : const VideoSettings(),
        ),
      );
      baseline = jobs.records.single;
      if (copyMode) {
        require(
          baseline!.resultBytes! > 512 * 1024,
          'Copy result too small for a partial-write test',
        );
        extraProtected.add(
          p.join(p.dirname(baseline!.resultPath!), 'artifact.json'),
        );
      }
      completed = 1;
      final journal = await File(
        p.join(support.path, 'export-journal', 'storage-retained-attempt.json'),
      ).create(recursive: true);
      await journal.writeAsString(
        jsonEncode({
          'schemaVersion': 1,
          'phase': 'prepared',
          'attempt': 'storage-retained-attempt',
          'source': baseline!.resultPath,
          'bytes': baseline!.resultBytes,
          'sha256': baseline!.resultSha256,
        }),
        flush: true,
      );
      protected = await fingerprints();
      initialized = true;
      await write('protected', protected);
      return {
        'boundedVolumeSeenByApp': true,
        'protectedFiles': protected.length,
        'baselineResult': baseline!.resultPath,
        'baselineBytes': baseline!.resultBytes,
        'baselineSha256': baseline!.resultSha256,
      };
    }
    if (operation == 'restore-crash') {
      await restoreCrash();
      return {'restoredFromActualPrivateRecords': true, 'pid': pid};
    }
    require(initialized, 'Baseline required');
    if (operation.startsWith('export-crash-')) {
      require(copyMode, 'Copy-sized baseline required');
      crashExportPhase = operation.substring('export-crash-'.length);
      require(
        [
          'selected',
          'writing',
          'copied',
          'verified',
        ].contains(crashExportPhase),
        'Unknown export boundary',
      );
      await jobs.saveResult(baseline!.id);
      throw StateError('Host missed native export termination boundary');
    }
    if (operation == 'recover-export-crash') {
      require(
        crashAttempt != null && crashExportPhase != null,
        'No export checkpoint',
      );
      final calls = resultPlatform.calls;
      await jobs.initialize();
      final recovered = jobs.records.singleWhere((j) => j.id == baseline!.id);
      require(
        recovered.state == JobState.completed &&
            recovered.runCount == 1 &&
            recovered.exportState == ExportState.interrupted &&
            !recovered.exportVerified &&
            recovered.exportAttemptId == crashAttempt,
        'Incorrect export recovery',
      );
      require(
        resultPlatform.calls == calls &&
            runtime.commandCount == 0 &&
            !jobs.isRunning,
        'Startup replayed media or provider work',
      );
      await preserved();
      final durable = await store.load(recovered.id);
      final deferred = durable.exportState != recovered.exportState;
      require(
        !deferred || store.warnings.isNotEmpty,
        'Deferred recovery lost warning',
      );
      return {
        'recordPhase': recovered.exportState.name,
        'durablePhase': durable.exportState.name,
        'metadataDeferred': deferred,
        'warnings': store.warnings.length,
        'runCount': recovered.runCount,
        'providerCallsDuringRecovery': resultPlatform.calls - calls,
        'nativeCommandsDuringRecovery': runtime.commandCount,
        'preserved': true,
      };
    }
    if (operation == 'check-export-crash') {
      require(crashAttempt != null, 'No export checkpoint');
      final before = resultPlatform.checkCalls;
      SaveCheckStatus? outcome;
      Object? failure;
      try {
        outcome = await jobs.checkSavedCopy(baseline!.id);
      } catch (error) {
        failure = error;
      }
      final current = jobs.records.singleWhere((j) => j.id == baseline!.id);
      require(
        current.state == JobState.completed &&
            current.runCount == 1 &&
            current.exportAttemptId == crashAttempt &&
            resultPlatform.chooseCalls == 0 &&
            resultPlatform.writeCalls == 0 &&
            resultPlatform.checkCalls == before + 1,
        'Check replayed save or changed conversion',
      );
      await preserved();
      final artifact = await store.artifact(current);
      require(artifact != null, 'Check lost committed receipt');
      return {
        'checkStatus': outcome?.name,
        'checkFailed': failure != null,
        'recordPhase': current.exportState.name,
        'verified': current.exportVerified,
        'durablePhase': (await store.load(current.id)).exportState.name,
        'checkCalls': resultPlatform.checkCalls,
        'chooseCalls': resultPlatform.chooseCalls,
        'writeCalls': resultPlatform.writeCalls,
        'preserved': true,
      };
    }
    if (operation.startsWith('job-crash-')) {
      crashJobMode = operation.substring('job-crash-'.length);
      require(
        ['encode', 'published'].contains(crashJobMode),
        'Unknown job boundary',
      );
      final job = await store.create(
        longSource!,
        const JobRequest.video(
          VideoSettings(videoBitrate: 64000, audioBitrate: 32000),
        ),
      );
      crashJob = job.id;
      await jobs.initialize();
      await checkpointCrash();
      await write('job-plan', {
        'run': runId,
        'pid': pid,
        'job': job.id,
        'mode': crashJobMode,
      });
      var marked = false;
      void progress() {
        if (marked || jobs.progress <= 0 || !runtime.executing) return;
        marked = true;
        runtime.mark('job-live', {
          'run': runId,
          'pid': pid,
          'job': job.id,
          'nativeProgress': true,
        });
      }

      jobs.addListener(progress);
      if (crashJobMode == 'published') {
        (store as _CrashJobStore).beforeCompletedSave = (record) async {
          if (record.id != job.id) return;
          final artifact = await store.artifact(record);
          require(
            artifact != null,
            'No real committed result at metadata boundary',
          );
          extraProtected.addAll([
            store.relative(artifact!.result.file.path),
            store.relative(
              p.join(
                artifact.result.file.parent.path,
                ResultArtifact.receiptName,
              ),
            ),
          ]);
          protected = await fingerprints();
          await write('protected', protected);
          await checkpointCrash();
          await write('job-gate', {
            'run': runId,
            'pid': pid,
            'job': job.id,
            'committedResultVerified': true,
          });
          await Completer<void>().future.timeout(const Duration(seconds: 45));
        };
      }
      try {
        await jobs.run(job.id);
      } finally {
        jobs.removeListener(progress);
      }
      throw StateError('Host missed actual job termination boundary');
    }
    if (operation == 'recover-job-crash') {
      require(crashJob != null, 'No job checkpoint');
      await jobs.initialize();
      final recovered = jobs.records.singleWhere((j) => j.id == crashJob);
      final published = crashJobMode == 'published';
      require(
        recovered.state ==
            (published ? JobState.completed : JobState.interrupted),
        'Incorrect job recovery',
      );
      require(recovered.runCount == 1, 'Recovery restarted conversion');
      require(
        runtime.commandCount == 0 && !jobs.isRunning,
        'Recovery executed native media work',
      );
      completed = published ? 2 : 1;
      await preserved();
      final durable = await store.load(recovered.id);
      final deferred = durable.state != recovered.state;
      require(
        !deferred || store.warnings.isNotEmpty,
        'Deferred repair lost its warning',
      );
      return {
        'recordPhase': recovered.state.name,
        'durablePhase': durable.state.name,
        'metadataDeferred': deferred,
        'warnings': store.warnings.length,
        'runCount': recovered.runCount,
        'completedResults': completed,
        'noAutomaticNativeCommands': true,
        'pendingResults': 0,
        if (published) 'result': recovered.resultPath,
        if (published) 'sha256': recovered.resultSha256,
      };
    }
    if (operation == 'retry-job-crash') {
      require(
        crashJobMode == 'encode' && crashJob != null,
        'Only interrupted work can restart',
      );
      final result = await jobs.run(crashJob!);
      final current = jobs.records.singleWhere((j) => j.id == crashJob);
      require(
        current.state == JobState.completed && current.runCount == 2,
        'Explicit restart failed',
      );
      completed++;
      await preserved();
      return {
        'sameRequestRestarted': true,
        'runCount': current.runCount,
        'result': store.relative(result.file.path),
        'sha256': await fileSha256(result.file),
      };
    }
    if (operation == 'convert-retained-crash') {
      final retained = await InputStore(support).read(stagedIds.single);
      final result = await jobs.createAndRun(
        retained.file,
        const JobRequest.video(VideoSettings()),
      );
      completed++;
      await preserved();
      return {
        'explicitRetainedInputConversion': true,
        'completedResults': completed,
        'result': store.relative(result.file.path),
        'sha256': await fileSha256(result.file),
      };
    }
    if (operation == 'checkpoint-crash') {
      await preserved();
      extraProtected.add('jobs/${baseline!.id}.json');
      protected = await fingerprints();
      await write('protected', protected);
      await checkpointCrash();
      return {'checkpointed': true};
    }
    if (operation == 'recover-crash') {
      require(crashAttempt != null, 'No interrupted acquisition');
      await jobs.initialize();
      final recovered = await MethodInputPlatform().recover();
      require(
        setEquals(recovered.attempts.toSet(), stagedIds),
        'Verified earlier input disappeared during recovery',
      );
      await preserved();
      final id = InputStore.identifier(crashAttempt!);
      require(
        !await Directory(p.join(support.path, 'inputs', 'import-$id')).exists(),
        'Unfinished input was committed',
      );
      final pending = Directory(
        p.join(support.path, 'inputs', 'pending-import-$id'),
      );
      require(
        !await pending.exists(),
        'Owned interrupted input directory remains',
      );
      final record = jsonDecode(
        await File(p.join(support.path, 'input-attempts', '$id.json'))
            .readAsString(),
      ) as Map;
      final phase = record['phase'];
      final deferred = phase != 'interrupted';
      require(
        !deferred ||
            (['choosing', 'copying'].contains(phase) &&
                recovered.retainedWarnings > 0),
        'Recovery lost its metadata warning',
      );
      final capacity = await runtime.availableBytes(support);
      return {
        'completedResults': completed,
        'nativeImportsCommitted': stagedIds.length,
        'pendingRemoved': true,
        'metadataDeferred': deferred,
        'recordPhase': phase,
        'belowAdmissionFloor': capacity < 16 * 1024 * 1024,
        'warnings': recovered.retainedWarnings,
        'preserved': true,
      };
    }
    if (operation.startsWith('input-crash-')) {
      require(copyMode, 'Crash matrix requires a baseline');
      crashPhase = operation.substring('input-crash-'.length);
      require(
        ['picker', 'copy'].contains(crashPhase),
        'Unknown crash boundary',
      );
      crashAttempt = 'storage-crash-${DateTime.now().microsecondsSinceEpoch}';
      await checkpointCrash();
      await write('io-plan', {
        'kind': 'input',
        'attempt': crashAttempt,
        'operation': operation,
        'run': runId,
      });
      if (crashPhase == 'picker') {
        await const MethodChannel('video_converter/input_platform')
            .invokeMethod<void>('configureInputTest', {'phase': 'picker'});
      } else {
        await ioMethods.invokeMethod<void>('configureStorageIoTest', {
          'kind': 'input',
          'attempt': crashAttempt,
        });
      }
      await preparePicker('Choose storage input: $operation');
      await MethodInputPlatform().acquire(
        attempt: crashAttempt!,
        kind: InputKind.files,
        onProgress: (_) {},
      );
      throw StateError('Host missed the live native termination boundary');
    }
    if (operation == 'recover') {
      await jobs.initialize();
      final recovered = await MethodInputPlatform().recover();
      require(
        setEquals(recovered.attempts.toSet(), stagedIds),
        'Unexpected staged imports',
      );
      await preserved();
      for (final directory in ['jobs', 'input-attempts']) {
        final folder = Directory(p.join(support.path, directory));
        if (await folder.exists()) {
          await for (final entry in folder.list(followLinks: false)) {
            require(
              !p.basename(entry.path).endsWith('.json.tmp'),
              'Unpublished metadata remains after recovery',
            );
          }
        }
      }
      return {
        'completedResults': completed,
        'nativeImportsCommitted': stagedIds.length,
        'preserved': true,
      };
    }
    if (operation == 'ui-finish') {
      require(copyMode, 'Copy matrix required');
      show('Storage copy UI complete');
      // The host has collected all bounded-volume bytes before asking the UI
      // runner to finish. Android instrumentation may then stop its app.
      await Future<void>.delayed(const Duration(seconds: 1));
      return {'finished': true};
    }
    if (operation.startsWith('input-copy-')) {
      require(copyMode, 'Copy matrix required');
      final attempt = 'storage-copy-${DateTime.now().microsecondsSinceEpoch}';
      await write('io-plan', {
        'kind': 'input',
        'attempt': attempt,
        'operation': operation,
      });
      if (operation == 'input-copy-full') {
        await ioMethods.invokeMethod<void>('configureStorageIoTest', {
          'kind': 'input',
          'attempt': attempt,
        });
      }
      await preparePicker('Choose storage input: $operation');
      Object? failure;
      var acquired = false;
      try {
        acquired = await MethodInputPlatform().acquire(
          attempt: attempt,
          kind: InputKind.files,
          onProgress: (_) {},
        );
      } catch (error) {
        failure = error;
      }
      if (operation == 'input-copy-full') {
        require(
          failure is InputFailure &&
              failure.code == InputError.insufficientStorage &&
              !acquired,
          'Expected native input copy storage error',
        );
        require(
          !await Directory(
            p.join(support.path, 'inputs', 'pending-import-$attempt'),
          ).exists(),
          'Partial private copy retained',
        );
        require(
          !await Directory(p.join(support.path, 'inputs', 'import-$attempt'))
              .exists(),
          'Failed input was committed',
        );
      } else {
        require(
          failure == null && acquired,
          'Native input copy failed: $failure',
        );
        final input = await InputStore(support).read(attempt);
        final data = await rootBundle.load('assets/fixtures/uhd.mp4');
        require(
          listEquals(
            await input.file.readAsBytes(),
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          ),
          'Imported bytes differ',
        );
        await preserved();
        stagedIds.add(attempt);
        extraProtected.addAll([
          store.relative(input.file.path),
          'inputs/import-$attempt/input.json',
        ]);
        protected = await fingerprints();
        await write('protected', protected);
      }
      await preserved();
      return {
        'attempt': attempt,
        'nativeImportsCommitted': stagedIds.length,
        'preserved': true,
        'failedCopyWasCommitted': false,
      };
    }
    if (operation.startsWith('export-copy-')) {
      require(copyMode, 'Copy matrix required');
      copyOperation = operation;
      armExport = operation == 'export-copy-full';
      Object? failure;
      FileActionOutcome? outcome;
      try {
        outcome = await jobs.saveResult(baseline!.id);
      } catch (error) {
        failure = error;
      }
      armExport = false;
      final current = jobs.records.singleWhere((j) => j.id == baseline!.id);
      require(
        current.state == JobState.completed &&
            current.runCount == 1 &&
            current.sourceSha256 == baseline!.sourceSha256 &&
            current.resultSha256 == baseline!.resultSha256,
        'Export altered completed conversion',
      );
      if (operation == 'export-copy-full') {
        require(
          failure is FileActionFailure &&
              failure.code == FileActionError.insufficientStorage,
          'Expected native export copy ENOSPC: $failure',
        );
        require(
          current.exportState == ExportState.failed &&
              !current.exportVerified &&
              !current.exportCleanupPending,
          'Failed export falsely saved or fresh-copy cleanup failed',
        );
      } else {
        require(
          failure == null &&
              outcome == FileActionOutcome.saved &&
              current.exportVerified,
          'Native export was not verified',
        );
        await preserved();
        extraProtected.add('export-journal/${current.exportAttemptId}.json');
        protected = await fingerprints();
        await write('protected', protected);
      }
      await preserved();
      return {
        'attempt': current.exportAttemptId,
        'verified': current.exportVerified,
        'cleanupPending': current.exportCleanupPending,
        'preserved': true,
      };
    }
    if (operation == 'check-failed-export') {
      var unavailable = false;
      try {
        await jobs.checkSavedCopy(baseline!.id);
      } on FileActionFailure catch (error) {
        unavailable = error.code == FileActionError.destinationUnavailable;
      }
      require(
        unavailable && !jobs.records.single.exportVerified,
        'Read-only check invented a saved copy',
      );
      await preserved();
      return {'missingCopyRemainedUncertain': true, 'preserved': true};
    }
    if (operation == 'retry') {
      runtime.reset();
      final failed = jobs.records.firstWhere(
        (j) => j.inputPath == store.relative(shortSource!.path) && j.canRestart,
      );
      final result = await jobs.run(failed.id);
      completed++;
      await preserved();
      return {
        'sameRequestRestarted': true,
        'result': store.relative(result.file.path),
        'bytes': result.bytes,
        'sha256': await fileSha256(result.file),
        'completedResults': completed,
      };
    }
    if (operation == 'input-metadata-full') {
      final platform = MethodInputPlatform();
      final attempt = 'storage-full-${DateTime.now().microsecondsSinceEpoch}';
      Object? failure;
      try {
        await platform
            .acquire(
              attempt: attempt,
              kind: InputKind.files,
              onProgress: (_) {},
            )
            .timeout(const Duration(seconds: 10));
      } catch (error) {
        failure = error;
      } finally {
        await platform.cancel(attempt);
      }
      require(
        failure is InputFailure &&
            failure.code == InputError.insufficientStorage,
        'Native import metadata did not report ENOSPC',
      );
      await preserved();
      return {
        'nativeAcquisitionError': 'insufficientStorage',
        'preserved': true,
      };
    }
    require(
      [
        'admission',
        'pressure',
        'native-full',
        'metadata-full',
      ].contains(operation),
      'Unknown operation',
    );
    runtime.reset();
    runtime.hold = operation == 'native-full';
    for (final name in [
      'live.json',
      'held.json',
      'native-complete.json',
      'release',
    ]) {
      final value = cache(name);
      if (await value.exists()) await value.delete();
    }
    var marked = false;
    void progress() {
      if (marked || jobs.progress <= 0 || !runtime.executing) return;
      marked = true;
      runtime.mark('live', {'encoding': true, 'progressObserved': true});
    }

    jobs.addListener(progress);
    Object? failure;
    try {
      await jobs.createAndRun(
        operation == 'admission' || operation == 'metadata-full'
            ? shortSource!
            : longSource!,
        JobRequest.video(
          operation == 'admission' || operation == 'metadata-full'
              ? const VideoSettings()
              : const VideoSettings(videoBitrate: 64000, audioBitrate: 32000),
        ),
      );
    } catch (error) {
      failure = error;
    } finally {
      jobs.removeListener(progress);
    }
    require(
      failure is MediaFailure && failure.code == MediaError.insufficientStorage,
      'Expected storage failure, received $failure',
    );
    if (operation == 'pressure') {
      require(
        runtime.canceled && runtime.nativeCode == 255,
        'Native encoding did not actually cancel',
      );
    }
    if (operation == 'native-full') {
      require(
        runtime.nativeEnospc && runtime.nativeCode != 0,
        'Native encoder did not encounter actual ENOSPC',
      );
    }
    await preserved();
    return {
      'error': 'insufficientStorage',
      'nativeCode': runtime.nativeCode,
      'nativeEnospc': runtime.nativeEnospc,
      'preserved': true,
      'pendingResults': 0,
    };
  }

  @override
  void dispose() {
    timer?.cancel();
    if (initialized) jobs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Bounded storage qualification')),
    body: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          Text(status),
          if (pickerReady != null && !pickerReady!.isCompleted)
            FilledButton(
              onPressed: () {
                pickerReady!.complete();
                setState(() {});
              },
              child: const Text('Continue storage picker'),
            ),
        ],
      ),
    ),
  );
}
