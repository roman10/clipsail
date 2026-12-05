import '../../jobs/job_record.dart';
import '../../shared/media_labels.dart';

enum LibraryFilter {
  all('All'),
  video('Video'),
  audio('Audio'),
  attention('Needs attention');

  const LibraryFilter(this.label);
  final String label;
}

enum LibrarySort {
  newest('Newest'),
  oldest('Oldest'),
  largest('Largest'),
  smallest('Smallest'),
  name('Name');

  const LibrarySort(this.label);
  final String label;
}

bool isAudioJob(JobRecord job) => job.request.operation == JobOperation.audio;

/// Compression jobs report how much smaller they made the file.
bool isCompressionJob(JobRecord job) =>
    job.compressionPreset != null ||
    job.request.videoSettings?.targetBytes != null;

/// Size of a result the app still holds. Deleted, failed and stopped jobs keep
/// their last output size in the record, but it no longer occupies the app.
int? librarySize(JobRecord job) =>
    job.state == JobState.completed && !job.resultDeletionPending
    ? job.resultBytes
    : null;

/// Jobs the user may still need to act on: restartable or unstarted work, a
/// pending authorized deletion, or a save whose outcome is uncertain.
bool needsAttention(JobRecord job) =>
    job.canRestart ||
    job.state == JobState.ready ||
    job.resultDeletionPending ||
    job.exportState == ExportState.interrupted ||
    job.exportCleanupPending;

bool matchesFilter(JobRecord job, LibraryFilter filter) => switch (filter) {
  LibraryFilter.all => true,
  LibraryFilter.video => !isAudioJob(job),
  LibraryFilter.audio => isAudioJob(job),
  LibraryFilter.attention => needsAttention(job),
};

/// Orders by the requested key; jobs without an output size sort last for
/// Largest and Smallest. Ties fall back to newest first.
int Function(JobRecord, JobRecord) comparatorFor(
  LibrarySort sort,
  String Function(JobRecord) name,
) {
  int newest(JobRecord a, JobRecord b) => b.createdAt.compareTo(a.createdAt);
  int bySize(JobRecord a, JobRecord b, int direction) {
    final x = librarySize(a), y = librarySize(b);
    if (x == null || y == null) {
      return x == y ? newest(a, b) : (x == null ? 1 : -1);
    }
    final order = direction * x.compareTo(y);
    return order != 0 ? order : newest(a, b);
  }

  return switch (sort) {
    LibrarySort.newest => newest,
    LibrarySort.oldest => (a, b) => a.createdAt.compareTo(b.createdAt),
    LibrarySort.largest => (a, b) => bySize(a, b, -1),
    LibrarySort.smallest => (a, b) => bySize(a, b, 1),
    LibrarySort.name => (a, b) {
      final order = name(a).toLowerCase().compareTo(name(b).toLowerCase());
      return order != 0 ? order : newest(a, b);
    },
  };
}

/// Completed rows describe the retained output, not the original's format.
/// Explicit result aliases are resolved separately and must remain verbatim.
String libraryDefaultName(JobRecord job, String inputName) {
  final path = job.resultPath;
  if (job.state != JobState.completed || path == null) return inputName;
  final extension = path.split('.').last;
  if (!RegExp(r'^[A-Za-z0-9]{1,5}$').hasMatch(extension)) return inputName;
  final stem = inputName.replaceFirst(RegExp(r'\.[A-Za-z0-9]{1,5}$'), '');
  return '${stem.isEmpty ? inputName : stem}.$extension';
}

String libraryDate(DateTime value) {
  final date = value.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
}

/// Like [mediaSize] with a gigabyte tier for whole-library totals.
String libraryTotal(int bytes) => bytes < 1000000000
    ? mediaSize(bytes)
    : '${(bytes / 1000000000).toStringAsFixed(1)} GB';

String itemCount(int count) => count == 1 ? '1 item' : '$count items';

/// Presentation only; changing layout never opens or probes media.
enum LibraryLayout { list, grid }
