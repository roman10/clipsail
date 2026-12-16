import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/shared/native_ui_ids.dart';

import 'support/session_fixture.dart';
import 'support/widget_session_disposal.dart';

Future<void> _drive(WidgetTester tester, bool Function() complete) async {
  for (var i = 0; i < 100 && !complete(); i++) {
    await tester.pump(const Duration(milliseconds: 16));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(
    complete(),
    isTrue,
    reason: 'Bounded real I/O and widget continuation drain',
  );
}

void _action(
  WidgetTester tester,
  String id,
  String label, {
  bool enabled = true,
}) {
  final node = tester.getSemantics(find.bySemanticsIdentifier(id));
  final data = node.getSemanticsData();
  expect(data.label, label);
  expect(
    data.flagsCollection.isEnabled,
    enabled ? Tristate.isTrue : Tristate.isFalse,
  );
  expect(data.hasAction(SemanticsAction.tap), enabled);
}

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final select in [false, true]) {
      testWidgets(
        '$platform imported-copy IDs preserve explicit distinct local choices (select=$select)',
        (tester) async {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          late SessionFixture f;
          await tester.runAsync(() async {
            f = await SessionFixture.create(
              features: const FeaturePolicy(internalProEnabled: true),
            );
            f.input.displayName = 'Same clip.mp4';
            await f.session.acquire(InputKind.files);
            await f.session.acquire(InputKind.files);
          });
          final previous = f.session.source!;
          final other = f.session.importedCopies.singleWhere(
            (copy) => copy.attempt != previous.input.attempt,
          );
          final acquired = f.input.acquireCount;
          final probed = f.engine.probeCount;
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: ThemeData(platform: platform),
                home: SourcePage(
                  task: ConversionTask.video,
                  loadSession: () async => f.session,
                ),
              ),
            );
            await tester.pumpAndSettle();
            // A reviewed file hides the pickers; Imported copies is in Replace.
            await tester.tap(find.text('Replace'));
            await tester.pumpAndSettle();
            final opener = find.bySemanticsIdentifier(
              NativeUiIds.sourceImportedCopies,
            );
            await tester.ensureVisible(opener);
            await tester.pumpAndSettle();
            _action(
              tester,
              NativeUiIds.sourceImportedCopies,
              'Imported copies',
            );
            await tester.runAsync(() => tester.tap(opener));
            await tester.pumpAndSettle();
            expect(
              find.bySemanticsIdentifier(NativeUiIds.importedCopiesRoute),
              findsOneWidget,
            );
            final firstID = NativeUiIds.input(
              previous.input.attempt,
              'review-copy',
            );
            final otherID = NativeUiIds.input(other.attempt, 'review-copy');
            expect(firstID, isNot(otherID));
            for (final id in [firstID, otherID]) {
              final node = tester.getSemantics(find.bySemanticsIdentifier(id));
              expect(node.getSemanticsData().label, 'Same clip.mp4');
              // SimpleDialogOption's InkWell tap stays on its own ID-bearing
              // node. Do not invent a Material button role it did not have.
              expect(
                node.getSemanticsData().hasAction(SemanticsAction.tap),
                isTrue,
              );
            }
            _action(tester, NativeUiIds.importedCopiesClose, 'Close');
            if (select) {
              await tester.runAsync(
                () => tester.tap(find.bySemanticsIdentifier(otherID)),
              );
              await _drive(
                tester,
                () =>
                    !f.session.isBusy &&
                    f.session.source?.input.attempt == other.attempt,
              );
              expect(f.engine.probeCount, probed + 1);
            } else {
              await tester.tap(
                find.bySemanticsIdentifier(NativeUiIds.importedCopiesClose),
              );
              expect(f.session.source, same(previous));
              expect(f.engine.probeCount, probed);
            }
            await tester.pumpAndSettle();
            expect(
              find.bySemanticsIdentifier(NativeUiIds.importedCopiesRoute),
              findsNothing,
            );
            expect(
              f.input.acquireCount,
              acquired,
              reason: 'Local review/Close never reopens a provider',
            );
            expect(f.engine.videoCount + f.engine.audioCount, 0);
            expect(f.session.jobs.retainedRecords, isEmpty);
          } finally {
            await tester.pumpWidget(const SizedBox());
            await disposeWidgetSession(tester, f);
          }
        },
      );
    }

    testWidgets(
      '$platform append ID preserves action and disables while the owned picker is pending',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        late SessionFixture f;
        late Completer<bool> release;
        var entered = false;
        await tester.runAsync(() async {
          f = await SessionFixture.create(
            features: const FeaturePolicy(internalProEnabled: true),
          );
          await f.session.acquire(InputKind.files);
          release = Completer<bool>();
          f.input.onAcquire = (_, _, _) {
            entered = true;
            return release.future;
          };
        });
        final previous = f.session.source;
        final count = f.input.acquireCount;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: SourcePage(
                task: ConversionTask.video,
                loadSession: () async => f.session,
              ),
            ),
          );
          await tester.pumpAndSettle();
          final append = find.bySemanticsIdentifier(
            NativeUiIds.sourceAppendFiles,
          );
          await tester.ensureVisible(append);
          await tester.pumpAndSettle();
          _action(tester, NativeUiIds.sourceAppendFiles, 'Add another file');
          await tester.runAsync(() => tester.tap(append));
          await _drive(tester, () => entered);
          await tester.pump();
          _action(
            tester,
            NativeUiIds.sourceAppendFiles,
            'Add another file',
            enabled: false,
          );
          _action(
            tester,
            NativeUiIds.sourceImportedCopies,
            'Imported copies',
            enabled: false,
          );
          expect(f.input.acquireCount, count + 1);
          await tester.runAsync(() async {
            release.complete(false);
          });
          await _drive(tester, () => !f.session.isBusy);
          expect(f.session.source, same(previous));
          expect(f.session.sources.length, 1);
          expect(f.session.jobs.retainedRecords, isEmpty);
          expect(f.engine.videoCount + f.engine.audioCount, 0);
        } finally {
          if (!release.isCompleted) {
            await tester.runAsync(() async {
              release.complete(false);
            });
          }
          await tester.pumpWidget(const SizedBox());
          await disposeWidgetSession(tester, f);
        }
      },
    );
  }
}
