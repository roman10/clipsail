import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_session.dart'
    show AcquisitionState;
import 'package:video_converter/features/import/action_chooser.dart';
import 'package:video_converter/features/import/inbound_media_listener.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/platform/inbound_platform.dart';

import 'inbound_media_test.dart' show FakeInbound;
import '../support/session_fixture.dart';

void main() {
  for (final change in ['bytes', 'receipt', 'deadline', 'unchanged']) {
    testWidgets('shared Review revalidates $change after held probe', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      var now = DateTime.utc(2026, 10, 25);
      final f = (await tester.runAsync(
        () => SessionFixture.create(clock: () => now),
      ))!;
      final inbound = FakeInbound();
      final entered = Completer<void>();
      final release = Completer<MediaInfo>();
      const attempt = 'late-shared-1234';
      Future<void> drainOwner() async {
        for (var i = 0; i < 100 && f.session.isBusy; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
      }

      try {
        await tester.runAsync(() => f.session.acquire(InputKind.files));
        final previous = f.session.source!;
        final previousBody = (await tester.runAsync(
          () => fileSha256(previous.input.file),
        ))!;
        await tester.runAsync(() async {
          f.input.displayName = 'Reviewed shared.mov';
          await f.input.commit(attempt, InputKind.files);
        });
        f.engine.onProbe = (_) {
          if (!entered.isCompleted) entered.complete();
          return release.future;
        };
        inbound.items.add(
          const InboundDelivery(
            id: 'held-share',
            status: 'staged',
            count: 1,
            attempt: attempt,
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: InboundMediaListener(session: f.session, platform: inbound),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(() => tester.tap(find.text('Review')));
        for (var i = 0; i < 100 && !entered.isCompleted; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(
          entered.isCompleted,
          isTrue,
          reason: 'Actual shared input probe entered',
        );
        expect(f.session.isBusy, isTrue);
        final ledger = File('${f.root.path}/input-retention/$attempt.json');
        final ledgerBefore = (await tester.runAsync(ledger.readAsBytes))!;
        await tester.runAsync(() async {
          switch (change) {
            case 'bytes':
              await File('${f.root.path}/inputs/import-$attempt/source.media')
                  .writeAsBytes([9, 8, 7, 6]);
            case 'receipt':
              final receipt = File(
                '${f.root.path}/inputs/import-$attempt/input.json',
              );
              final value = jsonDecode(
                await receipt.readAsString(),
              ) as Map<String, dynamic>;
              value['displayName'] = 'Changed during probe.mov';
              await receipt.writeAsString(jsonEncode(value));
            case 'deadline':
              now = now.add(const Duration(days: 8));
            case 'unchanged':
              break;
          }
        });
        release.complete(sampleVideo);
        await drainOwner();
        expect(f.session.isBusy, isFalse, reason: 'Probe owner fully drained');
        expect(
          f.input.acquireCount,
          1,
          reason: 'Only the original explicit acquisition',
        );
        expect(f.engine.videoCount + f.engine.audioCount, 0);
        expect(f.session.jobs.retainedRecords, isEmpty);
        expect(
          (await tester.runAsync(() => fileSha256(previous.input.file)))!,
          previousBody,
        );
        expect(
          (await tester.runAsync(ledger.readAsBytes))!,
          ledgerBefore,
          reason: 'Final verification never renews or repairs retention',
        );
        if (change == 'unchanged') {
          expect(f.session.acquisition, AcquisitionState.ready);
          expect(f.session.source!.input.attempt, attempt);
          // Completing Review dismisses only this already committed delivery.
          for (var i = 0; i < 100 && inbound.dismissed.isEmpty; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
          }
          await tester.pumpAndSettle();
          expect(inbound.dismissed, ['held-share']);
          expect(find.byType(ActionChooser), findsOneWidget);
        } else {
          expect(f.session.source, same(previous));
          expect(f.session.acquisition, AcquisitionState.failed);
          expect(inbound.dismissed, isEmpty);
          expect(inbound.items.single.attempt, attempt);
          expect(find.byType(ActionChooser), findsNothing);
        }
      } finally {
        if (!release.isCompleted) release.complete(sampleVideo);
        await drainOwner();
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        await tester.runAsync(() async {
          await inbound.events.close();
          await f.dispose();
        });
      }
    });
  }
}
