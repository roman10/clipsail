import 'package:flutter/material.dart';

import '../app/feature_policy.dart';
import '../jobs/job_record.dart';
import '../jobs/compression_preset.dart';
import '../shared/media_edit_labels.dart';
import '../shared/widgets/page_content.dart';
import 'preset_store.dart';
import 'saved_preset.dart';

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
            decoration: const InputDecoration(labelText: 'Preset name'),
            onChanged: (value) => name = value,
            validator: (value) =>
                value == null ||
                    value.trim().isEmpty ||
                    value.trim().length > 100 ||
                    value.runes.any((c) => c < 32 || c == 127)
                ? 'Enter a name without control characters.'
                : null,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(context, name.trim());
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    final name = await _name('Save as preset', 'My preset');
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
        action == 'rename' ? 'Rename preset' : 'Duplicate preset',
        action == 'rename' ? preset.name : '${preset.name} copy',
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
        'Replace these saved settings?',
        'Use the currently reviewed settings for ${preset.name}. Admitted conversions keep their original settings.',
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
        'Delete ${preset.name}?',
        'Existing conversions and files are kept.',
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
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Confirm'),
            ),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Presets')),
    body: SafeArea(
      child: PageContent(
        children: [
          if (_busy)
            const LinearProgressIndicator(
              semanticsLabel: 'Loading saved presets',
            ),
          if (!_allowed)
            const Text(
              'Custom presets are not available in this build. Built-in actions remain available.',
            ),
          if (_allowed && widget.reviewedRequest != null)
            FilledButton.icon(
              onPressed: _busy ? null : _save,
              icon: const Icon(Icons.bookmark_add_outlined),
              label: const Text('Save as preset'),
            ),
          if (_error != null) ...[
            Semantics(liveRegion: true, child: Text(_error!)),
            TextButton(
              onPressed: _busy
                  ? null
                  : () {
                      setState(() => _busy = true);
                      _load();
                    },
              child: const Text('Try again'),
            ),
          ],
          for (final preset in [...SavedPreset.builtIns, ..._presets].where(
            (preset) =>
                widget.operation == null ||
                preset.request.operation == widget.operation,
          ))
            Card(
              child: ListTile(
                title: Text(preset.name),
                subtitle: Text(
                  [
                    preset.builtIn ? 'Built-in' : 'Version ${preset.version}',
                    ...mediaEditLabels(preset.request.edits),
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
                        tooltip: 'Manage ${preset.name}',
                        enabled: !_busy,
                        onSelected: (action) => _menu(preset, action),
                        itemBuilder: (_) => [
                          const PopupMenuItem(
                            value: 'duplicate',
                            child: Text('Duplicate'),
                          ),
                          if (!preset.builtIn) ...[
                            const PopupMenuItem(
                              value: 'rename',
                              child: Text('Rename'),
                            ),
                            if (widget.reviewedRequest != null)
                              const PopupMenuItem(
                                value: 'update',
                                child: Text('Update with reviewed settings'),
                              ),
                            const PopupMenuItem(
                              value: 'delete',
                              child: Text('Delete'),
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
