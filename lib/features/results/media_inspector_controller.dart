import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../media/media_info.dart';
import '../../media/result_artifact.dart';

enum OriginalDetailsState { waiting, checking, available, unavailable, busy }

/// Read-only metadata for one reviewed result. The application lease excludes
/// import/encode/expiry/deletion while probing its retained private original.
class MediaInspectorController extends ChangeNotifier {
  MediaInspectorController(
    this.session,
    this.jobId, {
    required this.reviewed,
    this.oversized = false,
    this.queueOrigin = false,
  }) : output = queueOrigin ? null : reviewed;

  final ConverterSession session;
  final String jobId;
  final ResultArtifact reviewed;
  final bool oversized;
  final bool queueOrigin;
  ResultArtifact? output;
  MediaInfo? original;
  int? originalBytes;
  OriginalDetailsState originalState = OriginalDetailsState.waiting;
  bool loading = false;
  String? outputError;
  bool _disposed = false;

  bool _sameResult(ResultArtifact current) =>
      current.resultSha256 == reviewed.resultSha256 &&
      current.result.file.path == reviewed.result.file.path &&
      jsonEncode(current.request) == jsonEncode(reviewed.request) &&
      jsonEncode(current.result.media.toJson()) ==
          jsonEncode(reviewed.result.media.toJson()) &&
      current.result.bytes == reviewed.result.bytes &&
      current.sourceSha256 == reviewed.sourceSha256 &&
      current.sourceBytes == reviewed.sourceBytes;

  Future<ResultArtifact> _readOutput() async {
    // JobController.readResult may recover/mutate an invalid job. Inspection
    // intentionally uses the existing read-only store verifier instead.
    final job = await session.jobs.store.load(jobId);
    if (job.id != jobId || (!oversized && job.state != JobState.completed)) {
      throw StateError('Result is unavailable');
    }
    final artifact = oversized
        ? await session.jobs.store.oversizedArtifact(job)
        : await session.jobs.store.artifact(job);
    if (artifact == null || !_sameResult(artifact)) {
      throw StateError('Reviewed result changed');
    }
    return artifact;
  }

  Future<void> load() async {
    if (loading || _disposed) return;
    original = null;
    originalBytes = null;
    if (queueOrigin && session.isBusy && !oversized) {
      loading = true;
      output = null;
      outputError = null;
      originalState = OriginalDetailsState.busy;
      _changed();
      try {
        final verified = await session.readCompletedResultMetadata(
          jobId,
          current: () => !_disposed,
        );
        if (!_sameResult(verified)) throw StateError('Reviewed result changed');
        if (!_disposed) output = verified;
      } catch (_) {
        outputError =
            'This result could not be verified. Its files were retained.';
      } finally {
        loading = false;
        _changed();
      }
      return;
    }
    if (session.isBusy) {
      originalState = OriginalDetailsState.busy;
      _changed();
      return;
    }
    loading = true;
    originalState = OriginalDetailsState.checking;
    outputError = null;
    _changed();
    try {
      // withAppTools acquires synchronously; a skipped callback grants no probe.
      var entered = false;
      await session.withAppTools(() async {
        entered = true;
        final verified = await _readOutput();
        if (!_sameResult(verified)) throw StateError('Reviewed result changed');
        output = verified;
        final job = await session.jobs.store.load(jobId);
        MediaInfo? probed;
        int? bytes;
        try {
          if (job.sourceSha256 != verified.sourceSha256 ||
              job.sourceBytes != verified.sourceBytes) {
            throw StateError('Original identity unavailable');
          }
          final attempt = RegExp(
            r'^inputs/import-([A-Za-z0-9-]{8,120})/source\.media$',
          ).firstMatch(job.inputPath)?.group(1);
          if (attempt == null) throw StateError('No retained private original');
          final before = await session.inputs.store.read(attempt);
          if (before.sha256 != job.sourceSha256 ||
              before.bytes != job.sourceBytes) {
            throw StateError('Original identity changed');
          }
          probed = await session.engine.probe(before.file.path);
          // A successful probe does not authorize displaying metadata for bytes
          // that changed during native inspection, or an expired receipt.
          final after = await session.inputs.store.read(attempt);
          final currentJob = await session.jobs.store.load(jobId);
          if (after.sha256 != before.sha256 ||
              after.bytes != before.bytes ||
              after.file.path != before.file.path ||
              currentJob.inputPath != job.inputPath ||
              currentJob.sourceSha256 != job.sourceSha256 ||
              currentJob.sourceBytes != job.sourceBytes) {
            throw StateError('Original binding changed');
          }
          bytes = after.bytes;
        } catch (_) {
          probed = null;
          bytes = null;
        }
        // Preserve output access when the original is gone, but never publish
        // inspection against a result deleted/replaced during the async probe.
        final latest = await _readOutput();
        if (!_sameResult(latest)) throw StateError('Reviewed result changed');
        if (_disposed) return;
        output = latest;
        original = probed;
        originalBytes = bytes;
        originalState = probed == null
            ? OriginalDetailsState.unavailable
            : OriginalDetailsState.available;
      });
      if (!entered) originalState = OriginalDetailsState.busy;
    } catch (_) {
      output = null;
      original = null;
      originalBytes = null;
      originalState = OriginalDetailsState.unavailable;
      outputError =
          'This result could not be verified. Its files were retained.';
    } finally {
      loading = false;
      _changed();
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
