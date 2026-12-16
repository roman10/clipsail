import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/library/library_model.dart';
import 'package:video_converter/features/library/library_view_prefs.dart';
import 'package:video_converter/features/recent/recent_page.dart';
import 'package:video_converter/features/library/library_row.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

void main() {
  group('LibraryViewPreferenceStore', () {
    late Directory directory;
    setUp(() => directory = Directory.systemTemp.createTempSync('view-prefs'));
    tearDown(() => directory.deleteSync(recursive: true));

    test('round trips sort, layout and filter', () async {
      final store = LibraryViewPreferenceStore(
        File('${directory.path}/nested/library-view.json'),
      );
      const prefs = LibraryViewPrefs(
        sort: LibrarySort.largest,
        layout: LibraryLayout.grid,
        filter: LibraryFilter.audio,
      );
      await store.write(prefs);
      expect(await store.read(), prefs);
    });

    test('missing, corrupt or unknown values fall back to defaults', () async {
      final file = File('${directory.path}/library-view.json');
      final store = LibraryViewPreferenceStore(file);
      expect(await store.read(), const LibraryViewPrefs());
      await file.writeAsString('{not json');
      expect(await store.read(), const LibraryViewPrefs());
      await file.writeAsString(
        jsonEncode({'sort': 'bogus', 'layout': 'grid', 'filter': 7}),
      );
      expect(
        await store.read(),
        const LibraryViewPrefs(layout: LibraryLayout.grid),
      );
    });

    test('needs attention is a temporary mode and is not remembered', () async {
      final store = LibraryViewPreferenceStore(
        File('${directory.path}/library-view.json'),
      );
      await store.write(
        const LibraryViewPrefs(filter: LibraryFilter.attention),
      );
      expect((await store.read()).filter, LibraryFilter.all);
    });

    test('an unwritable location is silent', () async {
      final blocker = File('${directory.path}/blocker')..writeAsStringSync('');
      final store = LibraryViewPreferenceStore(
        File('${blocker.path}/library-view.json'),
      );
      await store.write(const LibraryViewPrefs(layout: LibraryLayout.grid));
      expect(await store.read(), const LibraryViewPrefs());
    });
  });

  group('Library view', () {
    late SessionFixture f;
    setUp(() async {
      f = await SessionFixture.create();
      await f.session.acquire(InputKind.files);
      await f.session.convertAudio(
        AudioConversionPlan.create(
          source: f.session.source!,
          capabilities: await f.engine.initialize(),
          target: AudioTarget.mp3,
        ),
      );
    });
    tearDown(() => f.dispose());

    testWidgets('restores and saves sort, layout and filter', (tester) async {
      final directory = Directory.systemTemp.createTempSync('view-prefs-ui');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/library-view.json');
      file.writeAsStringSync(
        jsonEncode(
          const LibraryViewPrefs(
            layout: LibraryLayout.grid,
            sort: LibrarySort.name,
          ).toJson(),
        ),
      );
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Widget page() => MaterialApp(
        home: Scaffold(
          body: RecentPage(
            session: f.session,
            viewPrefs: LibraryViewPreferenceStore(file),
            thumbnailsActive: false,
            onReload: () {},
            onOpen: (_) {},
          ),
        ),
      );

      await tester.pumpWidget(page());
      for (var i = 0; i < 50 && !tester.any(find.byTooltip('List view')); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      // Restored: grid layout shows the toggle that offers the list.
      expect(find.byTooltip('List view'), findsOneWidget);
      expect(tester.widget<LibraryRow>(find.byType(LibraryRow)).grid, isTrue);

      await tester.tap(find.byTooltip('List view'));
      await tester.pump();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Audio'));
      await tester.pump();
      // Writes are real file I/O chained on the test zone's microtasks.
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      final saved = jsonDecode(file.readAsStringSync()) as Map;
      expect(saved, {'sort': 'name', 'layout': 'list', 'filter': 'audio'});
      await tester.pumpWidget(const SizedBox());
    });
  });
}
