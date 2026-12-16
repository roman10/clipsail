import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../branding/app_identity.dart';
import '../../l10n/app_strings.dart';
import '../../shared/widgets/page_content.dart';
import '../../shared/widgets/settings_group.dart';
import '../../shared/widgets/settings_row.dart';

class ContactSupportPage extends StatelessWidget {
  const ContactSupportPage({super.key});

  Future<void> _copyEmail(BuildContext context) async {
    String message;
    try {
      await Clipboard.setData(
        const ClipboardData(text: AppIdentity.supportEmail),
      );
      message = 'Support email copied.';
    } catch (_) {
      message =
          'The email could not be copied. Select the address above to copy it.';
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(context.trComposed(message))));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('Contact support'))),
    body: SafeArea(
      child: PageContent(
        children: [
          SettingsGroup(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Semantics(
                    identifier: 'support-contact-email',
                    label: context.tr('Support email'),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: const SelectableText(AppIdentity.supportEmail),
                    ),
                  ),
                ),
                const Divider(height: 1),
                SettingsRow(
                  icon: Icons.copy_outlined,
                  title: context.tr('Copy support email'),
                  trailingIcon: null,
                  onTap: () => _copyEmail(context),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
