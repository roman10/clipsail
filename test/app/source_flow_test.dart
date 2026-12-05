import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture fixture;
  setUp(() async {
    fixture = await SessionFixture.create();
  });
  tearDown(() => fixture.dispose());

  test('display labels cannot introduce paths or control characters', () {
    expect(StagedInput.safeDisplayName('../clip\n.mov'), '.._clip_.mov');
    expect(StagedInput.safeDisplayName('  '), isNull);
    expect(StagedInput.safeDisplayName(7), isNull);
    expect(StagedInput.safeDisplayName('a' * 513), isNull);
    expect(StagedInput.safeDisplayName('旅行.mov'), '旅行.mov');
  });

  test(
    'private display name survives receipt loading without becoming a path',
    () async {
      fixture.input.displayName = 'holiday.mov';
      await fixture.session.acquire(InputKind.files);
      expect(fixture.session.source!.input.displayName, 'holiday.mov');
      expect(
        fixture.session.source!.input.file.path,
        endsWith('/source.media'),
      );
    },
  );

  testWidgets('failed preparation can retry without leaving the screen', (
    tester,
  ) async {
    var attempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: SourcePage(
          task: ConversionTask.video,
          loadSession: () async {
            if (++attempts == 1) throw StateError('private internal details');
            return fixture.session;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('private internal details'), findsNothing);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Files'), findsOneWidget);
    expect(attempts, 2);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'native success without matching bytes is never inspected or selected',
    () async {
      fixture.input.corrupt = true;
      await fixture.session.acquire(InputKind.files);
      expect(fixture.session.source, isNull);
      expect(fixture.session.acquisition, AcquisitionState.failed);
      expect(fixture.engine.probeCount, 0);
    },
  );

  test('canceling a replacement preserves the prior selection and serializes imports', () async {
    await fixture.session.acquire(InputKind.files);
    final prior = fixture.session.source;
    final pending = Completer<bool>();
    fixture.input.onAcquire = (id, kind, progress) => pending.future;
    final operation = fixture.session.acquire(InputKind.files);
    await fixture.session.acquire(InputKind.photos);
    expect(fixture.input.acquireCount, 2);
    await fixture.session.cancelAcquisition();
    expect(fixture.session.isBusy, isTrue);
    pending.complete(false);
    await operation;
    expect(fixture.session.source, same(prior));
    expect(fixture.session.acquisition, AcquisitionState.canceled);
    expect(fixture.session.isBusy, isFalse);
  });

  test(
    'late probe success cannot replace a selection after cancellation',
    () async {
      await fixture.session.acquire(InputKind.files);
      final prior = fixture.session.source;
      final probe = Completer<MediaInfo>();
      final started = Completer<void>();
      fixture.engine.onProbe = (_) {
        started.complete();
        return probe.future;
      };
      final operation = fixture.session.acquire(InputKind.photos);
      await started.future;
      await fixture.session.cancelAcquisition();
      probe.complete(sampleVideo);
      await operation;
      expect(fixture.session.source, same(prior));
      expect(fixture.engine.cancelCount, 1);
    },
  );

  test(
    'probe failures show a stable error and retain an earlier input',
    () async {
      await fixture.session.acquire(InputKind.files);
      final prior = fixture.session.source;
      fixture.engine.onProbe = (_) async =>
          throw const MediaFailure(MediaError.protectedMedia);
      await fixture.session.acquire(InputKind.files);
      expect(fixture.session.source, same(prior));
      expect(fixture.session.message, contains('Protected'));
    },
  );

  testWidgets(
    'provider waiting is distinct from processing and canceled import can retry',
    (tester) async {
      final pending = Completer<bool>();
      fixture.input.onAcquire = (id, kind, progress) {
        progress(const InputProgress(InputPhase.waiting, 0, null));
        return pending.future;
      };
      fixture.input.onCancel = () => pending.complete(false);
      await tester.pumpWidget(
        MaterialApp(
          home: SourcePage(
            task: ConversionTask.video,
            loadSession: () async => fixture.session,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Files'));
      await tester.pump();
      expect(find.text('Waiting for your file provider'), findsOneWidget);
      expect(find.text('Processing video'), findsNothing);
      await tester.ensureVisible(find.text('Cancel import'));
      await tester.tap(find.text('Cancel import'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Import canceled.'), findsOneWidget);
      fixture.input.onAcquire = null;
      await tester.ensureVisible(find.text('Files'));
      final finished = Completer<void>();
      var started = false;
      void observeRetry() {
        started |= fixture.session.isBusy;
        if (started && !fixture.session.isBusy && !finished.isCompleted) {
          finished.complete();
        }
      }

      fixture.session.addListener(observeRetry);
      try {
        await tester.tap(find.text('Files'));
        // Real file-stream events need runAsync; their widget-zone continuations
        // still need frames. Drain both until the operation's final notification.
        final deadline = Stopwatch()..start();
        while (!finished.isCompleted &&
            deadline.elapsed < const Duration(seconds: 30)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(
          finished.isCompleted,
          isTrue,
          reason: 'Retry did not finish: ${fixture.session.acquisition}',
        );
      } finally {
        fixture.session.removeListener(observeRetry);
      }
      expect(fixture.session.isBusy, isFalse);
      expect(fixture.input.acquireCount, 2);
      expect(fixture.engine.probeCount, 1);
      await tester.pumpAndSettle();
      expect(find.text('Selected video'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
