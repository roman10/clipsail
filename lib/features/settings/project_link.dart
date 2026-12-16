import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_strings.dart';

Future<void> openProjectLink(BuildContext context, String url) async {
  try {
    final opened = await const MethodChannel('video_converter/media_platform')
        .invokeMethod<bool>('openProjectLink', {'url': url});
    if (opened == true) return;
  } on PlatformException {
    // Leave the address available when the system cannot open it.
  } on MissingPluginException {
    // Leave the address available on hosts without a link handler.
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.tr('Could not open the link.')),
      content: SelectableText(url),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr('Close')),
        ),
      ],
    ),
  );
}
