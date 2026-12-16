import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../shared/native_ui_ids.dart';

import '../../shared/review_page_route.dart';
import '../../app/library_return_scope.dart';

import '../../shared/widgets/page_heading.dart';
import '../../media/result_artifact.dart';
import '../../app/app_theme.dart';
import 'result_savings.dart';
import 'result_trust_footer.dart';
import '../../shared/widgets/media_edit_summary.dart';
import 'rename_result_action.dart';
import 'media_inspector_page.dart';
import '../../app/converter_session.dart';
import '../../jobs/compression_preset.dart';
import '../../jobs/job_record.dart';
import '../../media/media_info.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_content.dart';
import '../processing/job_labels.dart';
import '../queue/card_surface.dart';
import 'result_controller.dart';
import 'save_actions.dart';
import 'result_preview.dart';
import 'result_preset_action.dart';
import '../../l10n/app_strings.dart';
import '../library/library_model.dart';

export 'result_savings.dart' show sizeDifference;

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

class ResultView extends StatefulWidget {
  const ResultView({super.key, required this.controller});
  final ResultController controller;

  @override
  State<ResultView> createState() => _ResultViewState();
}

class _ResultViewState extends State<ResultView> {
  ResultController get controller => widget.controller;

  /// Keeps the file actions' focus and state when the bar moves between the
  /// pinned bar, the inline card and the wide pane.
  final _actionsKey = GlobalKey();
  bool _arrived = false;

  /// One light tap the first time a verified result is shown.
  void _arrive() {
    if (_arrived) return;
    _arrived = true;
    if (controller.oversized) return;
    try {
      HapticFeedback.lightImpact().catchError((Object _) {});
    } catch (_) {
      // Haptics are decoration; never let them affect the result.
    }
  }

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

  Future<void> _details(BuildContext context, ResultArtifact artifact) async {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (!await controller.prepareReadOnlyNavigation() || !context.mounted) {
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
      final backLabel = controller.queueOrigin
          ? context.tr('Back to queue')
          : context.tr('Convert another file');
      final footer = <Widget>[
        const SizedBox(height: 24),
        TextButton(
          onPressed: controller.navigationBlocked ? null : () => _done(context),
          child: Text(backLabel),
        ).nativeUiId(NativeUiIds.job(controller.jobId, 'back')),
        Text(
          context.tr(
            'Your original is unchanged. A result kept here is separate from a copy saved outside the app.',
          ),
        ),
      ];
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
                      child: Text(context.tr('Done')),
                    ).nativeUiId(NativeUiIds.job(controller.jobId, 'done')),
                  ]
                : null,
            title: Text(
              controller.oversized
                  ? context.tr('Larger alternative')
                  : context.tr('Your result'),
            ).nativeUiId(NativeUiIds.resultRoute),
          ),
          body: SafeArea(
            child: result == null
                ? PageContent(
                    children: [
                      PageHeading(
                        controller.busy || !controller.hasLoaded
                            ? context.tr('Checking your result…')
                            : context.tr('Result unavailable'),
                        style: theme.textTheme.headlineMedium,
                      ),
                      const SizedBox(height: 16),
                      if (controller.busy || !controller.hasLoaded)
                        LinearProgressIndicator(
                          semanticsLabel: context.tr(
                            'Verifying result integrity',
                          ),
                        ),
                      if (controller.error != null)
                        Semantics(
                          liveRegion: true,
                          child: Text(context.trComposed(controller.error!)),
                        ),
                      const SizedBox(height: 16),
                      OutlinedButton(
                        onPressed:
                            !controller.hasLoaded ||
                                controller.navigationBlocked
                            ? null
                            : controller.load,
                        child: Text(context.tr('Check again')),
                      ),
                      ...footer,
                    ],
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      WidgetsBinding.instance.addPostFrameCallback(
                        (_) => mounted ? _arrive() : null,
                      );
                      final wide = mediaLayoutIsWide(context, constraints);
                      final actionsHeight = SaveActions.estimatedHeight(
                        context,
                        constraints.maxWidth,
                        controller: controller,
                      );
                      final pinned =
                          !wide && actionsHeight <= constraints.maxHeight * .4;
                      final name =
                          controller.resultName ??
                          (inputName != null
                              ? defaultResultName(
                                  job,
                                  inputName,
                                  result.file.path.split('.').last,
                                )
                              : job == null
                              ? context.tr('Converted file')
                              : jobLabel(job, AppStrings.of(context)));
                      final sections = _Sections(
                        controller: controller,
                        actionsKey: _actionsKey,
                        artifact: artifact!,
                        name: name,
                        media: media!,
                        onDetails: () => _details(context, artifact),
                        onDone: () => _done(context),
                        backLabel: backLabel,
                        note: result.bytes > artifact.sourceBytes
                            ? video == null
                                  ? context.tr(
                                      'Your original is already smaller. Keep it if you do not need this audio format.',
                                    )
                                  : job?.compressionPreset ==
                                        CompressionPreset.smaller
                                  ? context.tr(
                                      'Your original is already smaller. Keep it if you do not need a new copy.',
                                    )
                                  : job?.compressionPreset != null
                                  ? context.tr(
                                      'Try the Smaller quality, or keep your original.',
                                    )
                                  : context.tr(
                                      'Try Make smaller for a smaller file.',
                                    )
                            : null,
                      );
                      final content = PageContent.media(
                        header: sections.header(context),
                        primary: sections.primary(context, wide: wide),
                        secondary: sections.secondary(
                          context,
                          wide: wide,
                          pinned: pinned,
                        ),
                      );
                      // One stable structure keeps the preview's state while the
                      // bar moves between pinned and inline.
                      return Column(
                        children: [
                          Expanded(child: content),
                          if (pinned)
                            Material(
                              color: theme.colorScheme.surfaceContainer,
                              elevation: 3,
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 600,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      12,
                                      16,
                                      12,
                                    ),
                                    child: SaveActions(
                                      key: _actionsKey,
                                      controller: controller,
                                      pinned: true,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
          ),
        ),
      );
    },
  );
}

/// The result's content blocks, arranged for narrow, inline-action and wide
/// layouts.
class _Sections {
  _Sections({
    required this.controller,
    required this.actionsKey,
    required this.artifact,
    required this.name,
    required this.media,
    required this.onDetails,
    required this.onDone,
    required this.backLabel,
    required this.note,
  });
  final ResultController controller;
  final GlobalKey actionsKey;
  final ResultArtifact artifact;
  final String name;
  final MediaInfo media;
  final VoidCallback onDetails, onDone;
  final String backLabel;
  final String? note;

  /// An audio result whose source was a video file (judged by the original's
  /// name; unknown names keep the plain size comparison).
  bool get _extractedFromVideo {
    final job = controller.job;
    if (job == null || job.request.operation != JobOperation.audio) {
      return false;
    }
    final name = controller.session.jobDisplayName(job);
    final extension = name == null || !name.contains('.')
        ? null
        : name.split('.').last.toLowerCase();
    return const {
      'mp4',
      'm4v',
      'mov',
      'mkv',
      'webm',
      'avi',
      '3gp',
      'mpg',
      'mpeg',
      'ts',
    }.contains(extension);
  }

  int? get _limit => controller.job?.request.videoSettings?.targetBytes;

  /// Amber caution banner for a result over its size limit.
  List<Widget> header(BuildContext context) {
    if (!controller.oversized) return const [];
    final colors = ClipSailColors.of(context);
    final theme = Theme.of(context);
    final limit = _limit;
    final over = limit == null ? null : artifact.result.bytes - limit;
    final title = limit != null && over != null && over > 0
        ? context.tr('{0} over your {1} limit', [
            mediaSize(over, context.numbers),
            mediaSize(limit, context.numbers),
          ])
        : context.tr('Larger than your size limit');
    return [
      DecoratedBox(
        decoration: BoxDecoration(
          color: colors.cautionContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber, color: colors.onCautionContainer),
              const SizedBox(width: 12),
              Expanded(
                child: MergeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: colors.onCautionContainer,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        context.tr(
                          'The result is checked and usable. Saving or sharing uses this larger file.',
                        ),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.onCautionContainer,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 16),
    ];
  }

  Widget _nameRow(BuildContext context) {
    final theme = Theme.of(context);
    final meta = mediaMetaLine(
      media,
      artifact.result.file.path.split('.').last,
      (source, [values = const []]) => context.tr(source, values),
      context.numbers,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  container: true,
                  child: Text(
                    name,
                    style: theme.textTheme.titleLarge,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
            RenameResultAction(controller: controller),
          ],
        ),
        if (meta.isNotEmpty)
          Semantics(
            container: true,
            child: Text(
              meta,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        if (controller.nameWarning != null) ...[
          const SizedBox(height: 8),
          Semantics(
            container: true,
            child: Text(context.trComposed(controller.nameWarning!)),
          ),
        ],
      ],
    );
  }

  Widget _savings() => ResultSavings(
    before: artifact.sourceBytes,
    after: artifact.result.bytes,
    extractedFromVideo: _extractedFromVideo,
    note: note,
    limitBytes: controller.oversized ? _limit : null,
  );

  Widget _chips() {
    final job = controller.job;
    if (job == null) return const SizedBox.shrink();
    return MediaEditSummary(edits: job.request.edits, compact: true);
  }

  Widget _list(BuildContext context) {
    final blocked = controller.navigationBlocked;
    final scheme = Theme.of(context).colorScheme;
    final rows = <Widget>[
      ResultPresetAction(controller: controller),
      ListTile(
        enabled: !blocked,
        leading: const Icon(Icons.info_outline),
        title: Text(context.tr('Media details')),
        trailing: const Icon(Icons.chevron_right),
        onTap: blocked ? null : onDetails,
      ).nativeUiId(NativeUiIds.job(controller.jobId, 'details')),
      ListTile(
        enabled: !blocked,
        leading: Icon(
          controller.queueOrigin ? Icons.arrow_back : Icons.add_circle_outline,
        ),
        title: Text(backLabel),
        trailing: const Icon(Icons.chevron_right),
        onTap: blocked ? null : onDone,
      ).nativeUiId(NativeUiIds.job(controller.jobId, 'back')),
    ];
    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: rows),
    );
  }

  Widget _message(BuildContext context) => controller.actionMessage == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Semantics(
            container: true,
            liveRegion: true,
            child: Text(context.trComposed(controller.actionMessage!)),
          ),
        );

  Widget _actionsCard() => CardSurface(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: SaveActions(key: actionsKey, controller: controller),
    ),
  );

  List<Widget> primary(BuildContext context, {required bool wide}) {
    final chips = _chips();
    return [
      ResultPreview(controller: controller),
      if (!wide) ...[const SizedBox(height: 16), _nameRow(context)],
      const SizedBox(height: 16),
      _savings(),
      if (!wide) ...[const SizedBox(height: 16), chips],
    ];
  }

  List<Widget> secondary(
    BuildContext context, {
    required bool wide,
    required bool pinned,
  }) => [
    if (wide) ...[_nameRow(context), const SizedBox(height: 16), _chips()],
    if (!pinned) ...[const SizedBox(height: 16), _actionsCard()],
    _message(context),
    const SizedBox(height: 16),
    _list(context),
    const ResultTrustFooter(),
  ];
}
