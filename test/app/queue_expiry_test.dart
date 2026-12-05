import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/batch/batch_plan.dart';
import 'package:video_converter/features/queue/queue_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/queue/queue_record.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture f;
  late DateTime now;
  late JobRecord original;
  late File historicalRecord;
  late List<int> historicalBytes;
  setUp(() async {
    now = DateTime.now().toUtc();
    f = await SessionFixture.create(
      clock: () => now,
      features: const FeaturePolicy(internalProEnabled: true),
      availableBytes: () async => 1 << 40,
    );
    await f.session.acquire(InputKind.files);
    final source = f.session.source!;
    final native = File(
      '${f.root.path}/input-attempts/${source.input.attempt}.json',
    );
    await native.parent.create(recursive: true);
    await native.writeAsString(
      jsonEncode({
        'schemaVersion': 1,
        'attempt': source.input.attempt,
        'kind': 'files',
        'phase': 'staged',
      }),
    );
    await f.session.prepareBatch([
      BatchPlan.resolve(
        source: source,
        task: ConversionTask.audio,
        capabilities: await f.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
      ),
    ]);
    original = f.session.jobs.records.single;
    historicalRecord = File('${f.root.path}/jobs/${original.id}.json');
    historicalBytes = await historicalRecord.readAsBytes();
  });
  tearDown(() => f.dispose());

  Future<void> expire() async {
    f.session.removeSource(f.session.source!.input.attempt);
    now = now.add(const Duration(days: 8));
    await f.session.maintainRetention();
    expect(f.session.retainedInputStatus(original)?.expired, isTrue);
    expect(
      await f.session.jobs.store.file(original.inputPath).exists(),
      isFalse,
    );
  }

  test('expired waiting original can be explicitly replaced without running or changing history', () async {
    await expire();
    await f.session.acquire(InputKind.files);
    await f.session.replaceQueueSource(original.id, f.session.source!);
    final replacement = f.session.queue.record!.members.single;
    expect(replacement.jobId, isNot(original.id));
    expect(replacement.state, QueueMemberState.waiting);
    expect(await historicalRecord.readAsBytes(), historicalBytes);
    expect(f.engine.audioCount, 0);
    final newJob = f.session.jobs.retainedRecords.singleWhere(
      (job) => job.id == replacement.jobId,
    );
    expect(newJob.request.toJson(), original.request.toJson());
    expect(newJob.sourceSha256, original.sourceSha256);
    await f.session.startQueue();
    expect(f.engine.audioCount, 1);
    expect(
      f.session.queue.record!.members.single.state,
      QueueMemberState.completed,
    );
    expect(await historicalRecord.readAsBytes(), historicalBytes);
  });

  test('ordinary waiting original cannot be replaced through the expired-source route', () async {
    await f.session.acquire(InputKind.files);
    await expectLater(
      f.session.replaceQueueSource(original.id, f.session.source!),
      throwsA(isA<QueueReselectionFailure>()),
    );
    expect(f.session.queue.record!.members.single.jobId, original.id);
    expect(f.session.jobs.records.length, 1);
    expect(f.engine.audioCount, 0);
  });

  testWidgets(
    'expired waiting member shows reselection before any attempted encoding',
    (tester) async {
      await tester.runAsync(expire);
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: QueuePage(session: f.session),
        ),
      );

      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Original expired · reselect required'),
        180,
      );
      expect(find.text('Original expired · reselect required'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Reselect original'), 180);
      expect(find.text('Reselect original'), findsOneWidget);
      expect(find.text('Retry this file'), findsNothing);
      expect(f.engine.audioCount, 0);
      expect(
        f.session.queue.record!.members.single.state,
        QueueMemberState.waiting,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
}
