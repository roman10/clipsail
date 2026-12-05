import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/inputs/input_controller.dart';
import 'package:video_converter/inputs/input_platform.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/media/result_artifact.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late InputController controller;
  late FakeInputPlatform platform;
  Future<void> receipt(
    String id,
    InputKind kind, {
    bool mismatch = false,
  }) async {
    final pending = await Directory('${root.path}/inputs/pending-import-$id')
        .create(recursive: true);
    final source = await File('${pending.path}/source.media')
        .writeAsBytes([1, 2, 3, 4]);
    await File('${pending.path}/input.json').writeAsString(
      jsonEncode({
        'schemaVersion': 1,
        'attempt': id,
        'kind': kind.name,
        'file': 'source.media',
        'bytes': 4,
        'sha256': mismatch ? '0' * 64 : await fileSha256(source),
      }),
      flush: true,
    );
    await pending.rename('${root.path}/inputs/import-$id');
  }

  setUp(() async {
    final parent = await Directory('.build/test-inputs')
        .create(recursive: true);
    root = await parent.createTemp('contract-');
    platform = FakeInputPlatform();
    controller = InputController(InputStore(root), platform);
    platform.onAcquire = (id, kind, progress) async {
      await receipt(id, kind);
      return true;
    };
    await controller.initialize();
  });
  tearDown(() async {
    controller.dispose();
    await root.delete(recursive: true);
  });

  test(
    'a committed copy is fingerprinted before it can be used as an input',
    () async {
      final input = (await controller.acquire(InputKind.files))!;
      expect(input.bytes, 4);
      expect(input.sha256, await fileSha256(input.file));
      expect(input.file.path, endsWith('/source.media'));
      expect(controller.entries.single, input);
      expect(await input.file.readAsBytes(), [1, 2, 3, 4]);
      expect(controller.isBusy, isFalse);
    },
  );
  test(
    'native success with an uncommitted partial is not an imported input',
    () async {
      platform.onAcquire = (id, kind, progress) async {
        await File('${root.path}/inputs/pending-import-$id/source.media')
            .create(recursive: true);
        return true;
      };
      await expectLater(
        controller.acquire(InputKind.files),
        throwsA(isA<InputFailure>()),
      );
      expect(controller.entries, isEmpty);
    },
  );
  test(
    'a checksum mismatch is retained but cannot be used as a verified import',
    () async {
      platform.onAcquire = (id, kind, progress) async {
        await receipt(id, kind, mismatch: true);
        return true;
      };
      await expectLater(
        controller.acquire(InputKind.files),
        throwsA(isA<InputFailure>()),
      );
      expect(controller.entries, isEmpty);
      expect(await Directory('${root.path}/inputs').list().length, 1);
    },
  );
  test(
    'receipt cannot redirect a file read outside the fixed private layout',
    () async {
      await receipt('fixed-attempt-1', InputKind.files);
      final record = File(
        '${root.path}/inputs/import-fixed-attempt-1/input.json',
      );
      final value =
          jsonDecode(await record.readAsString()) as Map<String, dynamic>;
      value['file'] = '../../another-job.mp4';
      await record.writeAsString(jsonEncode(value));
      await expectLater(
        controller.store.read('fixed-attempt-1'),
        throwsFormatException,
      );
      await expectLater(
        controller.store.read('../escape-id'),
        throwsFormatException,
      );
    },
  );
  test(
    'linked source files do not qualify as private committed imports',
    () async {
      await receipt('linked-attempt-1', InputKind.files);
      final source = File(
        '${root.path}/inputs/import-linked-attempt-1/source.media',
      );
      final other = await File('${root.path}/another-input')
          .writeAsBytes([1, 2, 3, 4]);
      await source.delete();
      await Link(source.path).create(other.absolute.path);
      await expectLater(
        controller.store.read('linked-attempt-1'),
        throwsFormatException,
      );
      expect(await other.readAsBytes(), [1, 2, 3, 4]);
    },
  );
  test('a canceled selection retains the previously staged input', () async {
    final input = (await controller.acquire(InputKind.files))!;
    platform.onAcquire = (id, kind, progress) async => false;
    expect(await controller.acquire(InputKind.photos), isNull);
    expect(controller.entries.single, input);
    expect(await input.file.readAsBytes(), [1, 2, 3, 4]);
  });
  test(
    'a receipt cannot silently change the requested acquisition kind',
    () async {
      platform.onAcquire = (id, kind, progress) async {
        await receipt(id, InputKind.files);
        return true;
      };
      await expectLater(
        controller.acquire(InputKind.photos),
        throwsA(isA<InputFailure>()),
      );
      expect(controller.entries, isEmpty);
    },
  );
  test(
    'recovery lists verified committed imports without starting acquisition',
    () async {
      await receipt('recovered-attempt-1', InputKind.photos);
      platform.recovered = const InputRecovery([
        'recovered-attempt-1',
      ], interrupted: 1);
      await controller.initialize();
      expect(controller.entries.single.kind, InputKind.photos);
      expect(platform.acquisitions, 0);
      expect(controller.warnings.single, contains('no import was restarted'));
    },
  );
  test(
    'damaged recovered receipts produce a warning and retain their bytes',
    () async {
      await receipt('damaged-attempt-1', InputKind.files, mismatch: true);
      platform.recovered = const InputRecovery(['damaged-attempt-1']);
      await controller.initialize();
      expect(controller.entries, isEmpty);
      expect(controller.warnings.single, contains('integrity check'));
      expect(
        await File('${root.path}/inputs/import-damaged-attempt-1/source.media')
            .exists(),
        isTrue,
      );
    },
  );
  test(
    'progress distinguishes provider waiting, known bytes and unknown length',
    () async {
      platform.onAcquire = (id, kind, progress) async {
        progress(const InputProgress(InputPhase.waiting, 0, null));
        expect(controller.progress.fraction, isNull);
        progress(const InputProgress(InputPhase.copying, 2, 4));
        expect(controller.progress.fraction, .5);
        progress(const InputProgress(InputPhase.verifying, 4, 4));
        expect(controller.progress.fraction, lessThan(1));
        await receipt(id, kind);
        return true;
      };
      await controller.acquire(InputKind.files);
    },
  );
  test(
    'acquisition is serialized and cancellation is scoped to its attempt',
    () async {
      final gate = Completer<bool>();
      platform.onAcquire = (id, kind, progress) => gate.future;
      final operation = controller.acquire(InputKind.files);
      await expectLater(
        controller.acquire(InputKind.photos),
        throwsA(isA<InputFailure>()),
      );
      await expectLater(controller.initialize(), throwsA(isA<InputFailure>()));
      await controller.cancel();
      expect(platform.canceledAttempt, platform.lastAttempt);
      gate.complete(false);
      expect(await operation, isNull);
      expect(controller.isBusy, isFalse);
    },
  );
  test('a committed native receipt wins over a late cancel request', () async {
    platform.onAcquire = (id, kind, progress) async {
      await receipt(id, kind);
      await controller.cancel();
      return true;
    };
    expect(await controller.acquire(InputKind.files), isNotNull);
    expect(controller.entries.single.bytes, 4);
  });
  test(
    'raw provider paths and error text do not escape the native adapter',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const methods = MethodChannel('video_converter/input_platform');
      const events = MethodChannel('video_converter/input_events');
      messenger.setMockMethodCallHandler(events, (_) async => null);
      messenger.setMockMethodCallHandler(
        methods,
        (_) async => throw PlatformException(
          code: 'permissionDenied',
          message: 'content://private-provider/personal-name.mp4',
          details: '/private/media',
        ),
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(methods, null);
        messenger.setMockMethodCallHandler(events, null);
      });
      await expectLater(
        MethodInputPlatform().acquire(
          attempt: 'private-error-test',
          kind: InputKind.files,
          onProgress: (_) {},
        ),
        throwsA(
          isA<InputFailure>()
              .having((e) => e.code, 'code', InputError.permissionDenied)
              .having(
                (e) => e.message,
                'safe message',
                isNot(contains('personal-name')),
              ),
        ),
      );
    },
  );
}

class FakeInputPlatform implements InputPlatform {
  Future<bool> Function(String, InputKind, void Function(InputProgress))?
  onAcquire;
  InputRecovery recovered = const InputRecovery([]);
  String? lastAttempt, canceledAttempt;
  int acquisitions = 0;
  @override
  Future<bool> acquire({
    required String attempt,
    required InputKind kind,
    required void Function(InputProgress) onProgress,
  }) {
    acquisitions++;
    lastAttempt = attempt;
    return onAcquire!(attempt, kind, onProgress);
  }

  @override
  Future<void> cancel(String attempt) async {
    canceledAttempt = attempt;
  }

  @override
  Future<InputRecovery> recover() async => recovered;
}
