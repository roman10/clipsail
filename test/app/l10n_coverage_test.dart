import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/diagnostics/diagnostic_controller.dart';
import 'package:video_converter/diagnostics/diagnostic_page.dart';
import 'package:video_converter/diagnostics/diagnostic_store.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/l10n/app_language.dart';
import 'package:video_converter/l10n/app_strings.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/profiles/preset_store.dart';
import 'package:video_converter/profiles/presets_page.dart';
import 'package:video_converter/storage/storage_page.dart';

import '../result_export_test.dart' show FakeResultPlatform;
import '../support/session_fixture.dart';

Map<String, String> _catalog(AppLanguage language) => Map<String, String>.from(
  jsonDecode(File('assets/l10n/${language.tag}.json').readAsStringSync())
      as Map,
);

AppStrings _strings(AppLanguage language) => AppStrings(_catalog(language));

/// English app messages that are composed from values at run time or are
/// stored in controller state, so the source scan below cannot see them.
const _composedEnglish = <String>[
  'Cleared 3 temporary copies (1.20 MB). Skipped 1 changed or protected copies.',
  'Earlier report copy is missing. It was left untouched; no save was retried.',
  'File 2: Import canceled.',
  'File 3: The imported copy could not be verified. Its files were retained.',
  '2 files added. 1 file needs attention.',
  '1 file added. 2 files need attention.',
  'Import canceled. 3 files remain selected. 1 file needs attention.',
  'Import canceled. No files selected.',
  'This video uses the hevc2 codec. ClipSail converts H.264, HEVC, VP8, VP9, MPEG-4 and MJPEG video. You can still extract its audio.',
  'This video is 5000×3000. ClipSail accepts video up to 4096×2160 (4K) and converts it to at most 1080p. You can still extract its audio.',
  'Resolution reduced from 3840 × 2160 to 1920 × 1080.',
  'Frame rate reduced from 60 to 30 fps.',
  'Result renamed to Holiday.mp4. Existing external copies keep their names.',
  'Compress · Smaller',
  'Resolution 2000 × 1500 exceeds the qualified 1920 × 1080 bounds. 48 fps exceeds the qualified 30 fps limit.',
  'AAC bitrate reset to 96 kb/s and sample rate to 24000 Hz for compatible audio settings.',
];

/// Every visible Text, tooltip and semantics string on screen.
Set<String> _visibleStrings(WidgetTester tester) {
  final found = <String>{};
  for (final text in tester.widgetList<Text>(find.byType(Text))) {
    final value = text.data ?? text.textSpan?.toPlainText();
    if (value != null) found.add(value);
  }
  void walk(SemanticsNode node) {
    final data = node.getSemanticsData();
    for (final value in [data.label, data.value, data.hint, data.tooltip]) {
      if (value.isNotEmpty) found.add(value);
    }
    node.visitChildren((child) {
      walk(child);
      return true;
    });
  }

  final root =
      tester.binding.rootPipelineOwner.semanticsOwner?.rootSemanticsNode;
  if (root != null) walk(root);
  return found;
}

/// Source strings that this catalog translates differently. Seeing one on a
/// translated screen means that path skipped translation.
void _expectNoEnglish(
  WidgetTester tester,
  Map<String, String> catalog,
  Iterable<String> mustBeTranslated,
) {
  final shown = _visibleStrings(tester);
  for (final source in mustBeTranslated) {
    expect(catalog[source], isNotNull, reason: 'catalog is missing "$source"');
    if (catalog[source] == source) continue;
    expect(
      shown.where((value) => value == source),
      isEmpty,
      reason: 'English source "$source" is displayed untranslated',
    );
  }
}

Future<void> _germanApp(WidgetTester tester, Widget home) async {
  await tester.runAsync(
    () => AppStrings.delegate.load(AppLanguage.german.locale),
  );
  await tester.pumpWidget(
    MaterialApp(
      locale: AppLanguage.german.locale,
      supportedLocales: AppLanguage.supportedLocales,
      localizationsDelegates: const [
        AppStrings.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      home: home,
    ),
  );
}

void main() {
  test('composed English messages translate in every catalog', () {
    const english = AppStrings({});
    for (final sample in _composedEnglish) {
      expect(english.composed(sample), sample);
    }
    for (final language in AppLanguage.values.skip(1)) {
      final strings = _strings(language);
      for (final sample in _composedEnglish) {
        final translated = strings.composed(sample);
        expect(
          translated,
          isNot(sample),
          reason: '${language.tag} leaves "$sample" in English',
        );
        expect(
          translated,
          isNot(contains('{')),
          reason: '${language.tag} "$sample"',
        );
      }
    }
  });

  test('composed translation keeps values and nested enum words', () {
    final de = _strings(AppLanguage.german);
    expect(
      de.composed(
        'Cleared 3 temporary copies (1.20 MB). Skipped 1 changed or protected copies.',
      ),
      '3 temporäre Kopien entfernt (1.20 MB). 1 geänderte oder geschützte Kopien übersprungen.',
    );
    expect(
      de.composed(
        'Earlier report copy is missing. It was left untouched; no save was retried.',
      ),
      contains('nicht vorhanden'),
    );
    expect(
      de.composed(
        'Import canceled. 3 files remain selected. 1 file needs attention.',
      ),
      'Import abgebrochen. 3 Dateien bleiben ausgewählt. 1 Datei erfordert Aufmerksamkeit.',
    );
    // A name the user chose is never looked up as app text by tr().
    expect(de.message('Holiday copy'), 'Holiday copy');
  });

  test('literals passed straight to tr are catalog keys', () {
    final keys = _catalog(AppLanguage.german).keys.toSet();
    final call = RegExp(
      r"""\b(?:tr|trComposed|message)\(\s*'((?:[^'\\$]|\\.)*)'\s*[,)]""",
    );
    final missing = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      // Lab harnesses and the lab shell are English-only by design.
      if (RegExp(r'lib/(phase\w*_harness|lab_main)\.dart$')
          .hasMatch(entity.path)) {
        continue;
      }
      final source = entity.readAsStringSync();
      for (final match in call.allMatches(source)) {
        final literal = match[1]!
            .replaceAll(r"\'", "'")
            .replaceAll(r'’', '’')
            .replaceAll(r'\n', '\n');
        if (!keys.contains(literal)) missing.add('${entity.path}: $literal');
      }
    }
    expect(missing, isEmpty, reason: 'Add these keys to every catalog');
  });

  testWidgets('storage page is fully German, including stored status text', (
    tester,
  ) async {
    final f = (await tester.runAsync(SessionFixture.create))!;
    addTearDown(() => tester.runAsync(f.dispose));
    final unused = File('${f.root.path}/inputs/tone-unused/synthetic.wav');
    await tester.runAsync(() async {
      await unused.parent.create(recursive: true);
      await unused.writeAsBytes([9, 8, 7]);
    });
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    await _germanApp(tester, StoragePage(maintenance: f.session.maintenance));
    final de = _catalog(AppLanguage.german);
    for (
      var i = 0;
      i < 200 && find.text('Speicher geprüft.').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(
      find.text('Speicher geprüft.'),
      findsOneWidget,
      reason: _visibleStrings(tester).join(' | '),
    );
    expect(find.text('Bereitgestellte Eingaben'), findsOneWidget);
    expect(find.text('Ungenutzte erzeugte Eingabe'), findsOneWidget);
    // Sizes use the German decimal comma ("0,01 MB"), never "0.01 MB".
    expect(find.textContaining(RegExp(r'\d,\d\d MB')), findsWidgets);
    expect(find.textContaining(RegExp(r'\d\.\d\d MB')), findsNothing);
    _expectNoEnglish(tester, de, [
      'Storage checked.',
      'Checking private storage…',
      'Staged inputs',
      'Results and conversion work',
      'Unused generated input',
    ]);
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('diagnostics page status, kinds and states are German', (
    tester,
  ) async {
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('l10n-diagnostics-'),
    ))!;
    final controller = DiagnosticController(
      DiagnosticStore(root),
      FakeResultPlatform(),
    );
    await tester.runAsync(controller.initialize);
    addTearDown(() async {
      controller.dispose();
      await root.delete(recursive: true);
    });
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _germanApp(
      tester,
      DiagnosticPage(controller: controller, report: '{"device":{}}'),
    );
    await tester.pump();
    final de = _catalog(AppLanguage.german);
    expect(
      find.text(
        'Prüfen und schwärzen Sie diesen Bericht, bevor Sie ihn speichern oder teilen.',
      ),
      findsOneWidget,
    );
    _expectNoEnglish(tester, de, [
      'Review and redact this report before saving or sharing.',
      'Diagnostic report',
      'Clear report',
      'Save reviewed report',
    ]);
  });

  testWidgets('result preview and sections are German', (tester) async {
    final f = (await tester.runAsync(SessionFixture.create))!;
    ResultController? controller;
    addTearDown(() async {
      controller?.dispose();
      await tester.runAsync(f.dispose);
    });
    await tester.runAsync(() async {
      await f.session.acquire(InputKind.files);
      final plan = ConversionPlan.mp4(
        source: f.session.source!,
        capabilities: await f.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
      );
      await f.session.convertVideo(plan);
      controller = ResultController(f.session, f.session.currentJob!.id);
      await controller!.load();
    });
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    await _germanApp(tester, ResultView(controller: controller!));
    expect(find.bySemanticsLabel('Open video'), findsNothing);
    expect(find.bySemanticsLabel('Video öffnen'), findsOneWidget);
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('presets page, built-in names and dialogs are German', (
    tester,
  ) async {
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('l10n-presets-'),
    ))!;
    addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = PresetStore(
      root,
      policy: const FeaturePolicy(internalProEnabled: true),
    );
    await _germanApp(
      tester,
      PresetsPage(
        store: store,
        reviewedRequest: const JobRequest.audio(AudioTarget.mp3),
      ),
    );
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
    }
    final de = _catalog(AppLanguage.german);
    // Built-in names are app text; the compression names are composed.
    expect(find.text('In MP4 konvertieren'), findsOneWidget);
    expect(find.text('Komprimieren · Kleiner'), findsOneWidget);
    expect(find.text('Integriert'), findsWidgets);
    _expectNoEnglish(tester, de, ['Convert to MP4', 'Built-in', 'Presets']);
    await tester.tap(find.text('Als Voreinstellung speichern'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Als Voreinstellung speichern'),
      ),
      findsOneWidget,
    );
    expect(
      find.widgetWithText(TextFormField, 'Meine Voreinstellung'),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextFormField), 'bad\u0001name');
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();
    expect(
      find.text('Geben Sie einen Namen ohne Steuerzeichen ein.'),
      findsOneWidget,
    );
  });
}
