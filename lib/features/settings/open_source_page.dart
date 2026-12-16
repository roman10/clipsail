import 'package:flutter/material.dart';

import '../../branding/app_identity.dart';
import '../../l10n/app_strings.dart';
import '../../shared/native_ui_ids.dart';
import '../../shared/widgets/page_content.dart';
import '../../shared/widgets/settings_group.dart';
import '../../shared/widgets/settings_row.dart';
import 'project_link.dart';

class OpenSourcePage extends StatelessWidget {
  const OpenSourcePage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('Open source'))),
    body: SafeArea(
      child: PageContent(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
            child: Text(
              context.tr(
                'ClipSail’s original code is licensed under the Apache License 2.0.',
              ),
            ),
          ),
          SettingsGroup(
            child: Column(
              children: [
                SettingsRow(
                  icon: Icons.code,
                  title: context.tr('View source on GitHub'),
                  subtitle: AppIdentity.sourceRepository,
                  trailingIcon: Icons.open_in_new,
                  onTap: () => openProjectLink(
                    context,
                    'https://github.com/${AppIdentity.sourceRepository}',
                  ),
                ),
                const Divider(height: 1),
                SettingsRow(
                  icon: Icons.description_outlined,
                  title: context.tr('Third-party licenses'),
                  subtitle: context.tr('Available offline'),
                  onTap: () => showLicensePage(
                    context: context,
                    applicationName: AppIdentity.name,
                  ),
                ).nativeUiId(NativeUiIds.thirdPartyLicenses),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
