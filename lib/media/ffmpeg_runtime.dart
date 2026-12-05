import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'package:ffmpeg_kit_next_flutter/abstract_session.dart';
import 'package:ffmpeg_kit_next_flutter/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_next_flutter/ffmpeg_kit_config.dart';
import 'package:ffmpeg_kit_next_flutter/ffmpeg_session.dart';
import 'package:ffmpeg_kit_next_flutter/ffprobe_kit.dart';
import 'package:ffmpeg_kit_next_flutter/ffprobe_session.dart';
import 'package:ffmpeg_kit_next_flutter/log_redirection_strategy.dart';
import 'package:ffmpeg_kit_next_flutter/packages.dart';

import 'iso_protection.dart';
import 'local_input_policy.dart';
import 'media_types.dart';

class NativeCommandResult {
  const NativeCommandResult(this.code, [this.output = '']);
  final int code;

  /// Kept in memory only. Never put this in routine diagnostics or the UI.
  final String output;
}

abstract interface class NativeMediaRuntime {
  Future<EngineInfo> initialize();
  void beginOperation();
  Future<int> availableBytes(Directory directory);
  Future<MediaInfo> probe(String path);
  Future<NativeCommandResult> execute(
    List<String> arguments, {
    Duration? duration,
    void Function(double)? onProgress,
  });
  Future<void> cancel();
  Future<void> clear();
}

class FfmpegRuntime implements NativeMediaRuntime {
  int? _sessionId;
  bool _canceled = false;
  @override
  void beginOperation() {
    _canceled = false;
  }

  @override
  Future<int> availableBytes(Directory directory) async {
    try {
      final bytes = await const MethodChannel('video_converter/media_platform')
          .invokeMethod<int>('storageCapacity', {'path': directory.path});
      if (bytes == null || bytes < 0) throw const FormatException();
      return bytes;
    } catch (_) {
      throw const MediaFailure(MediaError.storageUnavailable);
    }
  }

  @override
  Future<EngineInfo> initialize() async {
    FFmpegKitConfig.setLogRedirectionStrategy(
      LogRedirectionStrategy.neverPrintLogs,
    );
    await FFmpegKitConfig.setSessionHistorySize(8);
    try {
      final listing = await execute(['-hide_banner', '-encoders']);
      if (listing.code != 0) {
        throw const MediaFailure(MediaError.processingFailed);
      }
      final encoders = parseEncoderListing(listing.output);
      final configuration = await execute(['-hide_banner', '-buildconf']);
      final protocols = await execute(['-hide_banner', '-protocols']);
      final inputProtocols = LocalInputPolicy.inputProtocols(protocols.output);
      if (configuration.code != 0 ||
          protocols.code != 0 ||
          !LocalInputPolicy.localOnlyBuild(
            configuration.output,
            inputProtocols,
          )) {
        throw const MediaFailure(MediaError.processingFailed);
      }
      return EngineInfo(
        ffmpegVersion: await FFmpegKitConfig.getFFmpegVersion() ?? 'unknown',
        wrapperVersion: await FFmpegKitConfig.getVersion(),
        encoders: Set.unmodifiable(encoders),
        externalLibraries: await Packages.getExternalLibraries(),
        localOnlyBuild: true,
        inputProtocols: Set.unmodifiable(inputProtocols),
      );
    } finally {
      // Capability output includes native build paths; retain only parsed facts.
      await clear();
    }
  }

  /// Parse encoder rows without treating the V/A/S legend's "=" as a codec.
  /// Keep real native names verbatim; the durable product snapshot separately
  /// projects this full runtime inventory to the encoders the app can admit.
  static Set<String> parseEncoderListing(String listing) {
    final encoders = <String>{};
    final row = RegExp(r'^\s*[VAS][A-Z.]{5}\s+(\S+)\s');
    for (final line in listing.split('\n')) {
      final name = row.firstMatch(line)?.group(1);
      if (name != null && name != '=') encoders.add(name);
    }
    return Set.unmodifiable(encoders);
  }

  @override
  Future<MediaInfo> probe(String path) async {
    path = await LocalInputPolicy.file(path);
    final file = File(path);
    if (!await file.exists()) {
      throw const MediaFailure(MediaError.inputUnavailable);
    }
    if (await isProtectedIsoMedia(file)) {
      throw const MediaFailure(MediaError.protectedMedia);
    }
    final session = await _wait<FFprobeSession>(
      (complete) => FFprobeKit.executeWithArgumentsAsync([
        '-v',
        'error',
        '-hide_banner',
        '-print_format',
        'json',
        '-show_entries',
        'format=format_name,duration:stream=codec_type,codec_name,codec_tag_string,width,height,sample_rate,channels,pix_fmt,color_transfer,color_primaries,avg_frame_rate,r_frame_rate,sample_aspect_ratio:stream_side_data:stream_disposition=attached_pic:stream_tags=rotate,enc_key_id',
        ...LocalInputPolicy.options,
        '-i',
        path,
      ], complete),
    );
    final code = (await session.getReturnCode())?.getValue();
    if (_canceled || code == 255) throw const MediaFailure(MediaError.canceled);
    if (code != 0) throw const MediaFailure(MediaError.invalidMedia);
    try {
      final result = MediaInfo.fromProbe(
        jsonDecode(await session.getOutput() ?? '') as Map<String, dynamic>,
      );
      if (result.isProtected) {
        throw const MediaFailure(MediaError.protectedMedia);
      }
      return result;
    } on FormatException {
      throw const MediaFailure(MediaError.invalidMedia);
    }
  }

  @override
  Future<NativeCommandResult> execute(
    List<String> arguments, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    arguments = await LocalInputPolicy.command(arguments);
    final session = await _wait<FFmpegSession>(
      (complete) => FFmpegKit.executeWithArgumentsAsync(
        arguments,
        complete,
        null,
        (stats) {
          if (duration != null && duration.inMilliseconds > 0) {
            onProgress?.call(
              (stats.getTime() / duration.inMilliseconds).clamp(0, .99),
            );
          }
        },
      ),
    );
    final code = (await session.getReturnCode())?.getValue() ?? -1;
    if (_canceled || code == 255) throw const MediaFailure(MediaError.canceled);
    return NativeCommandResult(code, await session.getOutput() ?? '');
  }

  Future<T> _wait<T extends AbstractSession>(
    Future<T> Function(void Function(T)) start,
  ) async {
    if (_canceled) throw const MediaFailure(MediaError.canceled);
    final done = Completer<T>();
    final session = await start(done.complete);
    _sessionId = session.getSessionId();
    if (_canceled && _sessionId != null) await FFmpegKit.cancel(_sessionId);
    try {
      return await done.future;
    } finally {
      _sessionId = null;
    }
  }

  @override
  Future<void> cancel() async {
    _canceled = true;
    final id = _sessionId;
    if (id != null) await FFmpegKit.cancel(id);
  }

  @override
  Future<void> clear() => FFmpegKitConfig.clearSessions();
}
