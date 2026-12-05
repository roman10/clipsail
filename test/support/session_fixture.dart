import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';

import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/commerce/commerce_controller.dart';
import 'package:video_converter/inputs/batch_input_platform.dart';
import 'package:video_converter/inputs/input_controller.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/media_filmstrip.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/media/result_thumbnail.dart';
import 'package:video_converter/platform/file_types.dart';
import 'package:video_converter/platform/processing_lifecycle.dart';

const sampleVideo = MediaInfo(
  format: 'mov,mp4,m4a,3gp,3g2,mj2',
  duration: Duration(seconds: 102),
  streams: [
    MediaStreamInfo(
      type: 'video',
      codec: 'h264',
      width: 1920,
      height: 1080,
      frameRate: 30,
      pixelFormat: 'yuv420p',
    ),
    MediaStreamInfo(type: 'audio', codec: 'aac'),
  ],
);

class SessionFixture {
  SessionFixture._(
    this.root, {
    ProcessingLifecycle? lifecycle,
    DateTime Function()? clock,
    FeaturePolicy? features,
    CommerceController? commerce,
    BatchInputPlatform? batchInputs,
    bool Function()? foregroundCheck,
    Future<int> Function()? availableBytes,
    MediaFilmstrip? previewFilmstrip,
    ResultThumbnailGenerator? thumbnailGenerator,
    Future<Directory> Function()? thumbnailTemporaryDirectory,
  }) {
    input = TestInputPlatform(root);
    engine = TestMediaEngine();
    platform = TestResultPlatform();
    session = ConverterSession(
      inputs: InputController(InputStore(root), input),
      jobs: JobController(
        JobStore(root),
        engine,
        platform: platform,
        lifecycle: lifecycle,
      ),
      engine: engine,
      clock: clock,
      features: features,
      commerce: commerce,
      batchInputs: batchInputs,
      foregroundCheck: foregroundCheck,
      availableBytes: availableBytes,
      previewFilmstrip: previewFilmstrip,
      thumbnailGenerator: thumbnailGenerator ?? TestThumbnailGenerator(),
      thumbnailTemporaryDirectory: thumbnailTemporaryDirectory,
    );
  }
  final Directory root;
  late final TestInputPlatform input;
  late final TestMediaEngine engine;
  late final TestResultPlatform platform;
  late final ConverterSession session;

  static Future<SessionFixture> create({
    ProcessingLifecycle? lifecycle,
    DateTime Function()? clock,
    FeaturePolicy? features,
    CommerceController? commerce,
    BatchInputPlatform? batchInputs,
    bool Function()? foregroundCheck,
    Future<int> Function()? availableBytes,
    MediaFilmstrip? previewFilmstrip,
    ResultThumbnailGenerator? thumbnailGenerator,
    Future<Directory> Function()? thumbnailTemporaryDirectory,
  }) async {
    final parent = await Directory('.build/test-sessions')
        .create(recursive: true);
    final fixture = SessionFixture._(
      await parent.createTemp('session-'),
      lifecycle: lifecycle,
      clock: clock,
      features: features,
      commerce: commerce,
      batchInputs: batchInputs,
      foregroundCheck: foregroundCheck,
      availableBytes: availableBytes,
      previewFilmstrip: previewFilmstrip,
      thumbnailGenerator: thumbnailGenerator,
      thumbnailTemporaryDirectory: thumbnailTemporaryDirectory,
    );
    await fixture.session.initialize();
    return fixture;
  }

  Future<void> dispose({bool disposeSession = true}) async {
    if (disposeSession) {
      session.dispose();
      await session.disposalComplete;
    }
    await root.delete(recursive: true);
  }
}

class TestInputPlatform implements InputPlatform {
  TestInputPlatform(this.root);
  final Directory root;
  int acquireCount = 0, cancelCount = 0;
  bool corrupt = false;
  String? displayName;
  Future<bool> Function(String, InputKind, void Function(InputProgress))?
  onAcquire;
  void Function()? onCancel;

  @override
  Future<bool> acquire({
    required String attempt,
    required InputKind kind,
    required void Function(InputProgress) onProgress,
  }) async {
    acquireCount++;
    if (onAcquire != null) return onAcquire!(attempt, kind, onProgress);
    await commit(attempt, kind);
    return true;
  }

  Future<void> commit(String attempt, InputKind kind) async {
    final directory = await Directory('${root.path}/inputs/import-$attempt')
        .create(recursive: true);
    final source = await File('${directory.path}/source.media')
        .writeAsBytes([1, 2, 3, 4]);
    await File('${directory.path}/input.json').writeAsString(
      jsonEncode({
        if (displayName != null) 'displayName': displayName,
        'schemaVersion': 1,
        'attempt': attempt,
        'kind': kind.name,
        'file': 'source.media',
        'bytes': 4,
        'sha256': corrupt ? '0' * 64 : await fileSha256(source),
      }),
    );
  }

  @override
  Future<void> cancel(String attempt) async {
    cancelCount++;
    onCancel?.call();
  }

  @override
  Future<InputRecovery> recover() async => const InputRecovery([]);
}

class TestMediaEngine implements MediaEngine {
  int probeCount = 0, cancelCount = 0, videoCount = 0, audioCount = 0;
  Set<String> encoders = {
    'h264_mediacodec',
    'h264_videotoolbox',
    'aac',
    'libmp3lame',
    'pcm_s16le',
  };
  Future<ConversionResult> Function(File, Directory, AudioTarget)? onAudio;
  Future<ConversionResult> Function(File, Directory, VideoSettings)? onVideo;
  void Function()? onCancel;
  Future<MediaInfo> Function(String)? onProbe;
  void Function(double)? reportProgress;
  void Function(MediaStage)? reportStage;
  Future<EngineInfo> Function()? onInitialize;
  @override
  Future<EngineInfo> initialize() async {
    if (onInitialize != null) return onInitialize!();
    return EngineInfo(
      ffmpegVersion: 'test',
      wrapperVersion: 'test',
      encoders: encoders,
      externalLibraries: [],
    );
  }

  @override
  Future<MediaInfo> probe(String path) async {
    probeCount++;
    return onProbe == null ? sampleVideo : onProbe!(path);
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
    onCancel?.call();
  }

  @override
  Future<ConversionResult> convertVideo({
    required File input,
    required Directory outputDirectory,
    VideoSettings settings = const VideoSettings(),
    void Function(double)? onProgress,
    void Function(MediaStage)? onStage,
  }) async {
    videoCount++;
    reportProgress = onProgress;
    reportStage = onStage;
    onStage?.call(MediaStage.processing);
    onProgress?.call(.5);
    final result = onVideo == null
        ? await publishVideo(input, outputDirectory, settings)
        : await onVideo!(input, outputDirectory, settings);
    onStage?.call(MediaStage.validating);
    return result;
  }

  /// Synthetic bytes exercise transaction ownership, not codec qualification.
  Future<ConversionResult> publishVideo(
    File input,
    Directory outputDirectory,
    VideoSettings settings,
  ) async {
    await outputDirectory.create(recursive: true);
    final pending = await outputDirectory.createTemp('pending-');
    final output = await File('${pending.path}/result.mp4')
        .writeAsBytes([9, 8, 7, 6]);
    return ResultArtifact.publish(
      pending: pending,
      file: output,
      source: input,
      request: JobRequest.video(settings).toJson(),
      media: sampleVideo,
      bytes: 4,
      attempts: 1,
      encoder: settings.encoder!.name,
      elapsed: const Duration(seconds: 1),
      checkCanceled: () {},
    );
  }

  @override
  Future<ConversionResult> extractAudio({
    required File input,
    required Directory outputDirectory,
    required AudioTarget target,
    MediaEdits edits = const MediaEdits(),
    AudioSettings? settings,
    void Function(double)? onProgress,
    void Function(MediaStage)? onStage,
  }) async {
    audioCount++;
    reportProgress = onProgress;
    reportStage = onStage;
    onStage?.call(MediaStage.processing);
    final result = onAudio == null
        ? await publishAudio(
            input,
            outputDirectory,
            target,
            edits: settings?.edits ?? edits,
            settings: settings,
          )
        : await onAudio!(input, outputDirectory, target);
    onStage?.call(MediaStage.validating);
    return result;
  }

  Future<ConversionResult> publishAudio(
    File input,
    Directory outputDirectory,
    AudioTarget target, {
    MediaEdits edits = const MediaEdits(),
    AudioSettings? settings,
  }) async {
    await outputDirectory.create(recursive: true);
    final pending = await outputDirectory.createTemp('pending-');
    final output = await File('${pending.path}/result.${target.extension}')
        .writeAsBytes([9, 8, 7, 6]);
    return ResultArtifact.publish(
      pending: pending,
      file: output,
      source: input,
      request: JobRequest.audio(
        target,
        edits: edits,
        settings: settings,
      ).toJson(),
      media: MediaInfo(
        format: target == AudioTarget.m4a ? 'mov,mp4,m4a' : target.extension,
        duration: edits.outputDuration(sampleVideo.duration),
        streams: [
          MediaStreamInfo(
            type: 'audio',
            codec: target.codec,
            sampleRate: settings?.outputSampleRate,
            channels: settings?.outputChannels,
          ),
        ],
      ),
      bytes: 4,
      attempts: 1,
      encoder: target.encoder,
      elapsed: const Duration(seconds: 1),
      checkCanceled: () {},
    );
  }
}

class TestResultPlatform
    implements ResultPlatform, RememberedDestinationPlatform {
  int openCount = 0,
      chooseCount = 0,
      writeCount = 0,
      shareCount = 0,
      checkCount = 0;
  bool chooseCanceled = false, cleanupPending = false, mismatch = false;
  FileActionError? writeError, chooseError;
  SaveTarget? chosenTarget;
  bool? choseRememberFolder, choseUseRememberedFolder;
  String? savedFolderLabel;
  int savedFolderLabelReads = 0;
  @override
  Future<String?> rememberedFolderLabel() async {
    savedFolderLabelReads++;
    return savedFolderLabel;
  }

  SaveConfirmation confirmation = SaveConfirmation.bytesVerified;
  bool libraryCommitWinsCancel = false;
  FileActionOutcome shareOutcome = FileActionOutcome.handedOff;
  SaveCheckStatus checkStatus = SaveCheckStatus.verified;
  Future<void> Function()? onChoose, onWrite, onShare, onCheck;
  String? chosenName, canceledAttempt;
  final destination = 'opaque:phase1-test-destination';
  Future<void> Function()? onOpen;
  File? openedSource;
  String? openedMime;
  @override
  Future<void> open({
    required File source,
    required String mime,
    String? destination,
  }) async {
    openCount++;
    openedSource = source;
    openedMime = mime;
    await onOpen?.call();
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
    chooseCount++;
    chosenName = name;
    chosenTarget = target;
    choseRememberFolder = rememberFolder;
    choseUseRememberedFolder = useRememberedFolder;
    if (chooseError != null) throw FileActionFailure(chooseError!);
    await onChoose?.call();
    return chooseCanceled ? null : destination;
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
    writeCount++;
    onProgress?.call(bytes ~/ 2, bytes);
    await onWrite?.call();
    if (canceledAttempt == attempt && !libraryCommitWinsCancel) {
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
      confirmation: confirmation,
      bytes: confirmation == SaveConfirmation.systemConfirmed
          ? null
          : mismatch
          ? bytes + 1
          : bytes,
      sha256: confirmation == SaveConfirmation.systemConfirmed
          ? null
          : await fileSha256(source),
    );
  }

  @override
  Future<FileActionOutcome> share({
    required File source,
    required String mime,
    required String attempt,
  }) async {
    shareCount++;
    await onShare?.call();
    return shareOutcome;
  }

  @override
  Future<SaveCheck> checkSave({
    required File source,
    required String attempt,
    required int bytes,
    required String sha256,
  }) async {
    checkCount++;
    await onCheck?.call();
    return SaveCheck(
      checkStatus,
      destination: destination,
      bytes: bytes,
      sha256: sha256,
    );
  }

  @override
  Future<void> cancel(String attempt) async {
    canceledAttempt = attempt;
  }
}

/// The session fixture uses fake native engines for both encode and previews.
class TestThumbnailGenerator extends ResultThumbnailGenerator {
  @override
  Future<Uint8List> generateInput(
    File input,
    File output,
    bool Function() current,
  ) async => throw const MediaFailure(MediaError.unsupportedEncoder);
  @override
  Future<Uint8List> generate(
    ResultArtifact artifact,
    File output,
    bool Function() current,
  ) async => throw const MediaFailure(MediaError.unsupportedEncoder);
  @override
  Future<void> cancel() async {}
}
