import 'package:flutter/material.dart';

import 'cache_maintenance.dart';
import '../l10n/app_strings.dart';

class StoragePage extends StatefulWidget {
  const StoragePage({
    super.key,
    required this.maintenance,
    this.retentionEnabled = false,
  });
  final CacheMaintenance maintenance;
  final bool retentionEnabled;
  @override
  State<StoragePage> createState() => _StoragePageState();
}

class _StoragePageState extends State<StoragePage> {
  CacheInventory? inventory;
  bool busy = true;
  String status = 'Checking private storage…';
  String size(int bytes) => '${context.numbers.fixed(bytes / 1000000, 2)} MB';
  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    try {
      final retained = await widget.maintenance.recoverTrash();
      final value = await widget.maintenance.inventory();
      if (mounted) {
        setState(() {
          inventory = value;
          busy = false;
          status = retained == 0 ? 'Storage checked.' : 'Some earlier cleanup could not finish. Its private files were retained.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          status = 'Storage could not be checked safely. Files were retained.';
        });
      }
    }
  }

  Future<void> clean() async {
    final reviewed = inventory!.candidates;
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Clear unused temporary copies?')),
        scrollable: true,
        content: Text(
          context.tr(
            'Remove {0} unused private copies ({1})? Originals, saved jobs, completed results, reviewed reports and external copies stay available. Changed or newly referenced copies will be skipped.',
            [reviewed.length, size(inventory!.reclaimableBytes)],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('Keep copies')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('Clear copies')),
          ),
        ],
      ),
    );
    if (agreed != true || !mounted) return;
    setState(() {
      busy = true;
      status = 'Clearing unused private copies…';
    });
    try {
      final result = await widget.maintenance.clean(reviewed);
      final value = await widget.maintenance.inventory();
      if (mounted) {
        setState(() {
          inventory = value;
          status =
              'Cleared ${result.removed} temporary copies (${size(result.bytes)}). Skipped ${result.skipped} changed or protected copies.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => status = 'Cleanup did not finish. Previously committed cleanup will be checked on restart; other files were retained.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(title: Text(context.tr('App storage'))),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              widget.retentionEnabled
                  ? context.tr(
                      'Unused temporary files expire after 24 hours and staged inputs after seven days, checked on launch, return to the app and hourly while idle. Active work, your current selection and uncertain-save dependencies stay protected. Completed results stay until explicitly deleted in Library. Removing a Library entry only hides it. Originals and external saved copies are never removed.',
                    )
                  : context.tr(
                      'Manage private temporary copies. Inputs used by saved jobs or your current selection are retained, including interrupted jobs. Completed results and reviewed reports remain until a separate explicit deletion. No automatic expiry is currently enabled. Removing a Library entry only hides it; use Delete app result in Library to remove a completed output. External saved copies are separate.',
                    ),
            ),
            const SizedBox(height: 16),
            if (inventory case final value?) ...[
              Text(context.tr('Managed storage: {0}', [size(value.bytes)])),
              Text(
                context.tr(
                  'Logical file bytes in app storage, excluding the installed app and external saved copies. This is not available device space.',
                ),
              ),
              for (final category in value.categories.entries)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.trComposed(category.key)),
                  subtitle: Text(size(category.value)),
                ),
              Text(
                context.tr('Unused temporary copies: {0} ({1})', [
                  value.candidates.length,
                  size(value.reclaimableBytes),
                ]),
              ),
              for (final warning in value.warnings)
                Text(context.trComposed(warning)),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: busy || value.candidates.isEmpty ? null : clean,
                child: Text(context.tr('Clear unused temporary copies')),
              ),
              for (final candidate in value.candidates)
                ListTile(
                  title: Text(context.trComposed(candidate.label)),
                  subtitle: Text(size(candidate.bytes)),
                ),
            ],
            const SizedBox(height: 12),
            Text(context.trComposed(status)),
            if (busy) const LinearProgressIndicator(),
            TextButton(
              onPressed: busy
                  ? null
                  : () {
                      setState(() => busy = true);
                      refresh();
                    },
              child: Text(context.tr('Refresh storage')),
            ),
          ],
        ),
      ),
    ),
  );
}
