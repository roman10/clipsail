import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'ffmpeg_runtime.dart';
import 'hdr_tone_map.dart';
import 'media_types.dart';
import 'result_artifact.dart';
import '../storage/result_thumbnail_store.dart';
import '../storage/storage_budget.dart';

/// A single derived result frame; caller owns the session lease and scratch.
class ResultThumbnailGenerator {
  ResultThumbnailGenerator({NativeMediaRuntime? runtime})
    : _runtime = runtime ?? FfmpegRuntime();
  final NativeMediaRuntime _runtime;
  bool _canceled = false;
  Future<void>? _canceling;
  Future<void> cancel() {
    _canceled = true;
    return _canceling ??= _runtime.cancel();
  }

  void _check(bool Function() current) {
    if (_canceled || !current()) throw const MediaFailure(MediaError.canceled);
  }

  Future<Uint8List> generate(
    ResultArtifact artifact,
    File output,
    bool Function() current,
  ) => _generate(artifact.result.file, artifact.result.media, output, current);

  /// Caller must verify the staged receipt, retention and job identity while
  /// holding the same app owner before and after this bounded native read.
  Future<Uint8List> generateInput(
    File input,
    File output,
    bool Function() current,
  ) => _generate(input, null, output, current);

  Future<Uint8List> _generate(
    File input,
    MediaInfo? verifiedMedia,
    File output,
    bool Function() current,
  ) async {
    _canceled = false;
    _canceling = null;
    _runtime.beginOperation();
    StorageWatch? watch;
    final deadline = Timer(const Duration(seconds: 5), () => cancel().ignore());
    try {
      _check(current);
      StorageBudget.require(
        await _runtime.availableBytes(output.parent),
        StorageBudget.reserveBytes +
            ResultThumbnailStore.maximumScratchBytes +
            ResultThumbnailStore.maximumEntryBytes,
      );
      final capabilities = await _runtime.initialize();
      _check(current);
      if (!capabilities.encoders.contains('mjpeg')) {
        throw const MediaFailure(MediaError.unsupportedEncoder);
      }
      final media = verifiedMedia ?? await _runtime.probe(input.path);
      _check(current);
      final video = media.video;
      if (video == null) throw const MediaFailure(MediaError.noVideo);
      final scale = math.min(
        1.0,
        ResultThumbnailStore.maximumEdge /
            math.max(video.displayWidth, video.displayHeight),
      );
      final width = math.max(2, (video.displayWidth * scale / 2).floor() * 2);
      final height = math.max(2, (video.displayHeight * scale / 2).floor() * 2);
      watch = StorageWatch(
        available: () => _runtime.availableBytes(output.parent),
        cancel: cancel,
      );
      await watch.check();
      _check(current);
      watch.start();
      final result = await _runtime.execute([
        '-hide_banner',
        '-nostdin',
        '-v',
        'error',
        '-n',
        '-i',
        input.path,
        '-map',
        '0:v:0',
        '-an',
        '-sn',
        '-dn',
        '-frames:v',
        '1',
        '-vf',
        [
          'scale=$width:$height',
          ...HdrToneMap.filters(video),
          'setsar=1',
        ].join(','),
        '-map_metadata',
        '-1',
        '-map_chapters',
        '-1',
        '-c:v',
        'mjpeg',
        '-threads',
        '1',
        '-q:v',
        '6',
        '-fs',
        '${ResultThumbnailStore.maximumImageBytes}',
        '-f',
        'image2',
        output.path,
      ]);
      _check(current);
      if (watch.failure != null) throw MediaFailure(watch.failure!);
      if (result.code != 0 ||
          await FileSystemEntity.type(output.path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw const MediaFailure(MediaError.processingFailed);
      }
      final handle = await output.open();
      try {
        final image = await handle.read(
          ResultThumbnailStore.maximumImageBytes + 1,
        );
        ResultThumbnailStore.validateImage(image);
        _check(current);
        return image;
      } finally {
        await handle.close();
      }
    } finally {
      deadline.cancel();
      try {
        await watch?.close();
        await _canceling;
      } finally {
        await _runtime.clear();
      }
    }
  }
}
