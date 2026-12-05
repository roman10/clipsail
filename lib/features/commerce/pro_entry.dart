import 'package:flutter/material.dart';

import '../../app/converter_session.dart';
import 'pro_page.dart';

/// Plans are a separate user action, never permission to resume an import or
/// Start. The caller's route and reviewed source must still own this intent.
Future<void> showProPlans(
  BuildContext context, {
  required ConverterSession session,
  required SelectedSource? reviewedSource,
}) async {
  if (!context.mounted) return;
  final route = ModalRoute.of(context);
  final commerce = session.commerce;
  bool current() =>
      context.mounted &&
      route?.isCurrent == true &&
      identical(session.source, reviewedSource) &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
  if (commerce == null || session.isBusy || !current()) return;
  await session.withAppTools(() async {
    if (!current()) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => ProPage(commerce: commerce)),
    );
  });
}
