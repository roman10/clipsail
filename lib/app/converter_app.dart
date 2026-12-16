import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../branding/app_identity.dart';

import '../features/library/library_page.dart';
import '../features/queue/shell_queue_page.dart';
import '../queue/queue_record.dart';
import '../features/settings/settings_page.dart';
import '../features/help/help_page.dart';
import '../features/help/privacy_page.dart';
import '../features/commerce/pro_entry.dart';
import '../features/support/support_report_route.dart';
import '../features/import/source_page.dart';
import '../features/import/inbound_media_listener.dart';
import '../features/processing/processing_page.dart';
import '../features/results/result_page.dart';
import '../inputs/input_types.dart';
import '../jobs/job_record.dart';
import '../l10n/app_language.dart';
import '../storage/storage_page.dart';
import '../platform/processing_notification_controls.dart';
import '../platform/processing_notifications.dart';
import 'converter_session.dart';
import 'library_return_scope.dart';
import 'app_theme.dart';
import 'conversion_task.dart';
import '../shared/adaptive.dart';
import '../shared/native_ui_ids.dart';
import '../shared/review_page_route.dart';
import '../l10n/app_strings.dart';

class ConverterApp extends StatefulWidget {
  const ConverterApp({
    super.key,
    this.loadSession,
    this.initialLanguage,
    this.saveLanguage,
  });

  final Future<ConverterSession> Function()? loadSession;
  final AppLanguage? initialLanguage;
  final Future<void> Function(AppLanguage?)? saveLanguage;

  @override
  State<ConverterApp> createState() => _ConverterAppState();
}

class _ConverterAppState extends State<ConverterApp> {
  late AppLanguage? _language = widget.initialLanguage;

  Future<void> _changeLanguage(AppLanguage? language) async {
    if (_language == language) return;
    await widget.saveLanguage?.call(language);
    if (mounted) setState(() => _language = language);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: AppIdentity.name,
    locale: _language?.locale,
    supportedLocales: AppLanguage.supportedLocales,
    localeListResolutionCallback: AppLanguage.resolve,
    localizationsDelegates: const [
      AppStrings.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ],
    debugShowCheckedModeBanner: false,
    builder: (_, child) => LibraryReturnScope(child: child!),
    theme: AppTheme.forBrightness(Brightness.light),
    darkTheme: AppTheme.forBrightness(Brightness.dark),
    home: ConverterShell(
      loadSession: widget.loadSession ?? ConverterSession.open,
      language: _language,
      onLanguageChanged: _changeLanguage,
    ),
  );
}

class ConverterShell extends StatefulWidget {
  const ConverterShell({
    super.key,
    required this.loadSession,
    this.language,
    this.onLanguageChanged,
  });
  final Future<ConverterSession> Function() loadSession;
  final AppLanguage? language;
  final Future<void> Function(AppLanguage?)? onLanguageChanged;

  @override
  State<ConverterShell> createState() => _ConverterShellState();
}

class _ConverterShellState extends State<ConverterShell>
    with WidgetsBindingObserver {
  int _destination = 0;
  LibraryReturnController? _libraryReturn;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = LibraryReturnScope.maybeOf(context);
    if (identical(next, _libraryReturn)) return;
    _libraryReturn?.detach(this);
    _libraryReturn = next;
    next?.attach(
      this,
      _showLibrary,
      isLibrarySelected: (session) =>
          mounted &&
          !_sessionFailed &&
          identical(session, _session) &&
          _destination == 0,
    );
  }

  bool _showLibrary(ConverterSession session) {
    if (!mounted || !identical(session, _session) || session.isBusy) {
      return false;
    }
    setState(() => _destination = 0);
    return true;
  }

  Future<ConverterSession>? _loading;
  ConverterSession? _session;
  bool _sessionFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _prepareSession();
  }

  Future<void> _prepareSession() async {
    if (mounted) setState(() => _sessionFailed = false);
    try {
      await _loadSession();
    } catch (_) {
      if (mounted) setState(() => _sessionFailed = true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _session?.sampleLifecycleChanged(state);
    if (state != AppLifecycleState.resumed) {
      _session?.commerce?.invalidateCurrentState();
    }
    if (state == AppLifecycleState.resumed) {
      _session?.maintainRetention().ignore();
      _session?.commerce?.refresh().ignore();
    }
  }

  void _sessionChanged() {
    if (mounted) setState(() {});
  }

  Future<ConverterSession> _loadSession() async {
    try {
      return await (_loading ??= _openSession());
    } catch (_) {
      _loading = null;
      rethrow;
    }
  }

  Future<ConverterSession> _openSession() async {
    final session = await widget.loadSession();
    if (!mounted) {
      session.dispose();
      throw StateError('App closed during initialization');
    }
    session.addListener(_sessionChanged);
    setState(() => _session = session);
    return session;
  }

  void _openJob(String? id) {
    final session = _session;
    if (session == null) return;
    final job = session.jobs.retainedRecords
        .where((job) => job.id == id)
        .firstOrNull;
    Navigator.of(context).push<void>(
      job?.state == JobState.completed
          ? reviewPageRoute<void>(
              context: context,
              builder: (_) => ResultPage(session: session, jobId: job!.id),
            )
          : MaterialPageRoute<void>(
              builder: (_) => ProcessingPage(session: session, jobId: id),
            ),
    );
  }

  void _openHelp() =>
      Navigator.of(context)
          .push<void>(MaterialPageRoute(builder: (_) => const HelpPage()));

  void _openPrivacy() =>
      Navigator.of(context)
          .push<void>(MaterialPageRoute(builder: (_) => const PrivacyPage()));

  Future<void> _openPro() async {
    final session = _session;
    if (session == null || _destination != 2) return;
    await showProPlans(
      context,
      session: session,
      reviewedSource: session.source,
    );
  }

  Future<void> _openStorage() async {
    final session = _session;
    if (session == null) return;
    await session.withStorage(
      () => Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => StoragePage(
            maintenance: session.maintenance,
            retentionEnabled: true,
          ),
        ),
      ),
    );
  }

  void _selectTask(ConversionTask task) {
    if (_session?.isConverting == true) {
      _openJob(null);
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => SourcePage(task: task, loadSession: _loadSession),
      ),
    );
  }

  @override
  void dispose() {
    _libraryReturn?.detach(this);
    WidgetsBinding.instance.removeObserver(this);
    _session?.removeListener(_sessionChanged);
    _session?.dispose();
    super.dispose();
  }

  void _addMedia(InputKind? kind) {
    if (_session?.isConverting == true) {
      _openJob(null);
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) =>
            SourcePage(loadSession: _loadSession, startWith: kind),
      ),
    );
  }

  void _openImportedCopies() {
    if (_session?.isConverting == true) {
      _openJob(null);
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) =>
            SourcePage(loadSession: _loadSession, openImportedCopies: true),
      ),
    );
  }

  Widget _settings() => Scaffold(
    appBar: AppBar(title: Text(context.tr('Settings'))),
    body: SafeArea(
      child: SettingsPage(
        language: widget.language,
        onLanguageChanged: widget.onLanguageChanged,
        onPro: _session?.commerce == null || _session!.isBusy ? null : _openPro,
        showPro: _session?.commerce != null,
        processingNotifications: ProcessingNotificationControls(
          compact: true,
          platform: const NativeProcessingNotifications(),
          enabled: _session != null && !_session!.isBusy,
          runAction: (action) async {
            await _session?.withAppTools(action);
          },
        ),
        onHelp: _openHelp,
        onPrivacy: _openPrivacy,
        onSupportReport: _session == null || _session!.isBusy
            ? null
            : () => openSupportReport(context, _session!),
        onStorage: _session == null || _session!.isBusy ? null : _openStorage,
        storageUnavailable: _sessionFailed,
      ),
    ),
  );

  static int _attentionCount(ConverterSession? session) {
    final members = session?.queue.record?.members;
    if (session == null || members == null) return 0;
    var count = 0;
    for (final member in members) {
      if (!const {
        QueueMemberState.failed,
        QueueMemberState.canceled,
        QueueMemberState.interrupted,
      }.contains(member.state)) {
        continue;
      }
      final job = session.jobs.retainedRecords
          .where((j) => j.id == member.jobId)
          .firstOrNull;
      if (job != null &&
          job.state != JobState.completed &&
          job.state != JobState.deleted) {
        count++;
      }
    }
    return count;
  }

  @override
  Widget build(BuildContext context) {
    final pending = _session?.pendingWorkCount ?? 0;
    // Waiting or active work is neutral; red only when a member needs a
    // decision (failed, canceled or stopped) and its job is still retained and
    // neither completed nor deleted. With nothing pending, that attention count
    // is shown instead so failed files are not silently hidden.
    final attention = _attentionCount(_session);
    final needsAttention = attention > 0;
    final badgeCount = pending > 0 ? pending : attention;
    final badgeColors = Theme.of(context).colorScheme;
    Widget queueIcon(IconData icon) => Badge(
      isLabelVisible: badgeCount > 0,
      label: Text('$badgeCount'),
      backgroundColor: needsAttention ? badgeColors.error : badgeColors.primary,
      textColor: needsAttention ? badgeColors.onError : badgeColors.onPrimary,
      child: Icon(icon),
    );
    final tabs = [
      LibraryPage(
        active: _destination == 0,
        session: _session,
        failed: _sessionFailed,
        onReload: _prepareSession,
        onOpen: _openJob,
        onOpenQueue: () => setState(() => _destination = 1),
        onSelectTask: _selectTask,
        onAddMedia: _addMedia,
        onOpenImportedCopies: _openImportedCopies,
        onHelp: _openHelp,
      ),
      QueuePage(
        active: _destination == 1,
        session: _session,
        failed: _sessionFailed,
        onReload: _prepareSession,
        onOpen: _openJob,
        onShowLibrary: () => setState(() => _destination = 0),
      ),
      _settings(),
    ];
    void select(int value) => setState(() => _destination = value);
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      body: Stack(
        children: [
          if (_session != null) InboundMediaListener(session: _session!),
          IndexedStack(index: _destination, children: tabs),
        ],
      ),
      bottomNavigationBar: usesCupertino(context)
          ? CupertinoTabBar(
              currentIndex: _destination,
              onTap: select,
              backgroundColor: colors.surfaceContainer,
              activeColor: colors.primary,
              // The default inactive grey fails text contrast on light bars.
              inactiveColor: colors.onSurfaceVariant,
              height: 56,
              items: [
                BottomNavigationBarItem(
                  icon: Icon(Icons.grid_view_outlined),
                  label: context.tr('Library'),
                ),
                BottomNavigationBarItem(
                  icon: queueIcon(Icons.playlist_play),
                  label: context.tr('Queue'),
                ),
                BottomNavigationBarItem(
                  icon: Icon(Icons.settings_outlined),
                  label: context.tr('Settings'),
                ),
              ],
            )
          : NavigationBar(
              selectedIndex: _destination,
              onDestinationSelected: select,
              destinations: [
                NavigationDestination(
                  icon: Icon(Icons.grid_view_outlined),
                  selectedIcon: Icon(Icons.grid_view_rounded),
                  label: context.tr('Library'),
                ),
                NavigationDestination(
                  icon: queueIcon(Icons.playlist_play_outlined),
                  selectedIcon: queueIcon(Icons.playlist_play),
                  label: context.tr('Queue'),
                ).nativeUiId(NativeUiIds.queueTab),
                NavigationDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings),
                  label: context.tr('Settings'),
                ),
              ],
            ),
    );
  }
}
