import 'package:flutter/material.dart';

import '../platform/file_types.dart';
import 'diagnostic_controller.dart';
import 'diagnostic_report.dart';
import 'diagnostic_store.dart';

class DiagnosticPage extends StatefulWidget {
  const DiagnosticPage({
    super.key,
    required this.controller,
    required this.report,
  });
  final DiagnosticController controller;
  final String report;
  @override
  State<DiagnosticPage> createState() => _DiagnosticPageState();
}

class _DiagnosticPageState extends State<DiagnosticPage> {
  late final TextEditingController text = TextEditingController(
    text: widget.report,
  );
  String status = 'Review and redact this report before saving or sharing.';
  bool get valid {
    try {
      DiagnosticReport.reviewedBytes(text.text);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(changed);
    text.addListener(changed);
  }

  void changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(changed);
    text.removeListener(changed);
    text.dispose();
    super.dispose();
  }

  void remove(String key) {
    try {
      text.text = DiagnosticReport.removeSection(text.text, key);
    } catch (_) {
      setState(
        () => status = 'Use a valid JSON object before removing a section.',
      );
    }
  }

  Future<void> export(ExportKind kind) async {
    // Freeze the exact visible text for this operation. The editor is disabled
    // until it finishes; no regeneration can reintroduce removed fields.
    final reviewed = text.text;
    setState(
      () => status = kind == ExportKind.save
          ? 'Choose where to save the reviewed report.'
          : 'Sharing reviewed report…',
    );
    try {
      final outcome = await widget.controller.export(reviewed, kind);
      if (!mounted) return;
      setState(
        () => status = switch (outcome) {
          FileActionOutcome.saved => 'Report saved and verified.',
          FileActionOutcome.canceled => 'Report action canceled. The reviewed report is retained in the app.',
          FileActionOutcome.handedOff =>
            'Reviewed report handed to the system share sheet.',
        },
      );
    } catch (error) {
      if (!mounted) return;
      setState(
        () => status =
            error is FileActionFailure &&
                error.code == FileActionError.outcomeUnknown
            ? 'The report save outcome is uncertain. Check its saved copy before saving again. The reviewed report is retained.'
            : 'The report could not be exported. The reviewed report is retained if a private copy was created.',
      );
    }
  }

  Future<void> check(DiagnosticRecord record) async {
    setState(
      () => status = 'Checking the earlier report copy without changing it…',
    );
    try {
      final result = await widget.controller.check(record.id);
      if (!mounted) return;
      setState(
        () => status = result == SaveCheckStatus.verified
            ? 'Earlier report copy verified.'
            : 'Earlier report copy is ${result.name}. It was left untouched; no save was retried.',
      );
    } catch (_) {
      if (mounted) {
        setState(
          () => status = 'The earlier report could not be checked. Its private copy was retained.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return PopScope(
      canPop: !controller.busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Diagnostic report')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const Text(
                'Edit or remove anything you do not want to include. Nothing is sent automatically. Saving and sharing use exactly the text shown below.',
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: (MediaQuery.sizeOf(context).height * .36).clamp(
                  180,
                  360,
                ),
                child: TextField(
                  key: const Key('diagnostic-editor'),
                  controller: text,
                  enabled: !controller.busy,
                  expands: true,
                  minLines: null,
                  maxLines: null,
                  textAlignVertical: TextAlignVertical.top,
                  keyboardType: TextInputType.multiline,
                  autocorrect: false,
                  enableSuggestions: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  enableIMEPersonalizedLearning: false,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                  decoration: const InputDecoration(
                    labelText: 'Reviewed JSON report',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              if (!valid)
                const Text(
                  'Use a valid JSON object of at most 64 KiB to export.',
                ),
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: controller.busy ? null : text.clear,
                    child: const Text('Clear report'),
                  ),
                  TextButton(
                    onPressed: controller.busy || !valid
                        ? null
                        : () => remove('device'),
                    child: const Text('Remove device details'),
                  ),
                  TextButton(
                    onPressed: controller.busy || !valid
                        ? null
                        : () => remove('operations'),
                    child: const Text('Remove operation summaries'),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(
                    onPressed: controller.busy || !valid
                        ? null
                        : () => export(ExportKind.save),
                    child: const Text('Save reviewed report'),
                  ),
                  OutlinedButton(
                    onPressed: controller.busy || !valid
                        ? null
                        : () => export(ExportKind.share),
                    child: const Text('Share reviewed report'),
                  ),
                  if (controller.busy)
                    TextButton(
                      onPressed: () async {
                        setState(() => status = 'Canceling report action…');
                        try {
                          await controller.cancel();
                        } catch (_) {
                          if (mounted) {
                            setState(
                              () => status = 'Cancellation could not be confirmed. Wait for the action outcome before saving again.',
                            );
                          }
                        }
                      },
                      child: const Text('Cancel report action'),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text(status),
              for (final warning in controller.store.warnings) Text(warning),
              if (controller.records.isNotEmpty) ...[
                const SizedBox(height: 16),
                Semantics(
                  identifier:
                      'latest-diagnostic-${controller.records.first.id}',
                  child: const Text('Reviewed reports kept in the app'),
                ),
                for (final record in controller.records.take(10))
                  ListTile(
                    title: Text(
                      'Report ${record.kind.name} · ${record.state.name}',
                    ),
                    subtitle: record.cleanupPending
                        ? const Text(
                            'A destination copy may remain. Check it before saving again.',
                          )
                        : null,
                    trailing: record.kind == ExportKind.save
                        ? Semantics(
                            identifier: 'check-report-${record.id}',
                            child: TextButton(
                              key: Key('check-report-${record.id}'),
                              onPressed: controller.busy
                                  ? null
                                  : () => check(record),
                              child: const Text('Check saved report'),
                            ),
                          )
                        : null,
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
