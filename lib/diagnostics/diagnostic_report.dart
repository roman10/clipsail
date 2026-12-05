import 'dart:convert';

import 'package:flutter/services.dart';

import '../jobs/job_record.dart';
import '../media/media_types.dart';

/// Only numeric version fields cross into the generated report. Never include
/// operatingSystemVersion, model/name/serial, paths or native build output.
class DiagnosticEnvironment {
  const DiagnosticEnvironment(
    this.platform,
    this.osVersion,
    this.appVersion,
    this.appBuild, {
    this.apiLevel,
  });
  final String platform, osVersion, appVersion, appBuild;
  final int? apiLevel;
  static String version(Object? value) =>
      value is String &&
          RegExp(r'^n?\d+(?:\.\d+){0,3}$').hasMatch(value) &&
          value.length <= 32
      ? value
      : 'unavailable';
  factory DiagnosticEnvironment.fromNative(
    String platform,
    Map<dynamic, dynamic> native,
  ) => DiagnosticEnvironment(
    platform == 'android' || platform == 'ios' ? platform : 'unavailable',
    version(native['osVersion']),
    version(native['appVersion']),
    version(native['appBuild']),
    apiLevel:
        platform == 'android' &&
            native['apiLevel'] is int &&
            native['apiLevel'] > 0 &&
            native['apiLevel'] < 1000
        ? native['apiLevel'] as int
        : null,
  );
  static Future<DiagnosticEnvironment> fetch(String platform) async {
    try {
      final values = await const MethodChannel('video_converter/media_platform')
          .invokeMapMethod<dynamic, dynamic>('diagnosticEnvironment');
      return DiagnosticEnvironment.fromNative(platform, values ?? {});
    } catch (_) {
      return DiagnosticEnvironment.fromNative(platform, {});
    }
  }
}

class DiagnosticReport {
  static const maxBytes = 65536;
  static const _encoders = [
    'aac',
    'libmp3lame',
    'pcm_s16le',
    'h264_mediacodec',
    'h264_videotoolbox',
  ];

  /// Deliberately whitelist typed facts instead of serializing JobRecord,
  /// MediaInfo, exceptions, commands or the native capability listing.
  static String build(
    DiagnosticEnvironment environment,
    EngineInfo? engine,
    Iterable<JobRecord> jobs,
  ) {
    // Capacity is used only for local admission. Keep both the measurements and
    // capacity-derived failure summaries out of exported diagnostics (E174.1).
    final snapshot = jobs
        .where(
          (job) =>
              ![
                'insufficientStorage',
                'storageUnavailable',
              ].contains(job.error?.name) &&
              ![
                'insufficientStorage',
                'storageUnavailable',
              ].contains(job.exportError?.name),
        )
        .toList();
    Map<String, int> counts(Iterable<String> values) {
      final result = <String, int>{};
      for (final value in values) {
        result[value] = ((result[value] ?? 0) + 1).clamp(0, 100000);
      }
      return result;
    }

    return const JsonEncoder.withIndent('  ').convert({
      'schemaVersion': 1,
      'app': {
        'version': DiagnosticEnvironment.version(environment.appVersion),
        'build': DiagnosticEnvironment.version(environment.appBuild),
      },
      'device': {
        'platform': ['android', 'ios'].contains(environment.platform)
            ? environment.platform
            : 'unavailable',
        'osVersion': DiagnosticEnvironment.version(environment.osVersion),
        if (environment.apiLevel case final int api when api > 0 && api < 1000)
          'apiLevel': api,
      },
      'engine': engine == null
          ? {'status': 'unavailable'}
          : {
              'status': 'initialized',
              'ffmpegVersion': DiagnosticEnvironment.version(
                engine.ffmpegVersion,
              ),
              'wrapperVersion': DiagnosticEnvironment.version(
                engine.wrapperVersion,
              ),
              'localOnlyBuild': engine.localOnlyBuild,
              'inputProtocols': [
                'file',
                'pipe',
              ].where(engine.inputProtocols.contains).toList(),
              'compiledEncoders': {
                for (final encoder in _encoders)
                  encoder: engine.encoders.contains(encoder),
              },
            },
      'operations': {
        'types': counts(snapshot.map((job) => job.request.operation.name)),
        'states': counts(snapshot.map((job) => job.state.name)),
        'errors': counts(
          snapshot
              .where((job) => job.error != null)
              .map((job) => job.error!.name),
        ),
        'exportStates': counts(snapshot.map((job) => job.exportState.name)),
        'exportErrors': counts(
          snapshot
              .where((job) => job.exportError != null)
              .map((job) => job.exportError!.name),
        ),
        'cleanupWarnings': snapshot
            .where((job) => job.exportCleanupPending)
            .length
            .clamp(0, 100000),
      },
    });
  }

  /// Validation never rewrites text: the displayed bytes are the exported bytes.
  static List<int> reviewedBytes(String text) {
    final bytes = utf8.encode(text);
    if (bytes.isEmpty ||
        bytes.length > maxBytes ||
        jsonDecode(text) is! Map<String, dynamic>) {
      throw const FormatException(
        'Report must be a JSON object of at most 64 KiB.',
      );
    }
    return bytes;
  }

  static String removeSection(String text, String key) {
    if (!['device', 'operations'].contains(key)) {
      throw const FormatException('Unknown section');
    }
    reviewedBytes(text);
    final values = jsonDecode(text) as Map<String, dynamic>;
    values.remove(key);
    return const JsonEncoder.withIndent('  ').convert(values);
  }
}
