import 'dart:io';

import 'package:path/path.dart' as p;

import 'ffmpeg_runtime.dart';
import 'compression_sample.dart';
import '../storage/compression_sample_store.dart';
import 'media_engine.dart';
import 'result_artifact.dart';
import '../storage/storage_budget.dart';

class FfmpegMediaEngine implements MediaEngine, CompressionSampleEngine {
  FfmpegMediaEngine({NativeMediaRuntime? runtime})
    : _runtime = runtime ?? FfmpegRuntime();
  final NativeMediaRuntime _runtime;
  Future<EngineInfo>? _initialization;
  bool _busy = false;
  bool _cancelRequested = false;
  @override
  Future<EngineInfo> initialize() => _initialization ??= _runtime.initialize();
  Future<T> _exclusive<T>(Future<T> Function() action) async {
    if (_busy) throw const MediaFailure(MediaError.busy);
    _busy = true;
    _cancelRequested = false;
    _runtime.beginOperation();
    try {
      await initialize();
      _checkCanceled();
      return await action();
    } on FileSystemException catch (error) {
      if (isDiskFull(error)) {
        throw const MediaFailure(MediaError.insufficientStorage);
      }
      rethrow;
    } finally {
      try {
        await _runtime.clear();
      } finally {
        _busy = false;
      }
    }
  }

  @override
  Future<MediaInfo> probe(String path) =>
      _exclusive(() => _runtime.probe(path));

  @override
  Future<ConversionResult> extractAudio({
    required File input,
    required Directory outputDirectory,
    required AudioTarget target,
    MediaEdits edits = const MediaEdits(),
    AudioSettings? settings,
    void Function(double)? onProgress,
    void Function(MediaStage)? onStage,
  }) => _exclusive(() async {
    final clock = Stopwatch()..start();
    onStage?.call(MediaStage.inspecting);
    final source = await _runtime.probe(input.path);
    _checkCanceled();
    if (!source.hasAudio) throw const MediaFailure(MediaError.noAudio);
    if (!(await initialize()).encoders.contains(target.encoder)) {
      throw const MediaFailure(MediaError.unsupportedEncoder);
    }
    if (settings != null && settings.target != target) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    settings?.validateFor(source);
    final selectedEdits = settings?.edits ?? edits;
    selectedEdits.validateFor(source, audioOnly: true);
    final duration = selectedEdits.outputDuration(source.duration);
    final audioBitrate =
        settings?.estimatedBitrate ??
        (target == AudioTarget.wav ? 1536000 : 128000);
    await outputDirectory.create(recursive: true);
    await _admit(
      outputDirectory,
      StorageBudget.conversionBytes(duration, audioBitrate),
    );
    final directory = await outputDirectory.createTemp('pending-');
    try {
      final partial = File(
        p.join(directory.path, 'result.partial.${target.extension}'),
      );
      onStage?.call(MediaStage.processing);
      final native = await _execute(
        audioArguments(
          input.path,
          partial.path,
          target,
          edits: selectedEdits,
          settings: settings,
        ),
        directory: directory,
        requiredBytes: StorageBudget.conversionBytes(duration, audioBitrate),
        duration: duration,
        onProgress: onProgress,
      );
      _checkCanceled();
      if (native.code != 0) {
        throw const MediaFailure(MediaError.processingFailed);
      }
      onStage?.call(MediaStage.validating);
      final actual = await _probeOutput(partial);
      validateAudioInfo(
        source,
        actual,
        target,
        edits: selectedEdits,
        settings: settings,
      );
      final bytes = await partial.length();
      if (bytes <= 0) throw const MediaFailure(MediaError.validationFailed);
      await _decode(partial, ['0:a:0']);
      _checkCanceled();
      final result = await partial.rename(
        p.join(directory.path, 'result.${target.extension}'),
      );
      await _admit(directory, StorageBudget.reserveBytes);
      final published = await ResultArtifact.publish(
        pending: directory,
        file: result,
        source: input,
        request: {
          if (settings != null) 'audioSettings': settings.toJson(),
          if (settings == null && !selectedEdits.isIdentity)
            'edits': selectedEdits.toJson(),
          'operation': 'audio',
          'audioTarget': target.name,
          'videoSettings': null,
        },
        media: actual,
        bytes: bytes,
        attempts: 1,
        encoder: target.encoder,
        elapsed: clock.elapsed,
        checkCanceled: _checkCanceled,
      );
      onProgress?.call(1);
      return published;
    } catch (_) {
      await _remove(directory);
      rethrow;
    }
  });

  @override
  Future<ConversionResult> convertVideo({
    required File input,
    required Directory outputDirectory,
    VideoSettings settings = const VideoSettings(),
    void Function(double)? onProgress,
    void Function(MediaStage)? onStage,
  }) => _exclusive(() async {
    final clock = Stopwatch()..start();
    onStage?.call(MediaStage.inspecting);
    final source = await _runtime.probe(input.path);
    _checkCanceled();
    onStage?.call(MediaStage.planning);
    final encoder =
        settings.encoder ??
        (Platform.isAndroid
            ? VideoEncoder.mediaCodec
            : VideoEncoder.videoToolbox);
    final plan = VideoPlan.create(source, settings, encoder);
    if (!(await initialize()).encoders.contains(encoder.name)) {
      throw const MediaFailure(MediaError.unsupportedEncoder);
    }
    await outputDirectory.create(recursive: true);
    await _admit(
      outputDirectory,
      StorageBudget.conversionBytes(
        plan.duration,
        plan.videoBitrate + plan.audioBitrate,
        payloadFactor: StorageBudget.videoPayloadFactor,
      ),
    );
    final directory = await outputDirectory.createTemp('pending-');
    try {
      final partial = File(p.join(directory.path, 'result.partial.mp4'));
      var bitrate = plan.videoBitrate;
      for (
        var attempt = 1;
        attempt <= (settings.targetBytes == null ? 1 : 2);
        attempt++
      ) {
        _checkCanceled();
        onStage?.call(MediaStage.processing);
        final native = await _execute(
          videoArguments(input.path, partial.path, plan, bitrate: bitrate),
          directory: directory,
          requiredBytes: StorageBudget.conversionBytes(
            plan.duration,
            bitrate + plan.audioBitrate,
            payloadFactor: StorageBudget.videoPayloadFactor,
          ),
          duration: plan.duration,
          onProgress: onProgress,
        );
        _checkCanceled();
        if (native.code != 0) {
          final encoderFailed = [
            'MediaCodec configure failed',
            'cannot create compression session',
            'Error while opening encoder',
            'Could not find encoder',
          ].any(native.output.contains);
          throw MediaFailure(
            encoderFailed
                ? MediaError.encoderUnavailable
                : MediaError.processingFailed,
          );
        }
        onStage?.call(MediaStage.validating);
        final actual = await _probeOutput(partial);
        _checkCanceled();
        validateVideoInfo(source, actual, plan);
        final bytes = await partial.length();
        if (bytes <= 0) throw const MediaFailure(MediaError.validationFailed);
        final cap = settings.targetBytes;
        var oversized = false;
        if (cap != null && bytes > cap) {
          oversized = attempt == 2;
          if (!oversized) {
            try {
              bitrate = plan.correctionBitrate(bytes, bitrate);
            } on MediaFailure catch (failure) {
              if (failure.code != MediaError.targetUnreachable) rethrow;
              oversized = true;
            }
            if (!oversized) {
              await partial.delete();
              onStage?.call(MediaStage.correction);
              continue;
            }
          }
          if (!settings.retainOversized) {
            throw const MediaFailure(MediaError.targetUnreachable);
          }
        }
        await _decode(partial, ['0:v:0', if (plan.audioBitrate > 0) '0:a:0']);
        _checkCanceled();
        final result = await partial.rename(
          p.join(directory.path, 'result.mp4'),
        );
        await _admit(directory, StorageBudget.reserveBytes);
        final published = await ResultArtifact.publish(
          disposition: oversized
              ? ArtifactDisposition.oversized
              : ArtifactDisposition.completed,
          pending: directory,
          file: result,
          source: input,
          request: {
            'operation': 'video',
            'audioTarget': null,
            'videoSettings': settings.toJson(),
          },
          media: actual,
          bytes: bytes,
          attempts: attempt,
          encoder: encoder.name,
          elapsed: clock.elapsed,
          checkCanceled: _checkCanceled,
        );
        if (oversized) throw const MediaFailure(MediaError.targetUnreachable);
        onProgress?.call(1);
        return published;
      }
      throw const MediaFailure(MediaError.targetUnreachable);
    } catch (_) {
      await _remove(directory);
      rethrow;
    }
  });

  @override
  Future<CompressionSampleOutput> generateCompressionSample({
    required File input,
    required Directory ownedDirectory,
    required CompressionSamplePlan plan,
    void Function(double)? onProgress,
    void Function(MediaStage)? onStage,
  }) => _exclusive(() async {
    await CompressionSampleStore.verifyOwned(ownedDirectory);
    onStage?.call(MediaStage.inspecting);
    final source = await _runtime.probe(input.path);
    _checkCanceled();
    plan.validateSource(source);
    final capabilities = await initialize();
    if (!capabilities.encoders.contains(plan.video.encoder.name) ||
        plan.video.audioBitrate > 0 && !capabilities.encoders.contains('aac')) {
      throw const MediaFailure(MediaError.unsupportedEncoder);
    }
    final partial = File(
      p.join(ownedDirectory.path, CompressionSampleStore.partialName),
    );
    final output = File(
      p.join(ownedDirectory.path, CompressionSampleStore.outputName),
    );
    if (await FileSystemEntity.type(partial.path, followLinks: false) !=
            FileSystemEntityType.notFound ||
        await FileSystemEntity.type(output.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw const MediaFailure(MediaError.busy);
    }
    final arguments = videoArguments(input.path, partial.path, plan.video);
    arguments.insertAll(arguments.length - 1, [
      '-fs',
      '${CompressionSamplePlan.maxPayloadBytes}',
    ]);
    onStage?.call(MediaStage.processing);
    final native = await _execute(
      arguments,
      directory: ownedDirectory,
      requiredBytes:
          2 * CompressionSamplePlan.maxPayloadBytes +
          StorageBudget.reserveBytes,
      duration: plan.duration,
      onProgress: onProgress,
    );
    _checkCanceled();
    if (native.code != 0) {
      throw const MediaFailure(MediaError.processingFailed);
    }
    onStage?.call(MediaStage.validating);
    await CompressionSampleStore.verifyOwned(ownedDirectory);
    final bytes = await partial.length();
    if (bytes <= 0 || bytes > CompressionSamplePlan.maxPayloadBytes) {
      throw const MediaFailure(MediaError.validationFailed);
    }
    final actual = await _probeOutput(partial);
    validateVideoInfo(source, actual, plan.video);
    await _decode(partial, ['0:v:0', if (plan.video.audioBitrate > 0) '0:a:0']);
    _checkCanceled();
    final digest = await fileSha256(partial);
    _checkCanceled();
    await partial.rename(output.path);
    onProgress?.call(1);
    return CompressionSampleOutput(
      file: output,
      media: actual,
      bytes: bytes,
      sha256: digest,
    );
  });

  Future<void> _admit(Directory directory, int required) async {
    StorageBudget.require(await _runtime.availableBytes(directory), required);
    _checkCanceled();
  }

  Future<NativeCommandResult> _execute(
    List<String> arguments, {
    required Directory directory,
    required int requiredBytes,
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    await _admit(directory, requiredBytes);
    final watch = StorageWatch(
      available: () => _runtime.availableBytes(directory),
      cancel: _runtime.cancel,
    )..start();
    NativeCommandResult? result;
    Object? failure;
    StackTrace? trace;
    try {
      result = await _runtime.execute(
        arguments,
        duration: duration,
        onProgress: onProgress,
      );
    } catch (error, stack) {
      failure = error;
      trace = stack;
    } finally {
      await watch.close();
    }
    _checkCanceled();
    if (watch.failure case final code?) throw MediaFailure(code);
    if (failure != null) Error.throwWithStackTrace(failure, trace!);
    final native = result!;
    // FFmpeg's raw output remains memory-only. Match a failed write diagnostic,
    // never a generic filename containing an out-of-space phrase.
    if (native.code != 0 &&
        (native.code == -28 ||
            native.output
                .split('\n')
                .any(
                  (line) => RegExp(
                    r'(?:Error (?:writing|closing|opening|submitting|muxing)|av_interleaved_write_frame)[^\n]*: No space left on device\s*$',
                  ).hasMatch(line),
                ))) {
      throw const MediaFailure(MediaError.insufficientStorage);
    }
    return native;
  }

  Future<MediaInfo> _probeOutput(File file) async {
    try {
      return await _runtime.probe(file.path);
    } on MediaFailure catch (error) {
      if (error.code == MediaError.canceled) rethrow;
      throw const MediaFailure(MediaError.validationFailed);
    }
  }

  Future<void> _decode(File file, List<String> maps) async {
    final result = await _execute(
      [
        '-hide_banner',
        '-nostdin',
        '-v',
        'error',
        '-xerror',
        '-threads',
        '4',
        '-i',
        file.path,
        for (final map in maps) ...['-map', map],
        '-f',
        'null',
        '-',
      ],
      directory: file.parent,
      requiredBytes: StorageBudget.reserveBytes,
    );
    _checkCanceled();
    if (result.code != 0) throw const MediaFailure(MediaError.validationFailed);
  }

  Future<void> _remove(Directory directory) async {
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  void _checkCanceled() {
    if (_cancelRequested) throw const MediaFailure(MediaError.canceled);
  }

  @override
  Future<void> cancel() async {
    _cancelRequested = true;
    await _runtime.cancel();
  }
}
