import 'dart:convert';
import 'dart:typed_data';

import '../../jobs/job_record.dart';
import '../thumbnails/job_thumbnail_cache.dart';

/// Library and Result previews of verified video results. List and grid
/// layouts both show previews; at most 32 current rows are retained.
class LibraryThumbnailController extends JobThumbnailCache {
  LibraryThumbnailController(super.session);

  @override
  String key(JobRecord job) =>
      '${job.id}:${job.resultSha256}:${job.resultPath}:${job.resultBytes}:${job.sourceSha256}:${job.sourceBytes}:${jsonEncode(job.request.toJson())}';

  @override
  bool eligible(JobRecord job) =>
      job.state == JobState.completed &&
      job.resultSha256 != null &&
      job.request.operation == JobOperation.video &&
      !job.historyRemoved &&
      !job.resultDeletionPending;

  @override
  Future<Uint8List?> fetch(JobRecord job, bool Function() current) =>
      session.libraryThumbnail(job, current);
}
