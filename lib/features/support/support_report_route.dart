import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/converter_session.dart';
import '../../diagnostics/diagnostic_controller.dart';
import '../../diagnostics/diagnostic_page.dart';
import '../../diagnostics/diagnostic_report.dart';
import '../../diagnostics/diagnostic_store.dart';
import '../../media/media_types.dart';
import '../../platform/media_platform.dart';
import '../../l10n/app_strings.dart';

/// This explicit user action owns preparation, preview and export until the
/// route closes. Merely opening Help never initializes the engine or a report.
Future<void> openSupportReport(
  BuildContext context,
  ConverterSession session,
) => session.withAppTools(() async {
  final controller = DiagnosticController(
    DiagnosticStore(session.jobs.store.root),
    session.jobs.platform ?? MethodResultPlatform(),
  );
  try {
    await controller.initialize();
    final environment = await DiagnosticEnvironment.fetch(
      Platform.operatingSystem,
    );
    EngineInfo? engine;
    try {
      engine = await session.engine.initialize();
    } catch (_) {
      /* Report remains usable without engine facts. */
    }
    final report = DiagnosticReport.build(
      environment,
      engine,
      session.jobs.retainedRecords,
    );
    if (!context.mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => DiagnosticPage(controller: controller, report: report),
      ),
    );
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.tr(
              'The support report could not be prepared. Your media and earlier reports were retained. Try again when storage is available.',
            ),
          ),
        ),
      );
    }
  } finally {
    controller.dispose();
  }
});
