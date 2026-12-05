import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/compression_sample_lease.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/platform/processing_lifecycle.dart';
import 'package:video_converter/storage/compression_sample_store.dart';

import 'support/compression_sample_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SampleFixture fixture;
  setUp(() async {
    fixture = await SampleFixture.create();
  });
  tearDown(() => fixture.dispose(disposeSession: !fixture.jobs.disposed));

  test('explicit generation owns source route until native and player drains, no jobs', () async {
    final source = fixture.session.source;
    final original = await source!.input.file.readAsBytes();
    final request = await fixture.plan();
    var playersClosed = false;
    await fixture.session.withCompressionSample(request, (lease) async {
      expect(fixture.session.isBusy, isTrue);
      expect(fixture.engine.sampleCount, 0);
      lease.bindPlayerDisposal(() async {
        playersClosed = true;
      });
      await fixture.session.maintainRetention();
      expect(await source.input.file.exists(), isTrue);
      await lease.generate();
      expect(lease.state, CompressionSampleState.ready);
      expect(lease.output, isNotNull);
      expect(fixture.lifecycle.begins, 1);
      expect(fixture.lifecycle.finishes, 1);
      expect(fixture.lifecycle.success, isTrue);
      expect(fixture.session.isBusy, isTrue);
      expect(playersClosed, isFalse);
      expect(fixture.jobs.records, isEmpty);
    });
    expect(playersClosed, isTrue);
    expect(fixture.session.isBusy, isFalse);
    expect(fixture.session.source, same(source));
    expect(await source.input.file.readAsBytes(), original);
    expect(
      await Directory('${fixture.root.path}/compression-samples')
          .list()
          .toList(),
      isEmpty,
    );
  });

  test('app disposal cancels running sample and delays shared controller disposal until player drain', () async {
    fixture.engine.release = Completer<void>();
    final playerDrain = Completer<void>();
    final routeEnd = Completer<void>();
    final request = await fixture.plan();
    final route = fixture.session.withCompressionSample(request, (lease) async {
      lease.bindPlayerDisposal(() => playerDrain.future);
      await lease.generate();
      await routeEnd.future;
    });
    await fixture.engine.started.future;
    fixture.session.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(fixture.engine.cancelCount, 1);
    expect(fixture.jobs.disposed, isFalse);
    fixture.engine.release!.complete();
    await fixture.lifecycle.finished.future;
    expect(fixture.jobs.disposed, isFalse);
    playerDrain.complete();
    routeEnd.complete();
    await route;
    await Future<void>.delayed(Duration.zero);
    expect(fixture.jobs.disposed, isTrue);
    expect(fixture.lifecycle.success, isFalse);
  });

  test('listener-triggered immediate close drains generation future before releasing route', () async {
    final request = await fixture.plan();
    await fixture.session.withCompressionSample(request, (lease) async {
      Future<void>? closing;
      lease.addListener(() {
        closing ??= lease.close();
      });
      await lease.generate();
      await closing;
      expect(lease.state, CompressionSampleState.closed);
      expect(fixture.engine.sampleCount, 0);
      expect(fixture.lifecycle.begins, 0);
    });
    expect(fixture.jobs.disposed, isFalse);
    expect(fixture.session.isBusy, isFalse);
  });

  for (final stop in ['cancel', 'background', 'nativeStop']) {
    test('late $stop during lifecycle finish never exposes a sample', () async {
      final request = await fixture.plan();
      fixture.lifecycle.releaseFinish = Completer<void>();
      await fixture.session.withCompressionSample(request, (lease) async {
        var playersClosed = false;
        lease.bindPlayerDisposal(() async {
          playersClosed = true;
        });
        final work = lease.generate();
        await fixture.lifecycle.finishing.future;
        expect(lease.output, isNull);
        expect(lease.state, CompressionSampleState.generating);
        if (stop == 'cancel') {
          await lease.cancel();
        } else if (stop == 'background') {
          fixture.foreground = false;
          fixture.session.sampleLifecycleChanged(AppLifecycleState.paused);
        } else {
          fixture.lifecycle.stop!(ProcessingStop.interrupted);
        }
        fixture.lifecycle.releaseFinish!.complete();
        await work;
        expect(lease.output, isNull);
        expect(lease.state, CompressionSampleState.canceled);
        expect(playersClosed, isFalse);
        expect(fixture.session.isBusy, isTrue);
        expect(fixture.jobs.records, isEmpty);
        fixture.foreground = true;
        await lease.generate();
        expect(fixture.engine.sampleCount, 1);
      });
    });
  }

  test(
    'changed original during lifecycle release is rejected before exposure',
    () async {
      final request = await fixture.plan();
      fixture.lifecycle.releaseFinish = Completer<void>();
      await fixture.session.withCompressionSample(request, (lease) async {
        final work = lease.generate();
        await fixture.lifecycle.finishing.future;
        await request.source.input.file.writeAsBytes([4, 4, 4, 4]);
        fixture.lifecycle.releaseFinish!.complete();
        await work;
        expect(lease.output, isNull);
        expect(lease.state, CompressionSampleState.failed);
        expect(fixture.jobs.records, isEmpty);
      });
    },
  );

  test(
    'background during native admission never starts sample or auto replays',
    () async {
      fixture.lifecycle.admission = Completer<void>();
      final request = await fixture.plan();
      await fixture.session.withCompressionSample(request, (lease) async {
        final work = lease.generate();
        while (fixture.lifecycle.begins == 0) {
          await Future<void>.delayed(Duration.zero);
        }
        fixture.foreground = false;
        fixture.session.sampleLifecycleChanged(AppLifecycleState.paused);
        fixture.lifecycle.admission!.complete();
        await work;
        expect(lease.state, CompressionSampleState.canceled);
        expect(fixture.engine.sampleCount, 0);
        fixture.foreground = true;
        fixture.session.sampleLifecycleChanged(AppLifecycleState.resumed);
        await lease.generate();
        expect(fixture.engine.sampleCount, 0);
        expect(fixture.lifecycle.finishes, 1);
      });
    },
  );

  test('changed bytes after native work never expose sample and preserve originals', () async {
    final request = await fixture.plan();
    fixture.engine.beforeReturn = () async {
      await request.source.input.file.writeAsBytes([9, 9, 9, 9]);
    };
    await fixture.session.withCompressionSample(request, (lease) async {
      await lease.generate();
      expect(lease.output, isNull);
      expect(lease.state, CompressionSampleState.failed);
      expect(lease.failure!.code, MediaError.inputUnavailable);
      expect(lease.failure.toString(), isNot(contains(fixture.root.path)));
      expect(fixture.jobs.records, isEmpty);
    });
    expect(await request.source.input.file.readAsBytes(), [9, 9, 9, 9]);
  });

  test('expiry during native admission blocks generation, and missing codec remains blocked', () async {
    final request = await fixture.plan();
    fixture.lifecycle.admission = Completer<void>();
    await fixture.session.withCompressionSample(request, (lease) async {
      final work = lease.generate();
      while (fixture.lifecycle.begins == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      final directory = await Directory('${fixture.root.path}/input-retention')
          .create(recursive: true);
      await File('${directory.path}/${request.source.input.attempt}.json')
          .writeAsString(
            jsonEncode({
              'schemaVersion': 1,
              'attempt': request.source.input.attempt,
              'expired': true,
            }),
          );
      fixture.lifecycle.admission!.complete();
      await work;
      expect(fixture.engine.sampleCount, 0);
      expect(lease.output, isNull);
      expect(lease.state, CompressionSampleState.failed);
    });
  });

  test('busy app owner refuses sample and cleanup ambiguity is reported only after player drain', () async {
    final request = await fixture.plan();
    await fixture.session.withAppTools(() async {
      await expectLater(
        fixture.session.withCompressionSample(request, (_) async {}),
        throwsA(
          isA<MediaFailure>().having((e) => e.code, 'code', MediaError.busy),
        ),
      );
    });
    var playersDrained = false;
    await expectLater(
      fixture.session.withCompressionSample(request, (lease) async {
        lease.bindPlayerDisposal(() async {
          playersDrained = true;
        });
        await lease.generate();
        await File('${lease.output!.file.parent.path}/unknown')
            .writeAsString('retain');
      }),
      throwsFormatException,
    );
    expect(playersDrained, isTrue);
    expect(fixture.lifecycle.finishes, 1);
    expect(fixture.session.isBusy, isFalse);
    expect(fixture.jobs.records, isEmpty);
    expect(await request.source.input.file.exists(), isTrue);
  });

  test(
    'owned-store ENOSPC stays typed and drains players before owner release',
    () async {
      final request = await fixture.plan();
      final drain = Completer<void>();
      await fixture.session.withAppTools(() async {
        final lease = CompressionSampleLease(
          reviewed: request,
          engine: fixture.engine,
          lifecycle: fixture.lifecycle,
          store: FullSampleStore(fixture.root),
          verify: () async => (await fixture.session.inputs.store.read(
            request.source.input.attempt,
          )).file,
          isForeground: () => true,
        );
        lease.bindPlayerDisposal(() => drain.future);
        await lease.generate();
        expect(lease.failure!.code, MediaError.insufficientStorage);
        expect(lease.failure.toString(), isNot(contains(fixture.root.path)));
        expect(fixture.engine.sampleCount, 0);
        expect(fixture.lifecycle.success, isFalse);
        expect(fixture.lifecycle.finishes, 1);
        expect(fixture.jobs.records, isEmpty);
        var closed = false;
        final closing = lease.close().then((_) {
          closed = true;
        });
        await Future<void>.delayed(Duration.zero);
        expect(closed, isFalse);
        expect(fixture.session.isBusy, isTrue);
        drain.complete();
        await closing;
      });
      expect(await request.source.input.file.exists(), isTrue);
    },
  );

  test(
    'source re-admission rejects removed encoder, before native begin',
    () async {
      final request = await fixture.plan();
      fixture.engine.encoders.remove('aac');
      await expectLater(
        fixture.session.withCompressionSample(request, (_) async {}),
        throwsA(
          isA<MediaFailure>().having(
            (f) => f.code,
            'code',
            MediaError.unsupportedEncoder,
          ),
        ),
      );
      expect(fixture.engine.sampleCount, 0);
      expect(fixture.lifecycle.begins, 0);
      expect(fixture.session.isBusy, isFalse);
    },
  );
}

class FullSampleStore extends CompressionSampleStore {
  FullSampleStore(super.privateRoot);
  @override
  Future<CompressionSampleHandle> create() async => throw FileSystemException(
    'private write failed',
    '${root.path}/sample-uncommitted/owner.pending',
    const OSError('No space left on device', 28),
  );
}
