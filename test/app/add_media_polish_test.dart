import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/source_summary_card.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/shared/native_ui_ids.dart';
import 'package:video_converter/shared/widgets/notice_banner.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture f;
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized()
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    f = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
    );
    f.input.displayName = 'Soundtrack.mov';
    await f.session.acquire(InputKind.files);
  });
  tearDown(() => f.dispose());

  Finder id(String value) => find.bySemanticsIdentifier(value);

  testWidgets('an acquisition issue renders as an error NoticeBanner', (
    tester,
  ) async {
    f.session.acquisitionIssues.add('File 2: could not be read.');
    await tester.pumpWidget(
      MaterialApp(home: SourcePage(loadSession: () async => f.session)),
    );
    await tester.pumpAndSettle();
    final banner = find.ancestor(
      of: find.text('File 2: could not be read.'),
      matching: find.byType(NoticeBanner),
    );
    expect(banner, findsOneWidget);
    expect(tester.widget<NoticeBanner>(banner).tone, NoticeTone.error);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
  });

  testWidgets('a session message renders with the info tone', (tester) async {
    f.session.message = '2 files added';
    await tester.pumpWidget(
      MaterialApp(home: SourcePage(loadSession: () async => f.session)),
    );
    await tester.pumpAndSettle();
    final banner = find.ancestor(
      of: find.text('2 files added'),
      matching: find.byType(NoticeBanner),
    );
    expect(banner, findsOneWidget);
    expect(tester.widget<NoticeBanner>(banner).tone, NoticeTone.info);
    expect(find.byIcon(Icons.error_outline), findsNothing);
  });

  testWidgets('Replace has an id and opens a sheet with both pickers', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(home: SourcePage(loadSession: () async => f.session)),
    );
    await tester.pumpAndSettle();
    expect(id(NativeUiIds.sourceReplace), findsOneWidget);
    expect(id(NativeUiIds.sourceReplaceSheet), findsNothing);
    await tester.tap(find.text('Replace'));
    await tester.pumpAndSettle();
    expect(id(NativeUiIds.sourceReplaceSheet), findsOneWidget);
    expect(id(NativeUiIds.sourceChoosePhotos), findsOneWidget);
    expect(id(NativeUiIds.sourceChooseFile), findsOneWidget);
    handle.dispose();
  });

  testWidgets('several files show count and total size with media icons', (
    tester,
  ) async {
    await tester.runAsync(
      () => f.session.acquire(InputKind.files, append: true),
    );
    expect(f.session.sources.length, 2);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(home: SourcePage(loadSession: () async => f.session)),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.textContaining('2 files · '), 200);
    final total = f.session.sources.fold<int>(0, (a, s) => a + s.input.bytes);
    expect(find.textContaining('2 files · '), findsOneWidget);
    expect(id(NativeUiIds.sourceSelectionCount), findsOneWidget);
    expect(find.byTooltip('Remove from selection'), findsWidgets);
    expect(total, greaterThan(0));
    handle.dispose();
  });

  testWidgets('state transition never duplicates native ids', (tester) async {
    final handle = tester.ensureSemantics();
    final pending = Completer<bool>();
    f.input.onAcquire = (_, _, _) => pending.future;
    f.input.onCancel = () => pending.complete(false);
    await tester.pumpWidget(
      MaterialApp(home: SourcePage(loadSession: () async => f.session)),
    );
    await tester.pumpAndSettle();
    expect(id(NativeUiIds.sourceReplace), findsOneWidget);
    await tester.tap(find.text('Replace'));
    await tester.pumpAndSettle();
    await tester.tap(id(NativeUiIds.sourceChooseFile));
    await tester.pump();
    // The next frames sit inside the 250 ms transition.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 60));
      // Only the incoming state is in the tree: nothing from the chooser.
      expect(id(NativeUiIds.sourceReplace), findsNothing);
      expect(id(NativeUiIds.sourceImportedCopies), findsOneWidget);
      expect(id(NativeUiIds.sourceRoute), findsOneWidget);
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect(id(NativeUiIds.sourceImportedCopies), findsOneWidget);
    expect(id(NativeUiIds.sourceReplace), findsNothing);
    expect(id(NativeUiIds.sourceChoosePhotos), findsNothing);
    await tester.tap(find.text('Cancel import'));
    await tester.pumpAndSettle();
    expect(id(NativeUiIds.sourceChoosePhotos), findsNothing);
    handle.dispose();
  });

  testWidgets('the chooser state titles the page Choose an action', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(home: SourcePage(loadSession: () async => f.session)),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Choose an action'),
      ),
      findsOneWidget,
    );
    expect(find.text('Add media'), findsNothing);
    expect(id(NativeUiIds.sourceRoute), findsOneWidget);
  });

  test('breakableName adds break points after - _ . but not at the end', () {
    expect(
      breakableName('clip-sail_a.b.mp4'),
      'clip-\u200Bsail_\u200Ba.\u200Bb.\u200Bmp4',
    );
    expect(breakableName('name.'), 'name.');
    expect(breakableName('plain'), 'plain');
  });

  testWidgets('a long file name keeps its original semantics label', (
    tester,
  ) async {
    f.input.displayName = 'clipsail-addmedia-synthetic-2026-12-06_final.mov';
    await tester.runAsync(() => f.session.acquire(InputKind.files));
    await tester.pumpWidget(
      MaterialApp(home: SourcePage(loadSession: () async => f.session)),
    );
    await tester.pumpAndSettle();
    const name = 'clipsail-addmedia-synthetic-2026-12-06_final.mov';
    expect(find.text(breakableName(name)), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Semantics && w.properties.label == name && w.excludeSemantics,
      ),
      findsOneWidget,
    );
  });

  testWidgets('task-first verified state is the chooser layout plus Continue', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: SourcePage(
          task: ConversionTask.video,
          loadSession: () async => f.session,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Choose your file.'), findsOneWidget);
    expect(find.text(breakableName('Soundtrack.mov')), findsOneWidget);
    expect(find.text('Replace'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
    expect(find.text('Photos & videos'), findsNothing);
    expect(id(NativeUiIds.sourceChoosePhotos), findsNothing);
    expect(id(NativeUiIds.sourceChooseFile), findsNothing);
    expect(id(NativeUiIds.sourceSelectFiles), findsOneWidget);
    expect(id(NativeUiIds.sourceAppendFiles), findsOneWidget);
    expect(id(NativeUiIds.sourceAppendPhotos), findsOneWidget);
    await tester.tap(find.text('Replace'));
    await tester.pumpAndSettle();
    expect(id(NativeUiIds.sourceChoosePhotos), findsOneWidget);
    expect(id(NativeUiIds.sourceChooseFile), findsOneWidget);
    handle.dispose();
  });

  testWidgets('the audio task Replace sheet labels Files for video or audio', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SourcePage(
          task: ConversionTask.audio,
          loadSession: () async => f.session,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace'));
    await tester.pumpAndSettle();
    expect(find.text('Files · video or audio'), findsOneWidget);
  });
}
