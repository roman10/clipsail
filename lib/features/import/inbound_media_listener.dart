import 'dart:async';

import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../shared/review_page_route.dart';

import '../../app/conversion_task.dart';
import '../../app/feature_policy.dart';
import 'source_page.dart';
import '../../app/converter_session.dart';
import '../../inputs/input_types.dart';
import '../../platform/inbound_platform.dart';
import '../configure/audio_configure_page.dart';
import '../configure/configure_page.dart';
import '../configure/source_summary_card.dart';
import 'action_chooser.dart';
import '../processing/processing_page.dart';
import '../../l10n/app_strings.dart';

/// True while the inbound banner is on screen. A [Scaffold] without an app bar
/// keeps the status-bar inset in its body even though the banner already
/// consumed it, so top-chrome pages (the Library) read this to drop the
/// duplicate inset instead of leaving a blank gap under the banner.
final inboundBannerVisible = ValueNotifier<bool>(false);

/// Native delivery only stages a private copy. A deliberate Review action
/// adopts its verified receipt and asks for a task; it never starts conversion.
class InboundMediaListener extends StatefulWidget {
  const InboundMediaListener({super.key, required this.session, this.platform});
  final ConverterSession session;
  final MethodInboundPlatform? platform;
  @override
  State<InboundMediaListener> createState() => _InboundMediaListenerState();
}

/// Provider names are untrusted display text: strip path parts and control
/// characters, then elide. Falls back to a numbered label.
String _sharedFileLabel(InboundDelivery item, int index) {
  final raw = index < item.names.length ? item.names[index] : null;
  var name = (raw ?? '')
      .replaceAll(
        RegExp(r'[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]'),
        ' ',
      )
      .split(RegExp(r'[\\/]'))
      .last
      .trim();
  if (name.isEmpty) return 'Shared file ${index + 1}';
  const max = 48;
  if (name.runes.length > max) {
    final runes = name.runes.toList();
    name =
        '${String.fromCharCodes(runes.take(max - 12))}…${String.fromCharCodes(runes.skip(runes.length - 10))}';
  }
  return name;
}

class _InboundMediaListenerState extends State<InboundMediaListener>
    with WidgetsBindingObserver {
  late final MethodInboundPlatform _platform;
  StreamSubscription<void>? _events;
  List<InboundDelivery> _deliveries = [];
  bool _reading = false, _again = false, _reviewing = false;
  ScaffoldMessengerState? _messenger;
  InboundDelivery? _displayed;
  String? _bannerState;
  ModalRoute<dynamic>? _shellRoute;

  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool get _ownsShell =>
      mounted && _foreground && _shellRoute?.isCurrent == true;
  bool _currentDelivery(InboundDelivery item) {
    final current = _deliveries.firstOrNull;
    return current != null &&
        current.id == item.id &&
        current.status == item.status &&
        current.attempt == item.attempt &&
        current.count == item.count &&
        current.error == item.error;
  }

  @override
  void initState() {
    super.initState();
    _platform = widget.platform ?? MethodInboundPlatform();
    widget.session.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_connect());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shellRoute = ModalRoute.of(context);
    // Subscribe to current-route changes even without a new native event.
    ModalRoute.isCurrentOf(context);
    _changed();
  }

  Future<void> _connect() async {
    try {
      // Probe support before EventChannel.listen: Flutter reports absent event
      // plugins as framework errors, rather than delivering stream errors.
      await _platform.list();
      if (!mounted) return;
      _events = _platform.changes.listen((_) => _refresh(), onError: (_) {});
      await _refresh();
    } catch (_) {
      // Lab/test hosts and unsupported platforms have no inbound plugin.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _changed();
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (_reading) {
      _again = true;
      return;
    }
    _reading = true;
    try {
      do {
        _again = false;
        final items = await _platform.list();
        if (!mounted) return;
        _deliveries = items;
      } while (_again);
      _changed();
    } catch (_) {
      // Unsupported test/lab hosts have no inbound channel. A provider failure
      // is presented through a typed failed delivery instead of raw logs.
    } finally {
      _reading = false;
    }
  }

  bool get _supportsInboundBatch =>
      Theme.of(context).platform == TargetPlatform.android &&
      widget.session.features.allows(AppFeature.batch);

  void _changed() {
    if (!mounted || _reviewing) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _reviewing) return;
      final next = _deliveries.firstOrNull;
      final state = next == null
          ? null
          : '${next.id}:${next.status}:${next.error}:${widget.session.isBusy}:$_ownsShell';
      if (_bannerState == state) return;
      _bannerState = state;
      _messenger = ScaffoldMessenger.maybeOf(context);
      if (_displayed != null) _messenger?.removeCurrentMaterialBanner();
      _displayed = _deliveries.firstOrNull;
      final item = _displayed;
      inboundBannerVisible.value = item != null;
      if (item == null) return;
      final ready =
          item.isStaged || item.needsChoice || item.status == 'failed';
      _messenger?.showMaterialBanner(
        MaterialBanner(
          content: Text(
            item.status == 'failed'
                ? context.tr(
                    InputFailure(item.error ?? InputError.failed).message,
                  )
                : item.needsChoice
                ? context.tr(
                    _supportsInboundBatch
                        ? '{0} shared files. Choose files to review.'
                        : '{0} shared files. Choose one to convert.',
                    [item.count],
                  )
                : item.isStaged
                ? context.tr('Shared media is ready to review.')
                : context.tr('Making a private copy of shared media…'),
          ).nativeUiId(NativeUiIds.incomingStatus),
          actions: [
            if (ready && item.status != 'failed')
              TextButton(
                onPressed: !_ownsShell || widget.session.isBusy
                    ? null
                    : () => _review(item),
                child: Text(
                  item.needsChoice
                      ? context.tr('Choose file')
                      : context.tr('Review'),
                ),
              ).nativeUiId(NativeUiIds.incomingReview),
            if (ready)
              TextButton(
                onPressed: _ownsShell ? () => _dismiss(item) : null,
                child: Text(context.tr('Dismiss')),
              ).nativeUiId(NativeUiIds.incomingDismiss),
            if (!ready)
              const Padding(
                padding: EdgeInsets.all(12),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
          ],
        ),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _dismiss(InboundDelivery item) async {
    if (!_ownsShell || _reviewing || !_currentDelivery(item)) return;
    try {
      await _platform.dismiss(item.id);
      await _refresh();
    } catch (_) {
      /* Retain native ownership on failure. */
    }
  }

  Future<void> _review(InboundDelivery item) async {
    if (_reviewing ||
        !_ownsShell ||
        widget.session.isBusy ||
        !_currentDelivery(item)) {
      return;
    }
    // The banner may predate a native metadata refresh. Resolve names from the
    // current delivery without changing its identity, order or chosen index.
    item = _deliveries.first;
    _reviewing = true;
    _bannerState = null;
    // The pending review may change routes before a hide animation finishes.
    // Remove this banner's old layout before handing ownership to that route.
    _messenger?.removeCurrentMaterialBanner();
    inboundBannerVisible.value = false;
    try {
      final navigator = Navigator.of(context, rootNavigator: true);
      if (item.needsChoice) {
        final canBatch = _supportsInboundBatch;
        bool chosen = false;
        final index = await showDialog<int>(
          context: context,
          useRootNavigator: true,
          builder: (choiceContext) {
            final route = ModalRoute.of(choiceContext);
            void choose(int index) {
              if (chosen ||
                  !mounted ||
                  !choiceContext.mounted ||
                  !_foreground ||
                  route?.isCurrent != true ||
                  widget.session.isBusy ||
                  !_currentDelivery(item)) {
                return;
              }
              chosen = true;
              Navigator.of(choiceContext).pop(index);
            }

            return SimpleDialog(
              title: Text(
                canBatch
                    ? choiceContext.tr('Review shared files')
                    : choiceContext.tr('Choose one shared file'),
              ),
              children: [
                Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    choiceContext.tr(
                      'Only files you choose are imported. Review settings before starting conversion.',
                    ),
                  ),
                ),
                if (canBatch) ...[
                  SimpleDialogOption(
                    onPressed: item.count <= 20 - widget.session.sources.length
                        ? () => choose(-1)
                        : null,
                    child: Text(
                      choiceContext.tr('Import all {0} shared files', [
                        item.count,
                      ]),
                    ),
                  ),
                  if (item.count > 20 - widget.session.sources.length)
                    Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        choiceContext.tr(
                          'A batch holds up to 20 files, including your current selection. Choose one file or share fewer files.',
                        ),
                      ),
                    ),
                ],
                for (var i = 0; i < item.count; i++)
                  SimpleDialogOption(
                    onPressed: () => choose(i),
                    child: Text(
                      _sharedFileLabel(item, i),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            );
          },
        );
        if (index != null &&
            _ownsShell &&
            !widget.session.isBusy &&
            _currentDelivery(item)) {
          if (index == -1) {
            final acquisition = widget.session.acquireInboundMany(
              item,
              _platform,
            );
            final review = navigator.push<void>(
              MaterialPageRoute(
                builder: (_) =>
                    SourcePage(loadSession: () async => widget.session),
              ),
            );
            await acquisition;
            await review;
          } else {
            await _platform.choose(item.id, index);
          }
        }
        return;
      }
      if (!item.isStaged) return;
      await widget.session.adoptInbound(
        item.attempt!,
        current: () => _ownsShell && _currentDelivery(item),
      );
      if (!mounted ||
          !_ownsShell ||
          !_currentDelivery(item) ||
          widget.session.acquisition != AcquisitionState.ready ||
          widget.session.source?.input.attempt != item.attempt) {
        return;
      }
      final reviewed = widget.session.source!;
      await _platform.dismiss(item.id);
      if (!mounted ||
          !_ownsShell ||
          widget.session.isBusy ||
          !identical(widget.session.source, reviewed)) {
        return;
      }
      bool taskChosen = false;
      final task = await showModalBottomSheet<ConversionTask>(
        context: context,
        useRootNavigator: true,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheetContext) {
          final route = ModalRoute.of(sheetContext);
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: ListenableBuilder(
                listenable: widget.session,
                builder: (context, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SourceSummaryCard(source: reviewed),
                    const SizedBox(height: 8),
                    Text(context.tr('Shared from another app')),
                    const SizedBox(height: 24),
                    ActionChooser(
                      session: widget.session,
                      source: reviewed,
                      enabled: identical(widget.session.source, reviewed),
                      // Keep the established native share-test review label.
                      heading: context.tr('What would you like to do?'),
                      onChoose: (task) {
                        if (!taskChosen &&
                            mounted &&
                            sheetContext.mounted &&
                            _foreground &&
                            route?.isCurrent == true &&
                            !widget.session.isBusy &&
                            identical(widget.session.source, reviewed)) {
                          taskChosen = true;
                          Navigator.of(sheetContext).pop(task);
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
      if (!mounted ||
          task == null ||
          !_ownsShell ||
          widget.session.isBusy ||
          !identical(widget.session.source, reviewed)) {
        return;
      }
      await navigator.push<void>(
        reviewPageRoute<void>(
          context: context,
          builder: (context) => task == ConversionTask.audio
              ? AudioConfigurePage(
                  session: widget.session,
                  onStart: (plan) =>
                      ProcessingPage.startAudio(context, widget.session, plan),
                )
              : ConfigurePage(
                  session: widget.session,
                  compression: task == ConversionTask.compress,
                  onStart: (plan) =>
                      ProcessingPage.start(context, widget.session, plan),
                ),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              context.tr(
                'Shared media could not be opened. Your files were retained. Try sharing it again.',
              ),
            ),
          ),
        );
      }
    } finally {
      _reviewing = false;
      if (mounted) await _refresh();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.session.removeListener(_changed);
    unawaited(_events?.cancel());
    // Not synchronous: listeners may be mid-teardown with this widget.
    scheduleMicrotask(() => inboundBannerVisible.value = false);
    // The enclosing ScaffoldMessenger is disposed by the application.
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
