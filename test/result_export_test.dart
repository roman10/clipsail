import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/ffmpeg_media_engine.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/platform/media_platform.dart';

import 'video_plan_test.dart' show FakeRuntime;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late JobStore store;
  late JobController jobs;
  late FakeResultPlatform platform;
  late File input;
  late ConversionResult result;
  String id() => jobs.records.single.id;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('export-contract-');
    store = ExportFaultStore(root);
    input = await File('${root.path}/inputs/source.mp4')
        .create(recursive: true);
    await input.writeAsBytes([1, 2, 3]);
    platform = FakeResultPlatform();
    jobs = JobController(
      store,
      FfmpegMediaEngine(runtime: FakeRuntime([200000])),
      platform: platform,
    );
    await jobs.initialize();
    result = await jobs.createAndRun(
      input,
      const JobRequest.video(VideoSettings()),
    );
  });
  tearDown(() async {
    jobs.dispose();
    await root.delete(recursive: true);
  });

  test(
    'attempt and destination are durable before native selection/write',
    () async {
      platform.onChoose = () async {
        final record = await store.load(id());
        expect(record.exportState, ExportState.choosing);
        expect(record.exportKind, ExportKind.save);
        expect(record.exportAttemptId, isNotNull);
      };
      platform.onWrite = () async {
        final record = await store.load(id());
        expect(record.exportState, ExportState.writing);
        expect(record.exportDestination, platform.destination);
      };
      expect(await jobs.saveResult(id()), FileActionOutcome.saved);
      final job = await store.load(id());
      expect(job.exportState, ExportState.saved);
      expect(job.exportVerified, isTrue);
      expect(job.exportBytes, result.bytes);
      expect(job.state, JobState.completed);
      expect(await result.file.exists(), isTrue);
      expect(await input.readAsBytes(), [1, 2, 3]);
    },
  );

  test('legacy exports never opt into remembered provider access', () async {
    expect(
      platform.chooseCalls,
      0,
    ); // initialize/create do not select destinations.
    await jobs.saveResult(id());
    expect(platform.choseRememberFolder, false);
  });
  test('remembered save is explicit and persists a fresh attempt before native access', () async {
    platform.onChoose = () async {
      final record = await store.load(id());
      expect(record.exportState, ExportState.choosing);
      expect(record.exportAttemptId, isNotNull);
      expect(platform.choseRememberFolder, true);
      expect(platform.choseUseRememberedFolder, true);
      expect(platform.writeCalls, 0);
    };
    await jobs.saveResult(id(), rememberFolder: true);
    expect(platform.chooseCalls, 1);
    expect(platform.writeCalls, 1);
  });
  test(
    'choose another folder changes selection policy without automatic retry',
    () async {
      await jobs.saveResult(
        id(),
        rememberFolder: true,
        useRememberedFolder: false,
      );
      expect(platform.choseRememberFolder, true);
      expect(platform.choseUseRememberedFolder, false);
      expect(platform.chooseCalls, 1);
    },
  );
  test('remembered choice uncertainty retains result without reselecting or writing', () async {
    platform.onChoose = () async {
      throw const FileActionFailure(FileActionError.outcomeUnknown);
    };
    await expectLater(
      jobs.saveResult(id(), rememberFolder: true),
      throwsA(isA<FileActionFailure>()),
    );
    expect(platform.chooseCalls, 1);
    expect(platform.writeCalls, 0);
    expect(jobs.records.single.state, JobState.completed);
    expect(await result.file.exists(), true);
    expect(jobs.records.single.exportAttemptId, isNotNull);
  });

  test('canceled destination selection retains the completed result', () async {
    platform.chooseCanceled = true;
    expect(await jobs.saveResult(id()), FileActionOutcome.canceled);
    expect(platform.writeCalls, 0);
    expect(jobs.records.single.exportState, ExportState.canceled);
    expect(
      (await store.artifact(jobs.records.single))!.resultSha256,
      await fileSha256(result.file),
    );
  });
  for (final state in [ExportState.writing, ExportState.saved]) {
    test(
      'a failed $state record leaves an explicit uncertain outcome',
      () async {
        (store as ExportFaultStore).failOnce = state;
        await expectLater(
          jobs.saveResult(id()),
          throwsA(
            isA<FileActionFailure>().having(
              (e) => e.code,
              'code',
              FileActionError.outcomeUnknown,
            ),
          ),
        );
        expect(platform.canceledAttempt, isNotNull);
        expect(platform.writeCalls, state == ExportState.writing ? 0 : 1);
        final record = await store.load(id());
        expect(record.state, JobState.completed);
        expect(record.exportState, ExportState.interrupted);
        expect(record.exportVerified, isFalse);
        expect(record.exportCleanupPending, isTrue);
        expect(await result.file.exists(), isTrue);
        final calls = platform.writeCalls;
        await jobs.initialize();
        expect(platform.writeCalls, calls);
        expect(jobs.records.single.exportState, ExportState.interrupted);
      },
    );
  }
  test(
    'native attempt is canceled even when metadata cannot be reloaded',
    () async {
      final faultStore = store as ExportFaultStore;
      faultStore.failOnce = ExportState.writing;
      platform.onChoose = () async {
        faultStore.failRead = true;
      };
      await expectLater(
        jobs.saveResult(id()),
        throwsA(
          isA<FileActionFailure>().having(
            (e) => e.code,
            'code',
            FileActionError.outcomeUnknown,
          ),
        ),
      );
      expect(platform.canceledAttempt, isNotNull);
      expect(platform.writeCalls, 0);
      expect(jobs.isRunning, isFalse);
      expect(await result.file.exists(), isTrue);
    },
  );
  for (final error in [
    FileActionError.permissionDenied,
    FileActionError.insufficientStorage,
    FileActionError.destinationUnavailable,
    FileActionError.alreadyExists,
  ]) {
    test('native $error leaves app-owned output intact', () async {
      platform.writeError = error;
      await expectLater(
        jobs.saveResult(id()),
        throwsA(isA<FileActionFailure>().having((e) => e.code, 'code', error)),
      );
      final job = await store.load(id());
      expect(job.exportState, ExportState.failed);
      expect(job.exportError, error);
      expect(job.state, JobState.completed);
      expect(await result.file.exists(), isTrue);
    });
  }
  test(
    'destination integrity mismatch cannot be recorded as a saved copy',
    () async {
      platform.mismatch = true;
      await expectLater(
        jobs.saveResult(id()),
        throwsA(
          isA<FileActionFailure>().having(
            (e) => e.code,
            'code',
            FileActionError.verificationFailed,
          ),
        ),
      );
      expect(jobs.records.single.exportVerified, isFalse);
      expect(jobs.records.single.exportState, ExportState.failed);
      await expectLater(
        jobs.openResult(id(), savedCopy: true),
        throwsA(isA<FileActionFailure>()),
      );
      expect(platform.openCalls, 0);
    },
  );
  test(
    'cancel after native progress is scoped to the export attempt',
    () async {
      platform.progress = true;
      jobs.addListener(() {
        if (jobs.isExporting && jobs.progress > 0 && jobs.progress < 1) {
          jobs.cancel();
        }
      });
      expect(await jobs.saveResult(id()), FileActionOutcome.canceled);
      expect(platform.canceledAttempt, platform.writeAttempt);
      expect(jobs.records.single.state, JobState.completed);
      expect(jobs.records.single.exportState, ExportState.canceled);
      expect(await result.file.exists(), isTrue);
    },
  );
  test(
    'failed partial cleanup is persisted without deleting the result',
    () async {
      platform.cleanupPending = true;
      platform.writeError = FileActionError.failed;
      await expectLater(
        jobs.saveResult(id()),
        throwsA(
          isA<FileActionFailure>().having(
            (e) => e.cleanupPending,
            'cleanupPending',
            isTrue,
          ),
        ),
      );
      expect((await store.load(id())).exportCleanupPending, isTrue);
      expect(await result.file.exists(), isTrue);
    },
  );
  test(
    'new share attempt clears stale save proof and does not promise delivery',
    () async {
      await jobs.saveResult(id());
      final oldAttempt = jobs.records.single.exportAttemptId;
      expect(await jobs.shareResult(id()), FileActionOutcome.handedOff);
      final job = jobs.records.single;
      expect(job.exportAttemptId, isNot(oldAttempt));
      expect(job.exportKind, ExportKind.share);
      expect(job.exportState, ExportState.handedOff);
      expect(job.exportDestination, isNull);
      expect(job.exportVerified, isFalse);
      expect(job.state, JobState.completed);
    },
  );
  test('canceled share retains the result', () async {
    platform.shareCanceled = true;
    expect(await jobs.shareResult(id()), FileActionOutcome.canceled);
    expect(jobs.records.single.exportState, ExportState.canceled);
    expect(await result.file.exists(), isTrue);
  });
  test(
    'open saved copy passes an opaque destination only after verification',
    () async {
      await jobs.saveResult(id());
      await jobs.openResult(id(), savedCopy: true);
      expect(platform.openDestination, platform.destination);
      await jobs.openResult(id());
      expect(platform.openDestination, isNull);
    },
  );
  test(
    'relaunch marks uncertain export interrupted and never retries it',
    () async {
      final record = jobs.records.single.update(
        exportState: ExportState.writing,
        exportKind: ExportKind.save,
        exportAttemptId: 'synthetic-attempt-unknown',
        exportDestination: platform.destination,
      );
      await store.save(record);
      final other = JobController(
        store,
        FfmpegMediaEngine(runtime: FakeRuntime([])),
        platform: platform,
      );
      await other.initialize();
      expect(other.records.single.exportState, ExportState.interrupted);
      expect(other.records.single.exportDestination, platform.destination);
      expect(platform.chooseCalls, 0);
      expect(platform.writeCalls, 0);
      other.dispose();
    },
  );
  test(
    'no second native operation or recovery can start while a picker is active',
    () async {
      final gate = Completer<void>();
      platform.onChoose = () => gate.future;
      final pending = jobs.saveResult(id());
      while (platform.chooseCalls == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      await expectLater(
        jobs.shareResult(id()),
        throwsA(isA<FileActionFailure>()),
      );
      await expectLater(jobs.initialize(), throwsA(isA<MediaFailure>()));
      await expectLater(
        jobs.createAndRun(input, const JobRequest.video(VideoSettings())),
        throwsA(isA<MediaFailure>()),
      );
      platform.chooseCanceled = true;
      gate.complete();
      expect(await pending, FileActionOutcome.canceled);
    },
  );
  test(
    'a changed app-owned artifact is rejected before presenting a destination',
    () async {
      await result.file.writeAsBytes([0]);
      await expectLater(
        jobs.saveResult(id()),
        throwsA(isA<FileActionFailure>()),
      );
      expect(platform.chooseCalls, 0);
      expect(jobs.records.single.state, JobState.failed);
    },
  );
  test(
    'native error text/paths are not exposed by the platform adapter',
    () async {
      const channel = MethodChannel('video_converter/media_platform');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(
              code: 'permissionDenied',
              message: '/private/person/secret.mp4',
            );
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      await expectLater(
        MethodResultPlatform().open(source: result.file, mime: 'video/mp4'),
        throwsA(
          isA<FileActionFailure>().having(
            (e) => e.message,
            'message',
            isNot(contains('secret')),
          ),
        ),
      );
    },
  );

  Future<void> interruptedSave() async {
    await store.save(
      jobs.records.single.update(
        exportState: ExportState.choosing,
        exportKind: ExportKind.save,
        exportAttemptId: 'journal-backed-attempt',
        clearExportDetails: true,
      ),
    );
    await jobs.initialize();
  }

  test(
    'a lost Dart destination is recovered only by explicit read-only check',
    () async {
      await interruptedSave();
      expect(platform.checkCalls, 0);
      expect(platform.chooseCalls, 0);
      expect(platform.writeCalls, 0);
      expect(jobs.records.single.exportDestination, isNull);
      expect(jobs.records.single.exportState, ExportState.interrupted);
      expect(await jobs.checkSavedCopy(id()), SaveCheckStatus.verified);
      final record = await store.load(id());
      expect(record.exportState, ExportState.saved);
      expect(record.exportVerified, isTrue);
      expect(record.exportError, isNull);
      expect(record.exportDestination, platform.destination);
      expect(record.exportAttemptId, 'journal-backed-attempt');
      expect(platform.chooseCalls, 0);
      expect(platform.writeCalls, 0);
      expect(platform.canceledAttempt, isNull);
    },
  );
  for (final status in [
    SaveCheckStatus.incomplete,
    SaveCheckStatus.unknown,
    SaveCheckStatus.canceled,
  ]) {
    test(
      '$status retains uncertainty and never repairs or deletes the external copy',
      () async {
        await interruptedSave();
        platform.checkStatus = status;
        expect(await jobs.checkSavedCopy(id()), status);
        final record = await store.load(id());
        expect(record.state, JobState.completed);
        expect(record.exportState, ExportState.interrupted);
        expect(record.exportVerified, isFalse);
        expect(record.exportCleanupPending, isTrue);
        expect(platform.chooseCalls, 0);
        expect(platform.writeCalls, 0);
        expect(platform.canceledAttempt, isNull);
        expect(await fileSha256(result.file), record.resultSha256);
      },
    );
  }
  test('revoked provider access preserves the result and allows another explicit check', () async {
    await interruptedSave();
    platform.checkError = FileActionError.permissionDenied;
    await expectLater(
      jobs.checkSavedCopy(id()),
      throwsA(isA<FileActionFailure>()),
    );
    expect(jobs.records.single.exportState, ExportState.interrupted);
    expect(jobs.records.single.exportError, FileActionError.permissionDenied);
    platform.checkError = null;
    expect(await jobs.checkSavedCopy(id()), SaveCheckStatus.verified);
    expect(platform.checkCalls, 2);
    expect(platform.writeCalls, 0);
    expect(await input.readAsBytes(), [1, 2, 3]);
  });
  test('a false verified response cannot restore a Saved state', () async {
    await interruptedSave();
    platform.mismatch = true;
    await expectLater(
      jobs.checkSavedCopy(id()),
      throwsA(isA<FileActionFailure>()),
    );
    expect((await store.load(id())).exportVerified, isFalse);
    expect(jobs.records.single.exportState, ExportState.interrupted);
  });
  test(
    'metadata failure after checking preserves a retryable observation',
    () async {
      await interruptedSave();
      (store as ExportFaultStore).failOnce = ExportState.saved;
      await expectLater(
        jobs.checkSavedCopy(id()),
        throwsA(isA<FileSystemException>()),
      );
      expect(jobs.records.single.exportVerified, isFalse);
      expect(jobs.isRunning, isFalse);
      expect(await jobs.checkSavedCopy(id()), SaveCheckStatus.verified);
      expect(platform.writeCalls, 0);
    },
  );
  test(
    'checking serializes other actions and cancellation only stops the read',
    () async {
      await interruptedSave();
      final gate = Completer<void>();
      platform.onCheck = () => gate.future;
      final check = jobs.checkSavedCopy(id());
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(jobs.isExporting, isTrue);
      await expectLater(
        jobs.saveResult(id()),
        throwsA(isA<FileActionFailure>()),
      );
      await jobs.cancel();
      expect(platform.canceledAttempt, 'journal-backed-attempt');
      platform.checkStatus = SaveCheckStatus.canceled;
      gate.complete();
      expect(await check, SaveCheckStatus.canceled);
      expect(jobs.records.single.state, JobState.completed);
      expect(platform.writeCalls, 0);
    },
  );
  test('a share attempt cannot be reconciled as a saved copy', () async {
    await jobs.shareResult(id());
    await expectLater(
      jobs.checkSavedCopy(id()),
      throwsA(isA<FileActionFailure>()),
    );
    expect(platform.checkCalls, 0);
    expect(jobs.records.single.exportState, ExportState.handedOff);
  });
}

class ExportFaultStore extends JobStore {
  ExportFaultStore(super.root);
  ExportState? failOnce;
  bool failRead = false;
  @override
  Future<JobRecord> load(String id) async {
    if (failRead) throw const FileSystemException('Synthetic read failure');
    return super.load(id);
  }

  @override
  Future<void> save(JobRecord record) async {
    if (record.exportState == failOnce) {
      failOnce = null;
      throw const FileSystemException('Synthetic metadata write failure');
    }
    await super.save(record);
  }
}

class FakeResultPlatform implements ResultPlatform {
  final destination = 'opaque:synthetic-provider-token';
  bool chooseCanceled = false,
      shareCanceled = false,
      mismatch = false,
      progress = false,
      cleanupPending = false;
  FileActionError? writeError;
  int chooseCalls = 0, writeCalls = 0, openCalls = 0;
  bool? choseRememberFolder, choseUseRememberedFolder;
  String? canceledAttempt, writeAttempt, openDestination;
  Future<void> Function()? onChoose, onWrite;
  SaveCheckStatus checkStatus = SaveCheckStatus.verified;
  FileActionError? checkError;
  Future<void> Function()? onCheck;
  int checkCalls = 0;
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
    choseRememberFolder = rememberFolder;
    choseUseRememberedFolder = useRememberedFolder;
    await onChoose?.call();
    return chooseCanceled ? null : destination;
  }

  @override
  Future<SaveCheck> checkSave({
    required File source,
    required String attempt,
    required int bytes,
    required String sha256,
  }) async {
    checkCalls++;
    await onCheck?.call();
    if (checkError != null) throw FileActionFailure(checkError!);
    return SaveCheck(
      checkStatus,
      destination: destination,
      bytes: mismatch ? bytes + 1 : bytes,
      sha256: sha256,
    );
  }

  @override
  Future<SavedCopy> writeCopy({
    required File source,
    required String destination,
    required String attempt,
    required int bytes,
    required String sha256,
    void Function(int, int)? onProgress,
  }) async {
    writeCalls++;
    writeAttempt = attempt;
    await onWrite?.call();
    if (progress) {
      onProgress?.call(bytes ~/ 2, bytes);
      await Future<void>.value();
    }
    if (canceledAttempt == attempt) {
      return SavedCopy(
        outcome: FileActionOutcome.canceled,
        cleanupPending: cleanupPending,
      );
    }
    if (writeError != null) {
      throw FileActionFailure(writeError!, cleanupPending: cleanupPending);
    }
    return SavedCopy(
      outcome: FileActionOutcome.saved,
      bytes: mismatch ? bytes + 1 : bytes,
      sha256: sha256,
    );
  }

  @override
  Future<FileActionOutcome> share({
    required File source,
    required String mime,
    required String attempt,
  }) async =>
      shareCanceled ? FileActionOutcome.canceled : FileActionOutcome.handedOff;
  @override
  Future<void> open({
    required File source,
    required String mime,
    String? destination,
  }) async {
    openCalls++;
    openDestination = destination;
  }

  @override
  Future<void> cancel(String attempt) async {
    canceledAttempt = attempt;
  }
}
