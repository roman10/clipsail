import 'dart:io';
import 'dart:typed_data';
import 'dart:math' as math;

import 'ffmpeg_runtime.dart';
import 'hdr_tone_map.dart';
import 'launch_limits.dart';
import 'media_edits.dart';
import 'media_types.dart';
import '../storage/storage_budget.dart';

/// Ephemeral source previews. Call under the session's app-tools/input lease.
/// The caller owns the returned bounded JPEG bytes; no persistent cache is made.
class MediaFilmstrip {
  MediaFilmstrip({NativeMediaRuntime? runtime})
    : _runtime = runtime ?? FfmpegRuntime();
  final NativeMediaRuntime _runtime;
  static const frameCount = 6;
  static const maximumEdge = 160;
  static const maximumFrameBytes = 128 * 1024;

  Future<List<Uint8List>> extract({
    required File input,
    required Directory temporaryRoot,
  }) async {
    Directory? pending;
    _runtime.beginOperation();
    try {
      final capabilities = await _runtime.initialize();
      if (!capabilities.encoders.contains('mjpeg')) {
        throw const MediaFailure(MediaError.unsupportedEncoder);
      }
      final source = await _runtime.probe(input.path);
      if (source.video == null) throw const MediaFailure(MediaError.noVideo);
      LaunchLimits.check(source, bytes: await input.length());
      final video = source.video!;
      final scale = math.min(
        1.0,
        maximumEdge / math.max(video.displayWidth, video.displayHeight),
      );
      final width = math.max(2, (video.displayWidth * scale / 2).floor() * 2);
      final height = math.max(2, (video.displayHeight * scale / 2).floor() * 2);
      if (await FileSystemEntity.type(temporaryRoot.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      StorageBudget.require(
        await _runtime.availableBytes(temporaryRoot),
        StorageBudget.reserveBytes + frameCount * maximumFrameBytes,
      );
      pending = await temporaryRoot.createTemp('clipsail-filmstrip-');
      final frames = <Uint8List>[];
      for (var i = 0; i < frameCount; i++) {
        // Avoid the final endpoint, which need not contain a decodable frame.
        final at = Duration(
          microseconds: source.duration.inMicroseconds * i ~/ frameCount,
        );
        final output = File('${pending.path}/frame-$i.jpg');
        final result = await _runtime.execute([
          '-hide_banner',
          '-nostdin',
          '-v',
          'error',
          '-n',
          '-ss',
          mediaTimestamp(at),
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
          '-q:v',
          '4',
          '-f',
          'image2',
          output.path,
        ]);
        if (result.code != 0 ||
            await FileSystemEntity.type(output.path, followLinks: false) !=
                FileSystemEntityType.file) {
          throw const MediaFailure(MediaError.processingFailed);
        }
        final handle = await output.open();
        try {
          final bytes = await handle.read(maximumFrameBytes + 1);
          if (bytes.length < 4 ||
              bytes.length > maximumFrameBytes ||
              bytes[0] != 0xff ||
              bytes[1] != 0xd8 ||
              bytes[bytes.length - 2] != 0xff ||
              bytes.last != 0xd9) {
            throw const MediaFailure(MediaError.validationFailed);
          }
          frames.add(bytes);
        } finally {
          await handle.close();
        }
      }
      return List.unmodifiable(frames);
    } on FileSystemException catch (error) {
      if (isDiskFull(error)) {
        throw const MediaFailure(MediaError.insufficientStorage);
      }
      rethrow;
    } finally {
      try {
        if (pending != null && await pending.exists()) {
          await pending.delete(recursive: true);
        }
      } finally {
        await _runtime.clear();
      }
    }
  }
}
