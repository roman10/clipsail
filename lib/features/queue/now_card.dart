import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../app/conversion_task.dart';
import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../platform/processing_lifecycle.dart';
import '../processing/job_labels.dart';
import 'card_surface.dart';
import 'queue_thumbnail.dart';
import '../../shared/widgets/confirm_dialog.dart';
import '../../l10n/app_strings.dart';

/// What the user asked for, derived from the persisted request only.
ConversionTask jobTask(JobRecord job) =>
    job.request.operation == JobOperation.audio
    ? ConversionTask.audio
    : job.request.videoSettings?.targetBytes != null ||
          job.compressionPreset != null
    ? ConversionTask.compress
    : ConversionTask.video;

/// The same job named in the user's task vocabulary ('Make smaller · Balanced',
/// 'Extract audio · MP3', 'Convert to MP4') for the processing and completion
/// card. [jobLabel] (job_labels.dart) keeps the engine-route wording that the Queue, Library and
/// native observers match.
String jobTaskLabel(
  JobRecord job, [
  AppStrings strings = const AppStrings({}),
]) {
  final task = strings.message(jobTask(job).label);
  if (job.request.operation == JobOperation.audio) {
    return '$task · ${job.request.audioTarget!.extension.toUpperCase()}';
  }
  final preset = job.compressionPreset;
  return jobTask(job) == ConversionTask.compress &&
          job.request.videoSettings?.targetBytes == null &&
          preset != null
      ? '$task · ${strings.message(preset.label)}'
      : task;
}

/// Present-tense action for a running job, e.g. 'Making smaller'.
String jobActionLabel(JobRecord job) => switch (jobTask(job)) {
  ConversionTask.compress => 'Making smaller',
  ConversionTask.video => 'Converting to MP4',
  ConversionTask.audio => 'Extracting audio',
};

/// Past-tense outcome for a finished job, e.g. 'Made smaller'. Compression
/// can produce a larger file, so it only claims what the sizes show.
String jobOutcomeLabel(JobRecord job) => switch (jobTask(job)) {
  ConversionTask.compress
      when (job.resultBytes ?? job.sourceBytes) < job.sourceBytes =>
    'Made smaller',
  ConversionTask.compress || ConversionTask.video => 'Converted to MP4',
  ConversionTask.audio => 'Audio extracted',
};

/// The original file name while its staged input is retained, else the job
/// label that Phase 1 always showed.
String jobName(BuildContext context, ConverterSession session, JobRecord job) =>
    session.inputDisplayName(job) ?? jobLabel(job, AppStrings.of(context));

/// Progress of the running job, or null when only an indeterminate indicator
/// is honest (inspecting, validating, stopping or no usable engine value).
/// It never reaches 1 before validation finishes.
double? conversionFraction(ConverterSession session, JobRecord? job) =>
    (session.isConverting || session.queue.isRunning) &&
        !session.isCancelingConversion &&
        !session.jobs.isStopping &&
        job?.state == JobState.processing &&
        session.jobs.hasProgress
    ? math.min(.99, session.jobs.progress)
    : null;

String processingPolicyMessage(ProcessingPolicy? policy) => switch (policy) {
  null => 'Preparing processing. Keep this app open until conversion starts.',
  ProcessingPolicy.foregroundOnly => 'Keep this app open. Leaving it stops processing safely; you can restart from the beginning.',
  ProcessingPolicy.foregroundService => 'Processing can continue when you leave this app, subject to system limits. If it stops, reopen the app and restart.',
  ProcessingPolicy.continuedProcessing => 'The system has allowed this conversion to continue when you leave the app. It may still stop; reopen the app to review or restart.',
};

/// The status line shown with a running job: a stop-in-progress notice or the
/// processing-policy promise. Untranslated; callers pass it through `tr`.
String nowStatusMessage(ConverterSession session) =>
    session.isCancelingConversion ||
        (session.queue.isRunning && session.jobs.isStopping)
    ? 'Waiting for processing to stop safely. Your original is unchanged.'
    : processingPolicyMessage(session.jobs.processingPolicy);

/// The one confirmation and cancel path for a running conversion. The Queue
/// tab and the processing route both call it.
Future<void> confirmCancelConversion(
  BuildContext context,
  ConverterSession session,
) async {
  final confirmed = await showConfirmDialog(
    context,
    title: context.tr('Cancel this conversion?'),
    message: context.tr(
      'Your original and earlier results will be kept. Processing may take a moment to stop safely.',
    ),
    keepLabel: context.tr('Keep processing'),
    confirmLabel: context.tr('Stop conversion'),
  );
  if (confirmed == true) await session.cancelConversion();
}

/// Measured-rate remaining-time estimate. It only reports once it has seen at
/// least [minElapsed] and [minProgress] of real progress for one job, so it
/// never guesses from the file size or a fixed speed.
class ProgressEstimator {
  ProgressEstimator({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;
  static const minElapsed = Duration(seconds: 5);
  static const minProgress = .05;
  final DateTime Function() _clock;
  String? _jobId;
  DateTime? _firstAt, _lastAt;
  double? _first, _last;

  void reset() {
    _jobId = null;
    _firstAt = _lastAt = null;
    _first = _last = null;
  }

  /// Records a sample. A null fraction, another job or a fraction that moves
  /// backwards discards earlier samples.
  void observe(String? jobId, double? fraction) {
    if (jobId == null || fraction == null) return reset();
    if (jobId != _jobId || (_last != null && fraction < _last!)) reset();
    _jobId = jobId;
    final now = _clock();
    if (_first == null) {
      _first = _last = fraction;
      _firstAt = _lastAt = now;
    } else if (fraction > _last!) {
      _last = fraction;
      _lastAt = now;
    }
  }

  /// Estimated time left, or null until the measurement is trustworthy.
  Duration? get remaining {
    final first = _first, last = _last;
    if (first == null || last == null) return null;
    final elapsed = _lastAt!.difference(_firstAt!);
    if (elapsed < minElapsed || last - first < minProgress) return null;
    final secondsLeft =
        (1 - last) * elapsed.inMilliseconds / 1000 / (last - first);
    return Duration(milliseconds: (secondsLeft * 1000).round());
  }
}

/// Untranslated message key for [left] (values: minutes for the second form).
(String, List<Object>) timeLeftMessage(Duration left) => left.inSeconds < 60
    ? ('less than a minute left', const [])
    : ('about {0} min left', [(left.inSeconds / 60).ceil()]);

/// The running conversion: what it is, how far along, the named steps and a
/// way to stop it. Steps map only the existing job states: inspecting,
/// processing and validating.
class NowCard extends StatefulWidget {
  const NowCard({
    super.key,
    required this.session,
    required this.job,
    required this.stopLabel,
    required this.progressLabel,
    this.percentLabel = _percent,
    this.onTap,
    this.onStop,
    this.showPolicy = true,
    this.clock,
  });
  final ConverterSession session;

  /// Null while the job record is still being created.
  final JobRecord? job;
  final String stopLabel, progressLabel;
  final String Function(int percent) percentLabel;

  /// Makes the summary part of the card a button; the stop button stays apart.
  final VoidCallback? onTap;

  /// Durable queues retain their existing member-specific cancel operation.
  /// Single-file callers keep the confirmed conversion cancel path.
  final VoidCallback? onStop;

  /// Whether the card itself shows the processing policy. Queue pages show it
  /// in their page banner instead.
  final bool showPolicy;

  /// Injectable for tests; defaults to the wall clock.
  final DateTime Function()? clock;

  static String _percent(int value) => '$value%';

  @override
  State<NowCard> createState() => _NowCardState();
}

class _NowCardState extends State<NowCard> {
  late final ProgressEstimator _estimator = ProgressEstimator(
    clock: widget.clock,
  );
  ConverterSession get session => widget.session;
  JobRecord? get job => widget.job;
  String get stopLabel => widget.stopLabel;
  String get progressLabel => widget.progressLabel;
  String Function(int) get percentLabel => widget.percentLabel;
  VoidCallback? get onTap => widget.onTap;
  VoidCallback? get onStop => widget.onStop;
  bool get showPolicy => widget.showPolicy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final job = this.job;
    final canceling =
        session.isCancelingConversion ||
        (session.queue.isRunning && session.jobs.isStopping);
    final fraction = conversionFraction(session, job);
    // Rebuilds are driven by session notifications, which carry each progress
    // update; samples are plain fields, so recording here needs no setState.
    _estimator.observe(canceling ? null : job?.id, fraction);
    final left = canceling || fraction == null ? null : _estimator.remaining;
    final task = job == null ? null : jobTask(job);
    // A completed job can still be 'busy' for a frame while the session
    // finishes; its steps are all done and must never regress to step 1.
    final step = switch (job?.state) {
      JobState.processing => 1,
      JobState.validating => 2,
      JobState.completed => 3,
      _ => 0,
    };
    final action = context.tr(
      job == null ? 'Getting ready' : jobActionLabel(job),
    );
    final labels = [
      ('Checking the file', 'File checked'),
      task == ConversionTask.audio
          ? ('Extracting audio', 'Audio extracted')
          : ('Converting', 'Converted'),
      ('Checking the result plays', 'Result checked'),
    ];
    final summary = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (job == null)
          TypeTile(icon: Icons.hourglass_top, size: 44)
        else
          QueueThumbnail(
            job: job,
            size: 44,
            icon: task?.icon ?? Icons.video_file_outlined,
          ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                job == null
                    ? context.tr('Preparing your file')
                    : jobName(context, session, job),
                style: theme.textTheme.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                canceling
                    ? context.tr('{0} · Stopping', [action])
                    : [
                        context.tr('{0} · Step {1} of 3', [
                          action,
                          math.min(step + 1, 3),
                        ]),
                        if (left != null)
                          context.tr(
                            timeLeftMessage(left).$1,
                            timeLeftMessage(left).$2,
                          ),
                      ].join(' · '),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    final stop = IconButton.filledTonal(
      onPressed: canceling
          ? null
          : onStop ?? () => confirmCancelConversion(context, session),
      icon: Icon(Icons.stop, semanticLabel: stopLabel),
      tooltip: stopLabel,
      constraints: const BoxConstraints.tightFor(width: 44, height: 44),
      style: IconButton.styleFrom(
        shape: const CircleBorder(),
        backgroundColor: scheme.secondaryContainer,
        foregroundColor: scheme.onSecondaryContainer,
      ),
    ).nativeUiId(NativeUiIds.job(job?.id, 'stop'));
    return CardSurface(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: onTap == null
                      ? summary
                      : Semantics(
                          explicitChildNodes: true,
                          child: Semantics(
                            identifier: NativeUiIds.job(
                              job?.id,
                              'open-processing',
                            ),
                            button: true,
                            child: InkWell(onTap: onTap, child: summary),
                          ),
                        ),
                ),
                const SizedBox(width: 8),
                stop,
              ],
            ),
            const SizedBox(height: 14),
            LayoutBuilder(
              builder: (context, box) => Row(
                children: [
                  Expanded(
                    child: LinearProgressIndicator(
                      value: fraction,
                      semanticsLabel: progressLabel,
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(3),
                    ).nativeUiId(NativeUiIds.job(job?.id, 'progress')),
                  ),
                  if (fraction != null) ...[
                    const SizedBox(width: 12),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: box.maxWidth * .45),
                      child: Text(
                        percentLabel((fraction * 100).floor()),
                        style: theme.textTheme.titleSmall,
                        textAlign: TextAlign.end,
                      ).nativeUiId(NativeUiIds.job(job?.id, 'progress-text')),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < labels.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: _Step(
                      label: context.tr(i < step ? labels[i].$2 : labels[i].$1),
                      status: i < step
                          ? _StepStatus.done
                          : i == step
                          ? _StepStatus.current
                          : _StepStatus.waiting,
                    ),
                  ),
                ],
              ],
            ),
            if (showPolicy) ...[
              const SizedBox(height: 12),
              Text(
                context.trComposed(nowStatusMessage(session)),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ).nativeUiId(NativeUiIds.job(job?.id, 'policy')),
            ],
          ],
        ),
      ),
    );
  }
}

enum _StepStatus { done, current, waiting }

class _Step extends StatelessWidget {
  const _Step({required this.label, required this.status});
  final String label;
  final _StepStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final spoken = switch (status) {
      _StepStatus.done => 'done',
      _StepStatus.current => 'in progress',
      _StepStatus.waiting => 'waiting',
    };
    return Semantics(
      container: true,
      label: '$label, ${context.tr(spoken)}',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 3,
            decoration: BoxDecoration(
              color: status == _StepStatus.waiting
                  ? scheme.surfaceContainerHighest
                  : scheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 12,
              color: status == _StepStatus.waiting
                  ? scheme.onSurfaceVariant
                  : scheme.onSurface,
              fontWeight: status == _StepStatus.current
                  ? FontWeight.w700
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}
