import 'package:flutter/material.dart';

import '../../jobs/compression_preset.dart';
import '../../jobs/job_record.dart';
import '../../l10n/app_strings.dart';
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

/// Output format shown on the row, e.g. MP3 or MP4.
String libraryFormat(JobRecord job) =>
    isAudioJob(job) ? job.request.audioTarget!.extension.toUpperCase() : 'MP4';

/// Whether [job] matches a search [query] (case-insensitive, trimmed). An
/// empty query matches everything. Searches the shown [displayName], the
/// [taskLabel], the original [inputName] and the output format.
bool matchesQuery(
  JobRecord job,
  String query, {
  required String displayName,
  required String taskLabel,
  String? inputName,
}) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return true;
  return displayName.toLowerCase().contains(needle) ||
      taskLabel.toLowerCase().contains(needle) ||
      (inputName?.toLowerCase().contains(needle) ?? false) ||
      libraryFormat(job).toLowerCase().contains(needle);
}

/// A completed result the app still holds and may share: not pending
/// deletion, no uncertain save, and a retained output reference.
bool canShareResult(JobRecord job) =>
    job.state == JobState.completed &&
    !job.resultDeletionPending &&
    job.exportState != ExportState.interrupted &&
    !job.exportCleanupPending &&
    job.resultPath != null;

/// Why [canShareResult] is false: only an uncertain save warns about an
/// external copy; a pending deletion, missing result or unfinished job is
/// simply not available to share. Messages are catalog keys for `context.tr`.
String shareBlockedMessage(JobRecord job) =>
    job.exportState == ExportState.interrupted || job.exportCleanupPending
    ? 'An external save may have completed. Check its destination before saving again.'
    : 'This result is no longer available to share.';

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
  return defaultResultName(job, inputName, path.split('.').last);
}

/// The default (unrenamed) name of a result: the original's stem with the
/// output's extension. When that would equal the original's own name (video
/// kept as mp4, audio kept in the same format) a short task suffix is added so
/// a saved copy is never confused with, or overwritten by, the original:
/// `-smaller` (Make smaller), `-compressed` (other compression levels) or
/// `-converted`. A changed extension (audio extraction, mov to mp4) needs no
/// suffix. Computed at display/export time only; stored names and receipts are
/// untouched, and a user rename always wins.
String defaultResultName(JobRecord? job, String inputName, String extension) {
  if (!RegExp(r'^[A-Za-z0-9]{1,5}$').hasMatch(extension)) return inputName;
  final stem = inputName.replaceFirst(RegExp(r'\.[A-Za-z0-9]{1,5}$'), '');
  final base = stem.isEmpty ? inputName : stem;
  final plain = '$base.$extension';
  if (plain.toLowerCase() != inputName.toLowerCase()) return plain;
  final suffix = switch (job?.compressionPreset) {
    CompressionPreset.smaller => 'smaller',
    null => 'converted',
    _ => 'compressed',
  };
  return '$base-$suffix.$extension';
}

String libraryDate(DateTime value) {
  final date = value.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
}

/// Calendar-day buckets used to section the Library by creation date.
enum LibraryDayGroup {
  today('Today'),
  yesterday('Yesterday'),
  thisWeek('This week'),
  thisMonth('This month'),
  earlier('Earlier');

  const LibraryDayGroup(this.label);
  final String label;
}

/// Whole local calendar days from [created] to [now] (never negative).
int libraryDaysAgo(DateTime created, DateTime now) {
  final a = created.toLocal(), b = now.toLocal();
  final days = DateTime.utc(
    b.year,
    b.month,
    b.day,
  ).difference(DateTime.utc(a.year, a.month, a.day)).inDays;
  return days < 0 ? 0 : days;
}

LibraryDayGroup libraryDayGroup(DateTime created, DateTime now) {
  final days = libraryDaysAgo(created, now);
  if (days == 0) return LibraryDayGroup.today;
  if (days == 1) return LibraryDayGroup.yesterday;
  if (days <= 6) return LibraryDayGroup.thisWeek;
  if (days <= 30) return LibraryDayGroup.thisMonth;
  return LibraryDayGroup.earlier;
}

/// Short, locale-aware time label: time of day today, month and day within
/// the last week or year, otherwise the full short date.
String libraryShortTime(BuildContext context, DateTime created, DateTime now) {
  final value = created.toLocal();
  final loc = MaterialLocalizations.of(context);
  final days = libraryDaysAgo(value, now);
  if (days == 0) {
    return loc.formatTimeOfDay(
      TimeOfDay.fromDateTime(value),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
  }
  if (days <= 6 || value.year == now.toLocal().year) {
    return loc.formatShortMonthDay(value);
  }
  return loc.formatShortDate(value);
}

/// Like [mediaSize] with a gigabyte tier for whole-library totals.
String libraryTotal(int bytes, [NumberStyle numbers = NumberStyle.english]) =>
    bytes < 1000000000
    ? mediaSize(bytes, numbers)
    : '${numbers.fixed(bytes / 1000000000, 1)} GB';

String itemCount(int count) => count == 1 ? '1 item' : '$count items';

/// Presentation only; changing layout never opens or probes media.
enum LibraryLayout { list, grid }
