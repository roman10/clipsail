// Synthetic native import process-death tests. Never the product entry point.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'inputs/input_controller.dart';
import 'inputs/input_platform.dart';
import 'inputs/input_store.dart';
import 'media/result_artifact.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(home: InputRecoveryHarness()));
}

class _RecordingPlatform implements InputPlatform {
  _RecordingPlatform(this.before);
  final Future<void> Function(String attempt, InputKind kind) before;
  final delegate = MethodInputPlatform();
  int acquisitions = 0;
  @override
  Future<bool> acquire({
    required String attempt,
    required InputKind kind,
    required void Function(InputProgress) onProgress,
  }) async {
    acquisitions++;
    await before(attempt, kind);
    return delegate.acquire(
      attempt: attempt,
      kind: kind,
      onProgress: onProgress,
    );
  }

  @override
  Future<void> cancel(String attempt) => delegate.cancel(attempt);
  @override
  Future<InputRecovery> recover() => delegate.recover();
}

class InputRecoveryHarness extends StatefulWidget {
  const InputRecoveryHarness({super.key});
  @override
  State<InputRecoveryHarness> createState() => _InputRecoveryHarnessState();
}

class _InputRecoveryHarnessState extends State<InputRecoveryHarness> {
  static const methods = MethodChannel('video_converter/input_platform');
  late Directory support, lab;
  late InputController inputs;
  late _RecordingPlatform platform;
  late String expectedHash;
  late int expectedBytes;
  String stage = 'baseline', status = 'Preparing import recovery test';
  bool ready = false;
  Timer? polling;
  File control(String name) => File(p.join(lab.path, '$name.json'));
  Future<void> write(String name, Object value) =>
      control(name).writeAsString(jsonEncode(value), flush: true);
  void show(String text) {
    if (mounted) setState(() => status = text);
  }

  @override
  void initState() {
    super.initState();
    initialize();
  }

  Future<Map<String, String>> jobsAndResults() async {
    final files = <String, String>{};
    for (final name in ['jobs', 'results']) {
      final directory = Directory(p.join(support.path, name));
      if (!await directory.exists()) continue;
      await for (final entity in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (await FileSystemEntity.type(entity.path, followLinks: false) ==
            FileSystemEntityType.file) {
          files[p.relative(entity.path, from: support.path)] = await fileSha256(
            File(entity.path),
          );
        }
      }
    }
    return files;
  }

  Future<int> attemptCount() async {
    final directory = Directory(p.join(support.path, 'input-attempts'));
    if (!await directory.exists()) return 0;
    return directory.list().where((e) => e.path.endsWith('.json')).length;
  }

  Future<void> recordAttempt(String attempt, InputKind kind) async {
    await write('plan', {
      'attempt': attempt,
      'stage': stage,
      'priorInputs': [
        for (final input in inputs.entries)
          {
            'attempt': input.attempt,
            'sha256': input.sha256,
            'bytes': input.bytes,
          },
      ],
      'jobsAndResults': await jobsAndResults(),
      'attemptCount': await attemptCount(),
      'expectedHash': expectedHash,
      'expectedBytes': expectedBytes,
    });
  }

  Future<void> initialize() async {
    try {
      support = await getApplicationSupportDirectory();
      lab = await Directory(p.join(support.path, 'phase0-input-harness'))
          .create(recursive: true);
      final fixture = (await rootBundle.load('assets/fixtures/uhd.mp4')).buffer
          .asUint8List();
      expectedBytes = fixture.length;
      final expected = await File(p.join(lab.path, 'fixture.media'))
          .writeAsBytes(fixture, flush: true);
      expectedHash = await fileSha256(expected);
      if (Platform.isIOS) {
        final documents = await getApplicationDocumentsDirectory();
        final source = File(
          p.join(documents.path, 'Phase0 Import Recovery Fixture.mp4'),
        );
        if (await source.exists()) {
          if (await fileSha256(source) != expectedHash) {
            throw const FormatException('Unexpected fixture');
          }
        } else {
          await source.writeAsBytes(fixture, flush: true);
        }
      }
      platform = _RecordingPlatform(recordAttempt);
      inputs = InputController(InputStore(support), platform);
      await inputs.initialize();
      if (await control('plan').exists()) {
        final plan = jsonDecode(
          await control('plan').readAsString(),
        ) as Map<String, dynamic>;
        final id = InputStore.identifier(plan['attempt'] as String);
        final phase = plan['stage'] as String;
        final gate = jsonDecode(
          await control('gate').readAsString(),
        ) as Map<String, dynamic>;
        final record = jsonDecode(
          await File(p.join(support.path, 'input-attempts', '$id.json'))
              .readAsString(),
        ) as Map<String, dynamic>;
        final current = inputs.entries
            .where((i) => i.attempt == id)
            .firstOrNull;
        var priorRetained = true;
        for (final raw in plan['priorInputs'] as List) {
          final prior = await inputs.store.read(raw['attempt'] as String);
          priorRetained =
              priorRetained &&
              prior.sha256 == raw['sha256'] &&
              prior.bytes == raw['bytes'];
        }
        final checks = <String, bool>{
          'observedNativeBoundary':
              gate['phase'] == phase && gate['attempt'] == id,
          'expectedCommitOutcome': phase == 'committed'
              ? current?.sha256 == expectedHash &&
                    current?.bytes == expectedBytes
              : current == null,
          'nativeStateRecovered':
              record['phase'] ==
              (phase == 'committed' ? 'staged' : 'interrupted'),
          'unfinishedPrivateDirectoryRemoved': !await Directory(
            p.join(support.path, 'inputs', 'pending-import-$id'),
          ).exists(),
          'earlierInputCopiesPreserved': priorRetained,
          'earlierJobsAndResultsUnchanged': mapEquals(
            (plan['jobsAndResults'] as Map).cast<String, String>(),
            await jobsAndResults(),
          ),
          'noExtraAttemptOnStartup':
              await attemptCount() == (plan['attemptCount'] as int) + 1,
          'noAutomaticAcquisition':
              platform.acquisitions == 0 && !inputs.isBusy,
          'syntheticFixtureUnchanged':
              plan['expectedHash'] == expectedHash &&
              plan['expectedBytes'] == expectedBytes,
          'noRecoveryWarnings':
              inputs.warnings.length == (phase == 'committed' ? 0 : 1),
        };
        final passed = checks.values.every((v) => v);
        await write('report-$phase', {
          'stage': phase,
          'attempt': id,
          'passed': passed,
          'checks': checks,
          'pid': pid,
          'retainedInputCount': inputs.entries.length,
          'preservedPriorInputs': (plan['priorInputs'] as List).length,
        });
        if (!passed) {
          show('Recovery failed: $phase');
          return;
        }
        await control('plan').delete();
        show('Recovery passed: $phase');
      } else {
        show('Import recovery ready');
      }
      if (mounted) setState(() => ready = true);
    } catch (_) {
      show('Import recovery initialization failed');
    }
  }

  Future<void> start(String phase) async {
    setState(() {
      ready = false;
      stage = phase;
    });
    try {
      if (await control('gate').exists()) await control('gate').delete();
      await methods.invokeMethod<void>('configureInputTest', {
        'phase': phase == 'baseline' ? 'none' : phase,
      });
      polling = Timer.periodic(const Duration(milliseconds: 200), (_) async {
        final reached = await methods.invokeMethod<String>('inputTestStatus');
        if (reached != null) {
          polling?.cancel();
          show('Native input gate: $reached');
        }
      });
      show('Choose the synthetic recovery fixture');
      final selected = await inputs.acquire(InputKind.files);
      polling?.cancel();
      if (phase == 'baseline' &&
          selected?.sha256 == expectedHash &&
          selected?.bytes == expectedBytes) {
        await control('plan').delete();
        await write('baseline', {
          'passed': true,
          'attempt': selected!.attempt,
          'bytes': selected.bytes,
          'sha256': selected.sha256,
        });
        show('Baseline import verified');
        if (mounted) setState(() => ready = true);
      } else {
        show('Host missed the input termination gate');
      }
    } catch (_) {
      polling?.cancel();
      show('Input recovery test stopped before termination');
    }
  }

  @override
  void dispose() {
    polling?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Synthetic input recovery')),
    body: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          Text(status),
          for (final phase in [
            'baseline',
            'picker',
            'writing',
            'verified',
            'committed',
          ])
            FilledButton(
              onPressed: ready ? () => start(phase) : null,
              child: Text(
                phase == 'baseline' ? 'Import baseline' : 'Import test: $phase',
              ),
            ),
        ],
      ),
    ),
  );
}
