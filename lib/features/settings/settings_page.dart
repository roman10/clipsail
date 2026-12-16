import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../branding/app_identity.dart';
import '../../diagnostics/diagnostic_report.dart';
import '../../l10n/app_language.dart';
import '../../l10n/app_strings.dart';
import '../../shared/native_ui_ids.dart';
import '../../shared/widgets/page_content.dart';
import '../../shared/widgets/settings_group.dart';
import '../../shared/widgets/settings_row.dart';
import '../help/contact_support_page.dart';
import 'open_source_page.dart';
import 'project_link.dart';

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
    this.language,
    this.onLanguageChanged,
  });
  final VoidCallback? onStorage, onHelp, onPrivacy, onSupportReport;
  final bool storageUnavailable;
  final Widget? processingNotifications;
  final VoidCallback? onPro;
  final bool showPro;
  final AppLanguage? language;
  final Future<void> Function(AppLanguage?)? onLanguageChanged;

  @override
  Widget build(BuildContext context) {
    final pro = ClipSailColors.of(context);
    return PageContent(
      children: [
        if (showPro)
          SettingsGroup(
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
              subtitle: context.tr('Plans & purchases'),
              onTap: onPro,
            ),
          ),
        SettingsGroupHeading(context.tr('App')),
        SettingsGroup(
          child: Column(
            children: [
              if (onLanguageChanged != null) ...[
                _LanguageSetting(
                  language: language,
                  onChanged: onLanguageChanged!,
                ),
                const Divider(height: 1),
              ],
              SettingsRow(
                icon: Icons.storage_outlined,
                title: context.tr('App storage'),
                subtitle: storageUnavailable
                    ? context.tr(
                        'Storage could not be loaded. Reload saved jobs from Library to try again.',
                      )
                    : onStorage == null
                    ? context.tr(
                        'Available when the app is ready and no operation is running.',
                      )
                    : context.tr('Manage private copies'),
                onTap: onStorage,
              ),
              // The control owns its divider so unsupported platforms do not
              // leave an empty row or separator behind.
              ?processingNotifications,
            ],
          ),
        ),
        SettingsGroupHeading(context.tr('Help & support')),
        SettingsGroup(
          child: Column(
            children: [
              SettingsRow(
                icon: Icons.menu_book_outlined,
                title: context.tr('Help topics'),
                subtitle: context.tr(
                  'Formats, limits, saving and troubleshooting',
                ),
                onTap: onHelp,
              ),
              const Divider(height: 1),
              SettingsRow(
                icon: Icons.mail_outline,
                title: context.tr('Contact support'),
                subtitle: AppIdentity.supportEmail,
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(builder: (_) => const ContactSupportPage()),
                ),
              ),
              const Divider(height: 1),
              SettingsRow(
                icon: Icons.description_outlined,
                title: context.tr('Create support report'),
                subtitle: onSupportReport == null
                    ? context.tr(
                        'Available after saved jobs load and the current operation finishes.',
                      )
                    : null,
                onTap: onSupportReport,
              ),
            ],
          ),
        ),
        SettingsGroupHeading(context.tr('About ClipSail')),
        SettingsGroup(
          child: Column(
            children: [
              SettingsRow(
                icon: Icons.privacy_tip_outlined,
                title: context.tr('Privacy'),
                onTap: onPrivacy,
              ),
              const Divider(height: 1),
              SettingsRow(
                icon: Icons.code,
                title: context.tr('Open source'),
                subtitle: context.tr('Source code and third-party licenses'),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(builder: (_) => const OpenSourcePage()),
                ),
              ).nativeUiId(NativeUiIds.settingsOpenSource),
              const Divider(height: 1),
              SettingsRow(
                icon: Icons.language,
                title: context.tr('Website'),
                trailingIcon: Icons.open_in_new,
                onTap: () =>
                    openProjectLink(context, 'https://${AppIdentity.website}'),
              ),
            ],
          ),
        ),
        const _AppVersion(),
      ],
    );
  }
}

class _AppVersion extends StatefulWidget {
  const _AppVersion();

  @override
  State<_AppVersion> createState() => _AppVersionState();
}

class _AppVersionState extends State<_AppVersion> {
  late final _environment = DiagnosticEnvironment.fetch(
    Platform.operatingSystem,
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<DiagnosticEnvironment>(
    future: _environment,
    builder: (context, snapshot) {
      final info = snapshot.data;
      final version = switch (info) {
        null => context.tr('Reading app version…'),
        DiagnosticEnvironment(appVersion: 'unavailable') ||
        DiagnosticEnvironment(
          appBuild: 'unavailable',
        ) => context.tr('App version unavailable.'),
        DiagnosticEnvironment(:final appVersion, :final appBuild) => context.tr(
          'Version {0} · Build {1}',
          [appVersion, appBuild],
        ),
      };
      final theme = Theme.of(context);
      return Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Text(
          version,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    },
  );
}

class _LanguageSetting extends StatefulWidget {
  const _LanguageSetting({required this.language, required this.onChanged});

  final AppLanguage? language;
  final Future<void> Function(AppLanguage?) onChanged;

  @override
  State<_LanguageSetting> createState() => _LanguageSettingState();
}

class _LanguageSettingState extends State<_LanguageSetting> {
  bool _busy = false;

  Future<void> _chooseLanguage() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final selected = widget.language?.tag ?? 'system';
      final tag = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text(context.tr('App language')),
          children: [
            _option(context, 'system', context.tr('System default'), selected),
            for (final language in AppLanguage.values)
              _option(context, language.tag, language.nativeName, selected),
          ],
        ),
      );
      if (mounted && tag != null && tag != selected) {
        await widget.onChanged(AppLanguage.fromTag(tag));
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('Could not save the language. Try again.')),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _option(
    BuildContext context,
    String tag,
    String label,
    String selected,
  ) => SimpleDialogOption(
    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
    onPressed: () => Navigator.pop(context, tag),
    child: Semantics(
      selected: tag == selected,
      child: Row(
        children: [
          SizedBox(
            width: 24,
            height: 24,
            child: tag == selected ? const Icon(Icons.check) : null,
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(label)),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => SettingsRow(
    icon: Icons.language,
    title: context.tr('App language'),
    subtitle: widget.language?.nativeName ?? context.tr('System default'),
    onTap: _busy ? null : _chooseLanguage,
  );
}
