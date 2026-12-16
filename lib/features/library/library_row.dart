import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../jobs/job_record.dart';
import '../../media/media_types.dart';
import '../../shared/media_labels.dart';
import '../../storage/input_retention_store.dart';
import '../processing/job_labels.dart';
import 'library_model.dart';
import '../../l10n/app_strings.dart';
import '../../shared/native_ui_ids.dart';

enum _Tone { neutral, success, warning, error }

class _Summary {
  const _Summary(this.pill, this.tone, this.facts, {this.visibleDetail});
  final String pill;
  final _Tone tone;
  final String? facts;
  final String? visibleDetail;
}

/// One saved job in the Library: thumbnail, name, a status pill with short
/// facts and a manage menu. The row opens the job; actionable states add a
/// small button that only opens the same job page, where restart, review and
/// save flows already live. The menu keeps remove, delete, restore and finish.
class LibraryRow extends StatelessWidget {
  const LibraryRow({
    super.key,
    required this.job,
    this.grid = false,
    this.thumbnail,
    required this.name,
    this.retention,
    required this.disabled,
    required this.onOpen,
    required this.onAction,
    this.onShare,
    this.now,
    this.selected,
    this.onToggleSelected,
  });
  final JobRecord job;
  final bool grid;
  final Uint8List? thumbnail;
  final String name;
  final InputRetentionStatus? retention;
  final bool disabled;
  final VoidCallback onOpen;
  final ValueChanged<String> onAction;

  /// Quick Share for completed results. Null hides it (Removed entries view).
  final VoidCallback? onShare;

  /// Clock override for tests.
  final DateTime? now;

  /// Non-null while the Library is selecting results: the row shows a check
  /// mark instead of its menu and row button, and a tap toggles it.
  final bool? selected;

  /// Null when this row cannot be selected (not a verified completed result).
  final VoidCallback? onToggleSelected;

  bool get _selecting => selected != null;

  Widget _checkMark(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final on = selected == true;
    return ExcludeSemantics(
      child: Icon(
        on ? Icons.check_circle : Icons.radio_button_unchecked,
        key: ValueKey('select-${job.id}'),
        size: 24,
        color: on ? scheme.primary : scheme.onSurfaceVariant,
      ),
    );
  }

  bool get _uncertainSave =>
      job.exportState == ExportState.interrupted || job.exportCleanupPending;

  String? _inputKept(BuildContext context) {
    final status = retention;
    if (status == null) return null;
    if (status.expired) return context.tr('Input expired');
    final remaining = status.expiresAt.difference(now ?? DateTime.now());
    if (remaining.isNegative) return null;
    final days = (remaining.inHours / 24).ceil();
    return days <= 1
        ? context.tr('Input kept less than a day')
        : context.tr('Input kept {0} days', [days]);
  }

  String get _format => libraryFormat(job);

  _Summary _summary(BuildContext context) {
    final size = librarySize(job);
    final formatFacts = [
      _format,
      if (size != null) mediaSize(size, context.numbers),
    ].join(' · ');
    switch (job.state) {
      case JobState.deleted:
        return _Summary(context.tr('Deleted'), _Tone.neutral, null);
      case JobState.ready:
        return _Summary(context.tr('Not started'), _Tone.neutral, null);
      case JobState.inspecting:
      case JobState.processing:
      case JobState.validating:
        return _Summary(context.tr(jobStage(job.state)), _Tone.neutral, null);
      case JobState.interrupted:
      case JobState.canceled:
        return _Summary(
          context.tr(
            job.state == JobState.interrupted ? 'Interrupted' : 'Canceled',
          ),
          _Tone.warning,
          _inputKept(context),
        );
      case JobState.failed:
        return _Summary(
          context.tr(
            job.error == MediaError.validationFailed
                ? 'Can’t verify output'
                : 'Failed',
          ),
          _Tone.error,
          _inputKept(context),
        );
      case JobState.completed:
        if (job.resultDeletionPending) {
          return _Summary(context.tr('Cleanup pending'), _Tone.warning, null);
        }
        if (_uncertainSave) {
          return _Summary(
            context.tr('Save unconfirmed'),
            _Tone.warning,
            formatFacts,
            visibleDetail: context.tr(
              'Check the destination before saving again.',
            ),
          );
        }
        final result = job.resultBytes;
        if (!isAudioJob(job) &&
            isCompressionJob(job) &&
            result != null &&
            job.sourceBytes > 0 &&
            result < job.sourceBytes) {
          final percent = ((1 - result / job.sourceBytes) * 100).round();
          if (percent >= 1) {
            return _Summary(
              '−${context.numbers.percent(percent)}',
              _Tone.success,
              '${mediaSize(job.sourceBytes, context.numbers)} → ${mediaSize(result, context.numbers)}',
            );
          }
        }
        return _Summary(
          _format,
          _Tone.neutral,
          size == null ? null : mediaSize(size, context.numbers),
        );
    }
  }

  /// Label of the small tonal button, or null when the row has no shortcut.
  String? _actionLabel(BuildContext context) {
    switch (job.state) {
      case JobState.interrupted:
      case JobState.canceled:
        return job.canRestart && retention?.expired != true
            ? context.tr('Restart')
            : null;
      case JobState.failed:
      case JobState.ready:
        return context.tr('Review');
      case JobState.completed:
        return _uncertainSave && !job.resultDeletionPending
            ? context.tr('Check')
            : null;
      default:
        return null;
    }
  }

  List<String> _details(BuildContext context, _Summary summary) {
    final size = librarySize(job);
    return [
      // The uncertain-save sentence below already contains the visible hint,
      // so announcing both would read the same advice twice.
      if (summary.visibleDetail != null && !_uncertainSave)
        summary.visibleDetail!,
      if (job.oversizedBytes != null)
        context.tr('Above-limit alternative: {0}', [
          mediaSize(job.oversizedBytes!, context.numbers),
        ]),
      if (size == null && job.resultBytes != null)
        context.tr('Last output: {0}', [
          mediaSize(job.resultBytes!, context.numbers),
        ]),
      if (job.state == JobState.failed &&
          job.error == MediaError.validationFailed)
        context.tr(
          'The app-owned output is missing or changed. It cannot be opened as a verified result.',
        ),
      if (job.state == JobState.deleted)
        context.tr(
          'The app result cannot be opened or restarted. External copies were not changed.',
        ),
      if (job.resultDeletionPending)
        context.tr(
          'Private cleanup pending. Remaining files are retained until their authorized deletion can finish safely.',
        ),
      if (_uncertainSave)
        context.tr(
          'An external save may have completed. Check its destination before saving again.',
        ),
    ];
  }

  (Color, Color) _colors(BuildContext context, _Tone tone) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return switch (tone) {
      _Tone.neutral => (
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
      ),
      _Tone.error => (scheme.errorContainer, scheme.onErrorContainer),
      _Tone.success =>
        dark
            ? (const Color(0xFF1E4D2B), const Color(0xFFC1EEC9))
            : (const Color(0xFFD3F0DA), const Color(0xFF0A5321)),
      _Tone.warning =>
        dark
            ? (const Color(0xFF5B4100), const Color(0xFFFFDFA3))
            : (const Color(0xFFFFE5B4), const Color(0xFF5A3A00)),
    };
  }

  Widget _pill(BuildContext context, _Summary summary) {
    final (background, foreground) = _colors(context, summary.tone);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        summary.pill,
        // Two lines: "Can’t verify output" and its translations are longer
        // than the column beside a row button; an ellipsis hides the point.
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelMedium
            ?.copyWith(color: foreground, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _statusLine(BuildContext context, _Summary summary) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    // A Wrap, not a Row: in a narrow column (large text, row button beside it)
    // the facts drop to a second line instead of squeezing the status pill
    // into an ellipsis such as "Save ...".
    return LayoutBuilder(
      builder: (context, constraints) => Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 2,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth),
            child: _pill(context, summary),
          ),
          if (summary.facts != null)
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth),
              child: Text(
                summary.facts!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }

  /// Cover colors for a failed/problem job: the light theme's errorContainer
  /// pair, but in dark mode a calm surface tinted with the error hue and an
  /// error-colored icon, because the dark errorContainer is an alarming red.
  /// The warning pill stays amber, so the two states remain distinguishable.
  (Color, Color) _problemCover(ColorScheme scheme) {
    if (scheme.brightness == Brightness.light) {
      return (scheme.errorContainer, scheme.onErrorContainer);
    }
    return (
      Color.alphaBlend(
        scheme.error.withValues(alpha: .16),
        scheme.surfaceContainerHigh,
      ),
      scheme.error,
    );
  }

  Widget _thumb(
    BuildContext context, {
    required bool problem,
    required double iconSize,
    double? width,
    double? height,
    required double radius,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final cover = _problemCover(scheme);
    final audio = isAudioJob(job);
    final duration = job.actual?.duration;
    final fallback = Center(
      child: Icon(
        audio ? Icons.graphic_eq : Icons.movie_outlined,
        size: iconSize,
        color: problem ? cover.$2 : scheme.onSecondaryContainer,
      ),
    );
    final image = thumbnail;
    return ExcludeSemantics(
      child: SizedBox(
        width: width,
        height: height,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: problem ? cover.$1 : scheme.secondaryContainer,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (image != null && !audio)
                  Image.memory(
                    image,
                    key: ValueKey('thumb-${job.id}'),
                    fit: BoxFit.cover,
                    // Decode near display size so a 32-row window stays small.
                    cacheWidth: width == null
                        ? null
                        : (width * MediaQuery.devicePixelRatioOf(context))
                              .round(),
                    errorBuilder: (_, _, _) => fallback,
                  )
                else
                  fallback,
                if (duration != null)
                  PositionedDirectional(
                    end: 4,
                    bottom: 4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xCC000000),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        mediaDuration(duration),
                        textScaler: TextScaler.noScaling,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          height: 1.2,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Thumbnail column of a list row: 16 start padding + 64 thumbnail + 12 gap.
  static const double _listLeading = 16 + 64 + 12;

  // Narrowest name/status column worth keeping beside an inline row button.
  static const double _minInlineTextWidth = 120;

  /// Width of the tonal row button for [label] at the current text scale.
  double _actionWidth(BuildContext context, String label) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: Theme.of(context).textTheme.labelLarge,
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return painter.width + 24;
  }

  Widget _actionButton(BuildContext context, String label, bool openable) =>
      ExcludeSemantics(
        child: FilledButton.tonal(
          key: ValueKey('row-action-${job.id}'),
          onPressed: openable ? onOpen : null,
          // 36 dp visible; the default padded tap target keeps the 48 dp hit
          // area and a gap above the divider.
          style: FilledButton.styleFrom(
            minimumSize: const Size(48, 36),
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 12),
          ),
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final row = _row(context);
    // Rows that cannot be selected stay visible but dimmed while selecting.
    return _selecting && onToggleSelected == null
        ? Opacity(opacity: .5, child: row)
        : row;
  }

  Widget _row(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final dateLabel = libraryDate(job.createdAt);
    final problem =
        job.state == JobState.interrupted || job.state == JobState.failed;
    final manageable =
        !disabled && !job.isActive && job.state != JobState.ready;
    final openable =
        job.state != JobState.deleted && (!disabled || job.isActive);
    final summary = _summary(context);
    final actionLabel = _selecting ? null : _actionLabel(context);
    final VoidCallback? onTap = _selecting
        ? onToggleSelected
        : (openable ? onOpen : null);
    final label = [
      name,
      summary.pill,
      ?summary.facts,
      dateLabel,
      ..._details(context, summary),
    ].join('. ');
    final shareable = onShare != null && manageable && canShareResult(job);
    final managementMenu = PopupMenuButton<String>(
      key: ValueKey('manage-${job.id}'),
      enabled: manageable,
      tooltip: context.tr('Manage entry: {0} from {1}', [name, dateLabel]),
      icon: const Icon(Icons.more_vert),
      onSelected: (choice) =>
          choice == 'share' ? onShare?.call() : onAction(choice),
      itemBuilder: (_) => [
        if (shareable)
          PopupMenuItem(
            value: 'share',
            child: Text(context.tr('Share'))
                .nativeUiId(NativeUiIds.job(job.id, 'library-share')),
          ),
        PopupMenuItem(
          value: job.historyRemoved ? 'restore' : 'remove',
          child: Text(
            job.historyRemoved
                ? context.tr('Restore to Library')
                : context.tr('Remove from Library'),
          ),
        ),
        if (job.state != JobState.deleted)
          PopupMenuItem(
            value: 'delete',
            child: Text(context.tr('Delete app-owned result')),
          ),
        if (job.resultDeletionPending)
          PopupMenuItem(
            value: 'finish',
            child: Text(context.tr('Finish deleting')),
          ),
      ],
    );
    // At most one short visible detail line; the long sentences live in the
    // semantics label.
    final visibleDetail =
        summary.visibleDetail ??
        (job.oversizedBytes != null
            ? context.tr('Above-limit alternative: {0}', [
                mediaSize(job.oversizedBytes!, context.numbers),
              ])
            : null);
    final detailLine = visibleDetail == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              visibleDetail,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          );

    if (grid) {
      return Semantics(
        identifier: 'recent-job-${job.id}',
        container: true,
        explicitChildNodes: true,
        child: Stack(
          children: [
            Semantics(
              button: _selecting ? onTap != null : openable,
              checked: selected,
              label: label,
              excludeSemantics: true,
              child: InkWell(
                key: ValueKey('open-${job.id}'),
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AspectRatio(
                        aspectRatio: 1,
                        child: _thumb(
                          context,
                          problem: problem,
                          iconSize: 40,
                          radius: 12,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleSmall,
                      ),
                      const SizedBox(height: 2),
                      _statusLine(context, summary),
                      ?detailLine,
                    ],
                  ),
                ),
              ),
            ),
            if (_selecting)
              PositionedDirectional(
                top: 16,
                start: 16,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surface,
                    shape: BoxShape.circle,
                  ),
                  child: _checkMark(context),
                ),
              )
            else
              PositionedDirectional(
                top: 8,
                end: 8,
                child: Material(
                  type: MaterialType.transparency,
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: Center(
                      child: DecoratedBox(
                        decoration: const BoxDecoration(
                          color: Color(0x73000000),
                          shape: BoxShape.circle,
                        ),
                        child: IconTheme(
                          data: const IconThemeData(color: Colors.white),
                          child: managementMenu,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }
    return Semantics(
      identifier: 'recent-job-${job.id}',
      container: true,
      explicitChildNodes: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // The inline button gets the name column's leftover width. A long
          // label (German "Überprüfung") would squeeze the name and status
          // pill, so it moves under the status line instead.
          final below =
              actionLabel != null &&
              constraints.maxWidth -
                      _listLeading -
                      8 -
                      _actionWidth(context, actionLabel) -
                      48 <
                  _minInlineTextWidth;
          final button = actionLabel == null
              ? null
              : _actionButton(context, actionLabel, openable);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Semantics(
                  button: _selecting ? onTap != null : openable,
                  checked: selected,
                  label: label,
                  excludeSemantics: true,
                  child: InkWell(
                    key: ValueKey('open-${job.id}'),
                    onTap: onTap,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 0, 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_selecting) ...[
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: _checkMark(context),
                            ),
                            const SizedBox(width: 12),
                          ],
                          _thumb(
                            context,
                            problem: problem,
                            iconSize: 24,
                            width: 64,
                            height: 48,
                            radius: 10,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name,
                                  style: text.titleMedium,
                                  // Two lines: with the row button beside it the
                                  // column is ~110 dp wide on a 360 dp phone, and
                                  // the name is what people look for.
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 2),
                                _statusLine(context, summary),
                                ?detailLine,
                                if (below && button != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: button,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 176),
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      ExcludeSemantics(
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(end: 12),
                          child: Text(
                            libraryShortTime(
                              context,
                              job.createdAt,
                              now ?? DateTime.now(),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.labelSmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                      Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (!below) ?button,
                          if (!_selecting) managementMenu,
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
