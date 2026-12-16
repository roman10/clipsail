import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/features/library/library_controls.dart';
import 'package:video_converter/features/library/library_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture f;
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized()
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    f = await SessionFixture.create();
    f.input.displayName = 'Shared clip.mov';
    await f.session.acquire(InputKind.files);
  });
  tearDown(() => f.dispose());

  void surface(WidgetTester tester) {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Widget sheetHost({VoidCallback? onImportedCopies}) => MaterialApp(
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () =>
            chooseMedia(context, (_) {}, onImportedCopies: onImportedCopies),
        child: const Text('Add'),
      ),
    ),
  );

  testWidgets('the sheet omits Imported copies without a callback', (
    tester,
  ) async {
    surface(tester);
    await tester.pumpWidget(sheetHost());
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Photos & videos'), findsOneWidget);
    expect(find.text('Files'), findsOneWidget);
    expect(find.text('Imported copies'), findsNothing);
  });

  testWidgets('the sheet offers Imported copies and reports the choice', (
    tester,
  ) async {
    surface(tester);
    var opened = 0;
    await tester.pumpWidget(sheetHost(onImportedCopies: () => opened++));
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Imported copies'), findsOneWidget);
    await tester.tap(find.text('Imported copies'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(find.text('Photos & videos'), findsNothing);
  });

  testWidgets('Library offers Imported copies only while copies exist', (
    tester,
  ) async {
    surface(tester);
    final capabilities = await tester.runAsync(f.engine.initialize);
    await tester.runAsync(
      () => f.session.convertVideo(
        ConversionPlan.mp4(
          source: f.session.source!,
          capabilities: capabilities!,
          encoder: VideoEncoder.mediaCodec,
        ),
      ),
    );
    expect(f.session.importedCopies, isNotEmpty);
    var copiesOpened = 0;
    Widget library(Object? session, {bool failed = false}) => MaterialApp(
      home: LibraryPage(
        session: f.session,
        onReload: () {},
        onOpen: (_) {},
        onSelectTask: (_) {},
        onAddMedia: (_) {},
        onOpenImportedCopies: () => copiesOpened++,
      ),
    );
    await tester.pumpWidget(library(f.session));
    await tester.pump();
    await tester.tap(find.text('Add media'));
    await tester.pumpAndSettle();
    expect(find.text('Imported copies'), findsOneWidget);
    await tester.tap(find.text('Imported copies'));
    await tester.pumpAndSettle();
    expect(copiesOpened, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 1000 && f.session.isBusy; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
    }

    // A Library that failed to load has no session, so no copies to offer.
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryPage(
          failed: true,
          onReload: () {},
          onOpen: (_) {},
          onSelectTask: (_) {},
          onAddMedia: (_) {},
          onOpenImportedCopies: () => copiesOpened++,
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Convert something new'));
    await tester.pumpAndSettle();
    expect(find.text('Files'), findsOneWidget);
    expect(find.text('Imported copies'), findsNothing);
  });

  testWidgets('the source page opens the existing Imported copies list', (
    tester,
  ) async {
    surface(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: SourcePage(
          loadSession: () async => f.session,
          openImportedCopies: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Imported copies'), findsWidgets);
    expect(find.text('Shared clip.mov'), findsWidgets);
    expect(find.text('Close'), findsOneWidget);
    expect(
      find.textContaining('Choose a private copy already stored in ClipSail'),
      findsOneWidget,
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Close'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
