import 'package:flutter/material.dart';

import '../app/feature_policy.dart';
import '../jobs/job_record.dart';
import '../jobs/compression_preset.dart';
import '../shared/media_edit_labels.dart';
import '../shared/native_ui_ids.dart';
import '../shared/widgets/page_content.dart';
import 'preset_store.dart';
import 'saved_preset.dart';
import '../l10n/app_strings.dart';

/// Management is deliberately separate from conversion admission. [onUse] must
/// resolve against the current input and present its plan before starting work.
class PresetsPage extends StatefulWidget {
  const PresetsPage({
    super.key,
    required this.store,
    this.onUse,
    this.reviewedRequest,
    this.reviewedQuality,
    this.operation,
    this.startWithSave = false,
  });
  final PresetStore store;
  final Future<void> Function(SavedPreset)? onUse;
  final JobRequest? reviewedRequest;
  final CompressionPreset? reviewedQuality;
  final JobOperation? operation;
  final bool startWithSave;
  @override
  State<PresetsPage> createState() => _PresetsPageState();
}

class _PresetsPageState extends State<PresetsPage> {
  List<SavedPreset> _presets = const [];
  bool _busy = true;
  String? _error;
  bool get _allowed => widget.store.policy.allows(AppFeature.savedPresets);
  @override
  void initState() {
    super.initState();
    _load().then((_) {
      if (mounted &&
          widget.startWithSave &&
          _allowed &&
          widget.reviewedRequest != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _save();
        });
      }
    });
  }

  Future<void> _load() async {
    try {
      final loaded = await widget.store.load();
      if (mounted) {
        setState(() {
          _presets = loaded.presets;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Presets could not be read. Existing saved settings were retained.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _perform(Future<void> Function() operation) async {
    if (!mounted || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
      await _load();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'The preset could not be changed. Review it and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _name(String title, String initial) async {
    final form = GlobalKey<FormState>();
    var name = initial;
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Form(
          key: form,
          child: TextFormField(
            initialValue: initial,
            autofocus: true,
            maxLength: 100,
            decoration: InputDecoration(labelText: context.tr('Preset name')),
            onChanged: (value) => name = value,
            validator: (value) =>
                value == null ||
                    value.trim().isEmpty ||
                    value.trim().length > 100 ||
                    value.runes.any((c) => c < 32 || c == 127)
                ? context.tr('Enter a name without control characters.')
                : null,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(context, name.trim());
              }
            },
            child: Text(context.tr('Save')),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    final name = await _name(
      context.tr('Save as preset'),
      context.tr('My preset'),
    );
    if (name != null) {
      await _perform(() async {
        await widget.store.create(
          name,
          widget.reviewedRequest!,
          quality: widget.reviewedQuality,
        );
      });
    }
  }

  Future<void> _menu(SavedPreset preset, String action) async {
    if (action == 'use') {
      if (widget.onUse != null) await _perform(() => widget.onUse!(preset));
      return;
    }
    if (action == 'rename' || action == 'duplicate') {
      final name = await _name(
        context.tr(action == 'rename' ? 'Rename preset' : 'Duplicate preset'),
        action == 'rename'
            ? preset.name
            : context.tr('{0} copy', [preset.name]),
      );
      if (name != null) {
        await _perform(() async {
          if (action == 'rename') {
            await widget.store.rename(preset, name);
          } else {
            await widget.store.duplicate(preset, name);
          }
        });
      }
    } else if (action == 'update') {
      final confirmed = await _confirm(
        context.tr('Replace these saved settings?'),
        context.tr(
          'Use the currently reviewed settings for {0}. Admitted conversions keep their original settings.',
          [preset.name],
        ),
      );
      if (confirmed) {
        await _perform(() async {
          await widget.store.update(
            preset,
            widget.reviewedRequest!,
            quality: widget.reviewedQuality,
          );
        });
      }
    } else if (action == 'delete') {
      if (await _confirm(
        context.tr('Delete {0}?', [preset.name]),
        context.tr('Existing conversions and files are kept.'),
      )) {
        await _perform(() => widget.store.delete(preset));
      }
    }
  }

  Future<bool> _confirm(String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.tr('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.tr('Confirm')),
            ),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.tr('Presets')).nativeUiId(NativeUiIds.presetsRoute),
    ),
    body: SafeArea(
      child: PageContent(
        children: [
          if (_busy)
            LinearProgressIndicator(
              semanticsLabel: context.tr('Loading saved presets'),
            ),
          if (!_allowed)
            Text(
              context.tr(
                'Custom presets are not available in this build. Built-in actions remain available.',
              ),
            ),
          if (_allowed && widget.reviewedRequest != null)
            FilledButton.icon(
              onPressed: _busy ? null : _save,
              icon: const Icon(Icons.bookmark_add_outlined),
              label: Text(context.tr('Save as preset')),
            ).nativeUiId(NativeUiIds.presetsSaveCurrent),
          if (_error != null) ...[
            Semantics(
              liveRegion: true,
              child: Text(context.trComposed(_error!)),
            ),
            TextButton(
              onPressed: _busy
                  ? null
                  : () {
                      setState(() => _busy = true);
                      _load();
                    },
              child: Text(context.tr('Try again')),
            ),
          ],
          for (final preset in [...SavedPreset.builtIns, ..._presets].where(
            (preset) =>
                widget.operation == null ||
                preset.request.operation == widget.operation,
          ))
            Card(
              child: ListTile(
                title: Text(preset.displayName(AppStrings.of(context))),
                subtitle: Text(
                  [
                    preset.builtIn
                        ? context.tr('Built-in')
                        : context.tr('Version {0}', [preset.version]),
                    ...mediaEditLabels(
                      preset.request.edits,
                      AppStrings.of(context),
                    ),
                  ].join(' · '),
                ),
                onTap:
                    _busy ||
                        widget.onUse == null ||
                        (!preset.builtIn && !_allowed)
                    ? null
                    : () => _menu(preset, 'use'),
                trailing: !_allowed
                    ? null
                    : PopupMenuButton<String>(
                        tooltip: context.tr('Manage {0}', [
                          preset.displayName(AppStrings.of(context)),
                        ]),
                        enabled: !_busy,
                        onSelected: (action) => _menu(preset, action),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'duplicate',
                            child: Text(context.tr('Duplicate')),
                          ),
                          if (!preset.builtIn) ...[
                            PopupMenuItem(
                              value: 'rename',
                              child: Text(context.tr('Rename')),
                            ),
                            if (widget.reviewedRequest != null)
                              PopupMenuItem(
                                value: 'update',
                                child: Text(
                                  context.tr('Update with reviewed settings'),
                                ),
                              ),
                            PopupMenuItem(
                              value: 'delete',
                              child: Text(context.tr('Delete')),
                            ),
                          ],
                        ],
                      ),
              ),
            ),
        ],
      ),
    ),
  );
}
