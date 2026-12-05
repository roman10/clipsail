import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../shared/review_page_route.dart';
import '../../app/library_return_scope.dart';

import '../../branding/app_identity.dart';

import '../../shared/widgets/page_heading.dart';
import '../../shared/widgets/media_edit_summary.dart';
import 'rename_result_action.dart';
import 'media_inspector_page.dart';
import '../../app/converter_session.dart';
import '../../jobs/compression_preset.dart';
import '../../media/media_info.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_content.dart';
import '../processing/job_labels.dart';
import '../queue/card_surface.dart';
import 'result_controller.dart';
import 'save_actions.dart';
import 'result_preview.dart';
import 'result_preset_action.dart';

class ResultPage extends StatefulWidget {
  const ResultPage({
    super.key,
    required this.session,
    required this.jobId,
    this.oversized = false,
    this.queueOrigin = false,
  });
  final ConverterSession session;
  final String jobId;
  final bool oversized;
  final bool queueOrigin;

  @override
  State<ResultPage> createState() => _ResultPageState();
}

class _ResultPageState extends State<ResultPage> {
  late final ResultController _controller;
  @override
  void initState() {
    super.initState();
    _controller = ResultController(
      widget.session,
      widget.jobId,
      oversized: widget.oversized,
      queueOrigin: widget.queueOrigin,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _controller.load();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ResultView(controller: _controller);
}

class ResultView extends StatelessWidget {
  const ResultView({super.key, required this.controller});
  final ResultController controller;

  Future<void> _done(BuildContext context) async {
    // The callback may outlive its last enabled frame while another owner starts.
    if (!context.mounted ||
        ModalRoute.of(context)?.isCurrent != true ||
        controller.navigationBlocked) {
      return;
    }
    if (!await controller.prepareReadOnlyNavigation() ||
        !context.mounted ||
        ModalRoute.of(context)?.isCurrent != true) {
      controller.resumePreview();
      return;
    }
    if (controller.navigationBlocked) {
      controller.resumePreview();
      return;
    }
    if (controller.queueOrigin) {
      // This route was pushed from Queue; return to that existing Queue even
      // if processing completed while the result was being inspected.
      await Navigator.of(context).maybePop<void>();
      controller.resumePreview();
      return;
    }
    final verified = controller.artifact;
    final library = LibraryReturnScope.maybeOf(context);
    final visited = <Route<dynamic>>{};
    Route<dynamic>? libraryRoute;
    Navigator.of(context).popUntil((route) {
      if (controller.busy || controller.session.isBusy) return true;
      if (route.isFirst) {
        library?.showLibrary(controller.session);
        libraryRoute = route;
        return true;
      }
      // A rejected pop must terminate traversal instead of retrying that route.
      return route.popDisposition == RoutePopDisposition.doNotPop ||
          !visited.add(route);
    });
    if (libraryRoute != null && library != null && verified != null) {
      Future<void> afterReturn() async {
        try {
          // completed resolves after reverse transitions and overlay removal,
          // rather than the first frame of Result's dismissal animation.
          await Future.wait(
            visited.whereType<TransitionRoute<dynamic>>().map(
              (route) => route.completed,
            ),
          ).timeout(const Duration(seconds: 3));
          await WidgetsBinding.instance.endOfFrame.timeout(
            const Duration(seconds: 1),
          );
          await controller.session.considerReview(
            controller.jobId,
            verified,
            () =>
                libraryRoute?.isCurrent == true &&
                library.isLibrarySelected(controller.session),
          );
        } catch (_) {
          // Optional review never holds navigation or retries a failed transition.
        }
      }

      afterReturn().ignore();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, controller.session]),
    builder: (context, _) {
      final artifact = controller.artifact;
      final result = artifact?.result;
      final media = result?.media;
      final video = media?.video;
      final theme = Theme.of(context);
      final job = controller.job;
      final inputName = job == null
          ? null
          : controller.session.inputDisplayName(job);
      return ReviewPopScope(
        canPop: () => !isReviewSheet(context) || !controller.navigationBlocked,
        child: Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: !isReviewSheet(context),
            leading:
                isReviewSheet(context) ||
                    !(ModalRoute.of(context)?.impliesAppBarDismissal ?? false)
                ? null
                : (ModalRoute.of(context)?.fullscreenDialog == true
                          ? const CloseButton()
                          : const BackButton())
                      .nativeUiId(
                        NativeUiIds.job(controller.jobId, 'navigate-back'),
                      ),
            actions: isReviewSheet(context)
                ? [
                    TextButton(
                      onPressed: controller.navigationBlocked
                          ? null
                          : () => _done(context),
                      child: const Text('Done'),
                    ).nativeUiId(NativeUiIds.job(controller.jobId, 'done')),
                  ]
                : null,
            title: Text(
              controller.oversized ? 'Larger alternative' : 'Your result',
            ).nativeUiId(NativeUiIds.resultRoute),
          ),
          body: SafeArea(
            child: PageContent(
              children: [
                if (result == null) ...[
                  PageHeading(
                    controller.busy || !controller.hasLoaded
                        ? 'Checking your result…'
                        : 'Result unavailable',
                    style: theme.textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 20),
                  if (controller.busy || !controller.hasLoaded)
                    const LinearProgressIndicator(
                      semanticsLabel: 'Verifying result integrity',
                    ),
                  if (controller.error != null)
                    Semantics(liveRegion: true, child: Text(controller.error!)),
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed:
                        !controller.hasLoaded || controller.navigationBlocked
                        ? null
                        : controller.load,
                    child: const Text('Check again'),
                  ),
                ] else ...[
                  Icon(
                    controller.oversized
                        ? Icons.warning_amber
                        : Icons.check_circle_outline,
                    size: 48,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  PageHeading(
                    controller.oversized
                        ? 'Size limit not met.'
                        : video == null
                        ? 'Your audio is ready.'
                        : 'Your video is ready.',
                    style: theme.textTheme.headlineLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    controller.oversized
                        ? 'This validated file is larger than your requested limit. Saving or sharing it will use the larger file.'
                        : 'Checked on this phone. Kept in your Library.',
                  ),
                  if (job?.request.videoSettings?.targetBytes case final cap?)
                    Text(
                      'Limit: ${mediaSize(cap)} · ${controller.oversized ? 'not met' : 'met'}',
                    ),
                  const SizedBox(height: 20),
                  ResultPreview(controller: controller),
                  const SizedBox(height: 16),
                  _Summary(
                    name:
                        controller.resultName ??
                        (inputName != null
                            ? _outputName(inputName, result.file.path)
                            : job == null
                            ? 'Converted file'
                            : jobLabel(job)),
                    media: media!,
                    before: artifact!.sourceBytes,
                    after: result.bytes,
                    note: result.bytes > artifact.sourceBytes
                        ? video == null
                              ? 'Your original is already smaller. Keep it if you do not need this audio format.'
                              : job?.compressionPreset ==
                                    CompressionPreset.smaller
                              ? 'Your original is already smaller. Keep it if you do not need a new copy.'
                              : job?.compressionPreset != null
                              ? 'Try the Smaller quality, or keep your original.'
                              : 'Try Make smaller for a smaller file.'
                        : null,
                  ),
                  if (controller.nameWarning != null)
                    Text(controller.nameWarning!),
                  if (!controller.oversized)
                    RenameResultAction(controller: controller),
                  if (job != null) MediaEditSummary(edits: job.request.edits),
                  const SizedBox(height: 16),
                  SaveActions(controller: controller),
                  ResultPresetAction(controller: controller),
                  if (controller.actionMessage != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(controller.actionMessage!),
                    ),
                  const SizedBox(height: 24),
                  OutlinedButton.icon(
                    onPressed: controller.navigationBlocked
                        ? null
                        : () async {
                            if (ModalRoute.of(context)?.isCurrent != true) {
                              return;
                            }
                            if (!await controller.prepareReadOnlyNavigation() ||
                                !context.mounted) {
                              return;
                            }
                            try {
                              if (ModalRoute.of(context)?.isCurrent != true ||
                                  controller.navigationBlocked) {
                                return;
                              }
                              await Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) => MediaInspectorPage(
                                    session: controller.session,
                                    jobId: controller.jobId,
                                    reviewed: artifact,
                                    oversized: controller.oversized,
                                    queueOrigin: controller.queueOrigin,
                                  ),
                                ),
                              );
                            } finally {
                              controller.resumePreview();
                            }
                          },
                    icon: const Icon(Icons.info_outline),
                    label: const Text('Details'),
                  ).nativeUiId(NativeUiIds.job(controller.jobId, 'details')),
                  const Text('Location: in ${AppIdentity.name}'),
                ],
                const SizedBox(height: 24),
                TextButton(
                  onPressed: controller.navigationBlocked
                      ? null
                      : () => _done(context),
                  child: Text(
                    controller.queueOrigin
                        ? 'Back to queue'
                        : 'Convert another file',
                  ),
                ).nativeUiId(NativeUiIds.job(controller.jobId, 'back')),
                const Text(
                  'Your original is unchanged. A result kept here is separate from a copy saved outside the app.',
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Name and duration, then the original and new sizes side by side.
class _Summary extends StatelessWidget {
  const _Summary({
    required this.name,
    required this.media,
    required this.before,
    required this.after,
    this.note,
  });
  final String name;
  final MediaInfo media;
  final int before, after;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return CardSurface(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TypeTile(
                  icon: media.video == null
                      ? Icons.graphic_eq
                      : Icons.video_file_outlined,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: theme.textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(mediaDuration(media.duration), style: muted),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 32,
              runSpacing: 12,
              children: [
                _Size(
                  key: const Key('result-before'),
                  label: 'Before',
                  bytes: before,
                  fraction:
                      before /
                      (before > after ? before : after).clamp(
                        1,
                        double.infinity,
                      ),
                  muted: true,
                ),
                _Size(
                  key: const Key('result-after'),
                  label: 'After',
                  bytes: after,
                  fraction:
                      after /
                      (before > after ? before : after).clamp(
                        1,
                        double.infinity,
                      ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              sizeDifference(before, after),
              style: theme.textTheme.titleSmall?.copyWith(
                color: scheme.primary,
              ),
            ),
            if (note != null) ...[
              const SizedBox(height: 8),
              Text(note!, style: muted),
            ],
          ],
        ),
      ),
    );
  }
}

class _Size extends StatelessWidget {
  const _Size({
    super.key,
    required this.label,
    required this.bytes,
    required this.fraction,
    this.muted = false,
  });
  final String label;
  final int bytes;
  final double fraction;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          Text(mediaSize(bytes), style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          ExcludeSemantics(
            child: SizedBox(
              width: 128,
              child: LinearProgressIndicator(
                value: fraction.clamp(0, 1),
                minHeight: 5,
                borderRadius: BorderRadius.circular(3),
                color: muted
                    ? theme.colorScheme.onSurfaceVariant
                    : theme.colorScheme.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The original's name with the output's extension, for display only. Saving
/// still offers its own reviewed name.
String _outputName(String input, String path) {
  final stem = input.replaceFirst(RegExp(r'\.[A-Za-z0-9]{1,5}$'), '');
  return '${stem.isEmpty ? input : stem}.${path.split('.').last}';
}

String sizeDifference(int source, int output) {
  if (source <= 0) return 'Original size unavailable';
  if (source == output) return 'Same size as your original';
  final difference = (output - source).abs() / source * 100;
  final amount = difference < .1
      ? 'Slightly'
      : '${difference.toStringAsFixed(1)}%';
  return output < source
      ? '$amount smaller · saved ${mediaSize(source - output)}'
      : '$amount larger · was ${mediaSize(source)}';
}
