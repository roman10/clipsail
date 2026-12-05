import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/shared/native_ui_ids.dart';

import 'support/session_fixture.dart';
import 'support/widget_session_disposal.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$platform empty Library task ID keeps its real action and opens idle task-first Source',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        late SessionFixture fixture;
        await tester.runAsync(() async {
          fixture = await SessionFixture.create();
        });
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: ConverterShell(loadSession: () async => fixture.session),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.bySemanticsIdentifier(NativeUiIds.libraryRoute),
            findsOneWidget,
          );
          final identifiers = ConversionTask.values
              .map((task) => NativeUiIds.homeTask(task.name))
              .toSet();
          expect(identifiers.length, ConversionTask.values.length);
          final target = find.bySemanticsIdentifier(
            NativeUiIds.homeTask(ConversionTask.video.name),
          );
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          final node = tester.getSemantics(target).getSemanticsData();
          expect(
            node.label,
            '${ConversionTask.video.label}\n${ConversionTask.video.description}',
          );
          expect(node.flagsCollection.isButton, isTrue);
          expect(node.hasAction(SemanticsAction.tap), isTrue);
          expect(fixture.input.acquireCount, 0);
          await tester.tap(target);
          await tester.pumpAndSettle();
          expect(
            find.bySemanticsIdentifier(NativeUiIds.sourceRoute),
            findsOneWidget,
          );
          final source = tester.widget<SourcePage>(find.byType(SourcePage));
          expect(source.task, ConversionTask.video);
          expect(
            source.startWith,
            isNull,
            reason: 'Task-first navigation must not open a provider',
          );
          expect(
            ModalRoute.of(tester.element(find.byType(SourcePage)))?.isCurrent,
            isTrue,
          );
          expect(fixture.input.acquireCount, 0);
          expect(fixture.session.source, isNull);
          expect(fixture.session.jobs.retainedRecords, isEmpty);
          expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
        } finally {
          await disposeWidgetSession(tester, fixture);
        }
      },
    );
  }
}
