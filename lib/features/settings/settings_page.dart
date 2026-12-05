import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../shared/widgets/page_heading.dart';
import '../../shared/widgets/page_content.dart';
import '../../shared/widgets/settings_row.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    this.onStorage,
    this.onHelp,
    this.onPrivacy,
    this.onSupportReport,
    this.storageUnavailable = false,
    this.processingNotifications,
    this.onPro,
    this.showPro = false,
  });
  final VoidCallback? onStorage, onHelp, onPrivacy, onSupportReport;
  final bool storageUnavailable;
  final Widget? processingNotifications;
  final VoidCallback? onPro;
  final bool showPro;

  @override
  Widget build(BuildContext context) {
    final pro = ClipSailColors.of(context);
    return PageContent(
      children: [
        if (showPro)
          _SettingsGroup(
            child: SettingsRow(
              icon: Icons.workspace_premium_outlined,
              leading: DecoratedBox(
                decoration: BoxDecoration(
                  color: pro.proContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Icon(
                    Icons.workspace_premium_outlined,
                    color: pro.onProContainer,
                    size: 22,
                  ),
                ),
              ),
              title: 'ClipSail Pro',
              subtitle: 'Plans & purchases',
              onTap: onPro,
            ),
          ),
        const _SectionHeading('App'),
        _SettingsGroup(
          child: Column(
            children: [
              SettingsRow(
                icon: Icons.storage_outlined,
                title: 'App storage',
                subtitle: storageUnavailable
                    ? 'Storage could not be loaded. Reload saved jobs from Library to try again.'
                    : onStorage == null
                    ? 'Available when the app is ready and no operation is running.'
                    : 'Manage private copies',
                onTap: onStorage,
              ),
              // The control owns its divider so unsupported platforms do not
              // leave an empty row or separator behind.
              ?processingNotifications,
            ],
          ),
        ),
        const _SectionHeading('Support & information'),
        _SettingsGroup(
          child: Column(
            children: [
              SettingsRow(
                icon: Icons.help_outline,
                title: 'Help and support',
                onTap: onHelp,
              ),
              const Divider(height: 1),
              SettingsRow(
                icon: Icons.description_outlined,
                title: 'Create support report',
                subtitle: onSupportReport == null
                    ? 'Available after saved jobs load and the current operation finishes.'
                    : null,
                onTap: onSupportReport,
              ),
              const Divider(height: 1),
              SettingsRow(
                icon: Icons.privacy_tip_outlined,
                title: 'Privacy',
                onTap: onPrivacy,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 24, left: 4, bottom: 10),
    child: PageHeading(
      title,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        letterSpacing: .8,
      ),
    ),
  );
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerLowest,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
    ),
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}
