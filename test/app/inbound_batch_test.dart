import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/features/batch/batch_plan.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/features/batch/batch_review_page.dart';
import 'package:video_converter/features/import/inbound_media_listener.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/inputs/batch_input_platform.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/platform/inbound_platform.dart';

import '../support/session_fixture.dart';

class SharedBatch extends MethodInboundPlatform {
  SharedBatch(this.fixture);
  final SessionFixture fixture;
  final events = StreamController<void>.broadcast();
  List<InboundDelivery> items = [
    const InboundDelivery(id: 'multi', status: 'choosing', count: 2),
  ];
  int calls = 0, cancels = 0;
  int? chosen;
  bool stale = false;
  Completer<void>? gate;
  List<BatchInputEntry> rows = [];
  @override
  Stream<void> get changes => events.stream;
  @override
  Future<List<InboundDelivery>> list() async => List.of(items);
  @override
  Future<void> choose(String id, int index) async {
    chosen = index;
    items = [];
  }

  @override
  Future<BatchInputResult> acquireMany({
    required String id,
    required String batchId,
    required int limit,
    required void Function(InputProgress) onProgress,
  }) async {
    calls++;
    if (stale) throw const InputFailure(InputError.unavailable);
    if (gate != null) await gate!.future;
    items = [];
    return BatchInputResult(rows, canceled: cancels > 0);
  }

  @override
  Future<void> cancelMany(String batchId) async {
    cancels++;
    gate?.complete();
  }

  Future<void> copies(int count) async {
    rows = [];
    for (var i = 0; i < count; i++) {
      final attempt = 'shared-copy-$i';
      await fixture.input.commit(attempt, InputKind.files);
      rows.add(
        BatchInputEntry(
          index: i,
          status: BatchInputStatus.staged,
          attempt: attempt,
        ),
      );
    }
  }
}

void main() {
  late SessionFixture f;
  late SharedBatch inbound;
  setUp(() async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(binding.lifecycleState, AppLifecycleState.resumed);
    f = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
      availableBytes: () async => 1 << 40,
    );
    inbound = SharedBatch(f);
  });
  tearDown(() async {
    await inbound.events.close();
    await f.dispose();
  });
  Widget host({TargetPlatform platform = TargetPlatform.android}) =>
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: Scaffold(
          body: InboundMediaListener(session: f.session, platform: inbound),
        ),
      );
  void noJobs() {
    expect(f.session.jobs.records, isEmpty);
    expect(f.engine.videoCount, 0);
    expect(f.engine.audioCount, 0);
  }

  test('Pro shared duplicates are distinct verified sources; no admission or encoding', () async {
    await inbound.copies(2);
    await f.session.acquireInboundMany(inbound.items.single, inbound);
    expect(f.session.sources, hasLength(2));
    expect(f.session.sources.map((s) => s.input.attempt).toSet(), hasLength(2));
    expect(f.session.sources.map((s) => s.input.sha256).toSet(), hasLength(1));
    noJobs();
  });
  test('explicit Add to queue admits shared sources but does not encode before Queue Start', () async {
    await inbound.copies(2);
    await f.session.acquireInboundMany(inbound.items.single, inbound);
    noJobs();
    final capabilities = await f.engine.initialize();
    final reviewed = f.session.sources
        .map(
          (source) => BatchPlan.resolve(
            source: source,
            task: ConversionTask.video,
            capabilities: capabilities,
            encoder: VideoEncoder.mediaCodec,
          ),
        )
        .toList();
    await f.session.prepareBatch(reviewed);
    expect(f.session.jobs.records, hasLength(2));
    expect(
      f.session.jobs.records.every((job) => job.state == JobState.ready),
      isTrue,
    );
    expect(f.engine.videoCount, 0);
    expect(f.engine.audioCount, 0);
  });
  test('free policy rejects multi-import before native access', () async {
    final free = await SessionFixture.create();
    try {
      expect(
        () => free.session.acquireInboundMany(inbound.items.single, inbound),
        throwsA(isA<FeatureUnavailable>()),
      );
      expect(inbound.calls, 0);
    } finally {
      await free.dispose();
    }
  });
  test('20 admitted; 21 or remaining-capacity overflow rejected before provider access', () async {
    expect(
      () => f.session.acquireInboundMany(
        const InboundDelivery(id: 'too-many', status: 'choosing', count: 21),
        inbound,
      ),
      throwsA(isA<InputFailure>()),
    );
    expect(inbound.calls, 0);
    await inbound.copies(20);
    await f.session.acquireInboundMany(
      const InboundDelivery(id: 'twenty', status: 'choosing', count: 20),
      inbound,
    );
    expect(f.session.sources, hasLength(20));
    noJobs();
    expect(
      () => f.session.acquireInboundMany(
        const InboundDelivery(id: 'overflow', status: 'choosing', count: 2),
        inbound,
      ),
      throwsA(isA<InputFailure>()),
    );
    expect(inbound.calls, 1);
  });
  test('mixed native outcomes preserve earlier selection and expose each failed/canceled row', () async {
    await f.session.acquire(InputKind.files);
    final earlier = f.session.source!;
    await inbound.copies(1);
    inbound.rows.addAll([
      const BatchInputEntry(
        index: 1,
        status: BatchInputStatus.failed,
        error: InputError.permissionDenied,
      ),
      const BatchInputEntry(
        index: 2,
        status: BatchInputStatus.canceled,
        error: InputError.canceled,
      ),
    ]);
    await f.session.acquireInboundMany(
      const InboundDelivery(id: 'mixed', status: 'choosing', count: 3),
      inbound,
    );
    expect(f.session.sources, hasLength(2));
    expect(f.session.sources.first, same(earlier));
    expect(f.session.acquisitionIssues, hasLength(2));
    expect(f.session.acquisitionIssues[0], contains('File 2:'));
    expect(f.session.acquisitionIssues[1], contains('File 3:'));
    expect(await earlier.input.file.exists(), isTrue);
    noJobs();
  });
  test('cancellation drains exact owner, retains prior source and committed copies', () async {
    await f.session.acquire(InputKind.files);
    final earlier = f.session.source!;
    await inbound.copies(1);
    final committed = inbound.rows.first.attempt!;
    inbound.rows.add(
      const BatchInputEntry(index: 1, status: BatchInputStatus.canceled),
    );
    inbound.gate = Completer<void>();
    final work = f.session.acquireInboundMany(inbound.items.single, inbound);
    expect(f.session.isBusy, isTrue);
    await f.session.cancelAcquisition();
    await work;
    expect(inbound.cancels, 1);
    expect(f.session.sources.single, same(earlier));
    expect(
      (await f.session.inputs.store.read(committed)).bytes,
      greaterThan(0),
    );
    expect(f.session.acquisitionIssues, hasLength(2));
    noJobs();
  });
  test(
    'stale delivery and busy owner never replace selection or start a job',
    () async {
      await f.session.acquire(InputKind.files);
      final earlier = f.session.source!;
      inbound.stale = true;
      await f.session.acquireInboundMany(inbound.items.single, inbound);
      expect(f.session.source, same(earlier));
      expect(f.session.acquisitionIssues, isEmpty);
      noJobs();
      inbound.stale = false;
      inbound.gate = Completer<void>();
      await inbound.copies(2);
      final work = f.session.acquireInboundMany(inbound.items.single, inbound);
      await f.session.acquireInboundMany(inbound.items.single, inbound);
      expect(inbound.calls, 2);
      inbound.gate!.complete();
      await work;
      noJobs();
    },
  );
  test(
    'another live operation owner blocks multi-import before native access',
    () async {
      final held = Completer<void>();
      final owner = f.session.withAppTools(() => held.future);
      expect(f.session.isBusy, isTrue);
      await f.session.acquireInboundMany(inbound.items.single, inbound);
      expect(inbound.calls, 0);
      noJobs();
      held.complete();
      await owner;
    },
  );
  test('missing per-item outcome cannot silently drop an item', () async {
    await inbound.copies(1);
    await f.session.acquireInboundMany(inbound.items.single, inbound);
    expect(f.session.sources, isEmpty);
    expect(f.session.message, contains('Earlier selections were retained'));
    noJobs();
  });
  testWidgets(
    'Pro explicitly imports all then shared chooser opens batch review without jobs',
    (tester) async {
      await tester.runAsync(() => inbound.copies(2));
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(inbound.calls, 0);
      await tester.tap(find.text('Choose file'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Import all 2 shared files'));
      await tester.pump();
      for (
        var i = 0;
        i < 200 && (f.session.isBusy || f.session.sources.length != 2);
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(f.session.isBusy, isFalse);
      expect(find.byType(SourcePage), findsOneWidget);
      await tester.scrollUntilVisible(find.textContaining('2 files · '), 200);
      expect(find.textContaining('2 files · '), findsOneWidget);
      noJobs();
      await tester.scrollUntilVisible(
        find.text('Convert to MP4').hitTestable(),
        100,
        scrollable: find
            .descendant(
              of: find.byType(SourcePage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Convert to MP4').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Convert to MP4'));
      await tester.pumpAndSettle();
      expect(find.byType(BatchReviewPage), findsOneWidget);
      noJobs();
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('iOS retains choose-one despite internal Pro', (tester) async {
    await tester.pumpWidget(host(platform: TargetPlatform.iOS));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();
    expect(find.text('Import all 2 shared files'), findsNothing);
    await tester.tap(find.text('Shared file 2'));
    await tester.pumpAndSettle();
    expect(inbound.chosen, 1);
    expect(inbound.calls, 0);
    noJobs();
    await tester.pumpWidget(const SizedBox());
  });
}
