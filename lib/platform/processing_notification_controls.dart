import 'package:flutter/material.dart';

import '../shared/widgets/page_heading.dart';
import '../shared/widgets/settings_row.dart';
import 'processing_notifications.dart';
import '../l10n/app_strings.dart';

/// Optional notification access. Conversion never depends on the decision.
class ProcessingNotificationControls extends StatefulWidget {
  const ProcessingNotificationControls({
    required this.platform,
    this.enabled = true,
    this.runAction,
    this.compact = false,
    super.key,
  });
  final ProcessingNotifications platform;
  final bool enabled;

  /// Settings uses a summary row; lab entry points retain inline controls.
  final bool compact;

  /// Product owner reserves the full permission/settings operation atomically.
  final Future<void> Function(Future<void> Function())? runAction;

  @override
  State<ProcessingNotificationControls> createState() =>
      _ProcessingNotificationControlsState();
}

class _ProcessingNotificationControlsState
    extends State<ProcessingNotificationControls>
    with WidgetsBindingObserver {
  ProcessingNotificationAccess? _access;
  bool _working = false;
  bool _failed = false;
  int _read = 0;
  VoidCallback? _refreshDetails;

  void _update(VoidCallback change) {
    if (!mounted) return;
    setState(change);
    _refreshDetails?.call();
  }

  @override
  void didUpdateWidget(covariant ProcessingNotificationControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refreshDetails?.call();
      });
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    _refreshDetails = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final read = ++_read;
    try {
      final access = await widget.platform.status();
      if (mounted && read == _read) {
        _update(() {
          _access = access;
          _failed = false;
        });
      }
    } catch (_) {
      if (mounted && read == _read) _update(() => _failed = true);
    }
  }

  Future<void> _act(Future<void> Function() action) async {
    if (!mounted || !widget.enabled || _working) return;
    _update(() => _working = true);
    try {
      final run = widget.runAction;
      if (run == null) {
        await action();
      } else {
        await run(action);
      }
      await _refresh();
    } catch (_) {
      if (mounted) _update(() => _failed = true);
    } finally {
      if (mounted) _update(() => _working = false);
    }
  }

  Future<void> _openDetails() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => StatefulBuilder(
        builder: (context, updateSheet) {
          _refreshDetails = () {
            if (context.mounted) updateSheet(() {});
          };
          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: PageHeading(
                          context.tr('Processing notifications'),
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        tooltip: context.tr('Close'),
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _details(context),
                  if (_access == ProcessingNotificationAccess.enabled)
                    TextButton(
                      onPressed: widget.enabled && !_working
                          ? () => _act(widget.platform.openSettings)
                          : null,
                      child: Text(context.tr('Notification settings')),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
    _refreshDetails = null;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.compact) return _details(context);
    if (_access == ProcessingNotificationAccess.notApplicable ||
        (_access == null && !_failed)) {
      return const SizedBox.shrink();
    }
    return Column(
      children: [
        const Divider(height: 1),
        SettingsRow(
          icon: Icons.notifications_outlined,
          title: context.tr('Processing notifications'),
          value: _failed
              ? context.tr('Check')
              : _access == ProcessingNotificationAccess.enabled
              ? context.tr('On')
              : context.tr('Off'),
          onTap: widget.enabled ? _openDetails : null,
        ),
      ],
    );
  }

  Widget _details(BuildContext context) {
    if (_access == ProcessingNotificationAccess.notApplicable) {
      return const SizedBox.shrink();
    }
    final enabled = widget.enabled && !_working;
    if (_failed) {
      return TextButton(
        onPressed: enabled ? _refresh : null,
        child: Text(context.tr('Check processing notifications')),
      );
    }
    if (_access == null) return const SizedBox.shrink();
    if (_access == ProcessingNotificationAccess.enabled) {
      return Text(context.tr('Processing notifications are on.'));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr(
            'Processing notifications are off. Allow them to see progress and Cancel outside the app. Conversion still works; you can cancel in the app.',
          ),
        ),
        Wrap(
          spacing: 12,
          children: [
            if (_access == ProcessingNotificationAccess.permissionRequired)
              TextButton(
                onPressed: enabled
                    ? () => _act(() async {
                        await widget.platform.request();
                      })
                    : null,
                child: Text(context.tr('Allow notifications')),
              ),
            TextButton(
              onPressed: enabled
                  ? () => _act(widget.platform.openSettings)
                  : null,
              child: Text(context.tr('Notification settings')),
            ),
          ],
        ),
      ],
    );
  }
}
