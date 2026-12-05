import '../jobs/job_record.dart';
import '../media/media_types.dart';

/// Product-only request admission. The feasibility engine retains cap support.
abstract final class LaunchFeatures {
  static bool allows(JobRequest request) =>
      request.videoSettings?.targetBytes == null &&
      request.videoSettings?.retainOversized != true;

  static void requireRequest(JobRequest request) {
    if (!allows(request)) {
      throw const MediaFailure(MediaError.targetSizeUnavailable);
    }
  }
}
