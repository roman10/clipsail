import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/import/inbound_media_listener.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/l10n/app_language.dart';
import 'package:video_converter/l10n/app_strings.dart';
import 'package:video_converter/platform/inbound_platform.dart';

import '../support/session_fixture.dart';

class _Inbound extends MethodInboundPlatform {
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  Future<List<InboundDelivery>> list() async => const [
    InboundDelivery(id: 'multi', status: 'choosing', count: 3),
  ];
}

Widget _app(Locale locale, Widget home, {TargetPlatform? platform}) =>
    MaterialApp(
      locale: locale,
      theme: ThemeData(platform: platform),
      supportedLocales: AppLanguage.supportedLocales,
      localizationsDelegates: const [
        AppStrings.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      home: home,
    );

Future<Map<String, String>> _catalog(String tag) async =>
    Map<String, String>.from(
      jsonDecode(await File('assets/l10n/$tag.json').readAsString()) as Map,
    );

void main() {
  late SessionFixture f;
  setUp(() async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    f = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
    );
  });
  tearDown(() => f.dispose());

  test('every catalog carries the complete messages, not fragments', () async {
    const needed = [
      '{0} copied',
      '{0} copied of {1}',
      '{0} shared files. Choose files to review.',
      '{0} shared files. Choose one to convert.',
    ];
    const retired = [
      '{0} copied{1}',
      '{0} shared files. {1}',
      'Choose files to review.',
      'Choose one to convert.',
    ];
    for (final language in AppLanguage.values) {
      final tag = language.tag;
      if (tag == 'en') continue;
      final catalog = await _catalog(tag);
      for (final key in needed) {
        expect(catalog[key], isNotNull, reason: '$tag: $key');
        expect(catalog[key], isNot(key), reason: '$tag: $key');
        expect(catalog[key], contains('{0}'), reason: '$tag: $key');
      }
      expect(catalog['{0} copied of {1}'], contains('{1}'), reason: tag);
      for (final key in retired) {
        expect(catalog.containsKey(key), isFalse, reason: '$tag: $key');
      }
    }
  });

  for (final (locale, copied, copiedOf, shared) in [
    (
      const Locale('de'),
      '10 bytes kopiert',
      '10 bytes von 100 bytes kopiert',
      '3 geteilte Dateien. Wählen Sie die Dateien zur Prüfung aus.',
    ),
    (
      const Locale('ja'),
      '10 bytes コピー済み',
      '100 bytes 中 10 bytes コピー済み',
      '3 件の共有ファイル。確認するファイルを選択してください。',
    ),
  ]) {
    testWidgets('copy progress is fully translated in $locale', (tester) async {
      await tester.runAsync(() => AppStrings.delegate.load(locale));
      void Function(InputProgress)? report;
      final pending = Completer<bool>();
      f.input.onAcquire = (_, _, onProgress) {
        report = onProgress;
        return pending.future;
      };
      f.input.onCancel = () => pending.complete(false);
      await tester.pumpWidget(
        _app(locale, SourcePage(loadSession: () async => f.session)),
      );
      await tester.pumpAndSettle();
      unawaited(f.session.acquire(InputKind.files));
      await tester.pump();
      report!(const InputProgress(InputPhase.copying, 10, null));
      await tester.pump();
      expect(find.text(copied), findsOneWidget);
      report!(const InputProgress(InputPhase.copying, 10, 100));
      await tester.pump();
      expect(find.text(copiedOf), findsOneWidget);
      expect(find.textContaining(' of '), findsNothing);
      pending.complete(false);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('shared-files banner is fully translated in $locale', (
      tester,
    ) async {
      await tester.runAsync(() => AppStrings.delegate.load(locale));
      await tester.pumpWidget(
        _app(
          locale,
          Scaffold(
            body: InboundMediaListener(
              session: f.session,
              platform: _Inbound(),
            ),
          ),
          platform: TargetPlatform.android,
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.text(shared), findsOneWidget);
      expect(find.textContaining('Choose'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
