import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/platform/inbound_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('video_converter/input_platform');
  final calls = <MethodCall>[];
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    calls.clear();
  });

  test('only staged deliveries with valid attempts can be adopted', () {
    final staged = InboundDelivery.fromMap({
      'id': 'delivery',
      'status': 'staged',
      'count': 1,
      'attempt': 'a1234567',
    });
    expect(staged.isStaged, isTrue);
    expect(
      InboundDelivery.fromMap({
        'id': 'delivery',
        'status': 'importing',
        'count': 1,
        'attempt': 'a1234567',
      }).isStaged,
      isFalse,
    );
    expect(
      () => InboundDelivery.fromMap({
        'id': 'delivery',
        'status': 'staged',
        'count': 1,
        'attempt': '../source',
      }),
      throwsFormatException,
    );
  });

  test('rejects malformed status, count, missing receipt and bounded IDs', () {
    for (final invalid in <Map<Object?, Object?>>[
      {'id': '', 'status': 'failed', 'count': 0},
      {'id': 'x' * 121, 'status': 'failed', 'count': 0},
      {'id': '../provider', 'status': 'failed', 'count': 0},
      {'id': 'delivery', 'status': 'choosing', 'count': 33},
      {'id': 'delivery', 'status': 'choosing', 'count': 1},
      {'id': 'delivery', 'status': 'waiting', 'count': 0},
      {'id': 'delivery', 'status': 'staged', 'count': 1},
      {'id': 'delivery', 'status': 'unknown', 'count': 1},
    ]) {
      expect(() => InboundDelivery.fromMap(invalid), throwsFormatException);
    }
  });

  test('multi-item delivery requires explicit native index choice', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'inboundList') {
            return [
              {'id': 'delivery', 'status': 'choosing', 'count': 3},
            ];
          }
          return null;
        });
    final platform = MethodInboundPlatform();
    final deliveries = await platform.list();
    expect(deliveries.single.needsChoice, isTrue);
    expect(deliveries.single.count, 3);
    expect(deliveries.single.isStaged, isFalse);
    expect(calls.map((e) => e.method), ['inboundList']);
    await platform.choose('delivery', 2);
    expect(calls.last.method, 'inboundChoose');
    expect(calls.last.arguments, {'id': 'delivery', 'index': 2});
    await platform.dismiss('delivery');
    expect(calls.last.method, 'inboundDismiss');
  });

  test('explicit inbound batch consumes only its delivery without opening a picker', () async {
    const events = MethodChannel('video_converter/input_events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'inboundAcquireMany') {
        return {
          'entries': [
            {'index': 0, 'status': 'staged', 'attempt': 'native-copy-1'},
            {'index': 1, 'status': 'failed', 'error': 'permissionDenied'},
          ],
          'canceled': false,
        };
      }
      return null;
    });
    try {
      final platform = MethodInboundPlatform();
      final result = await platform.acquireMany(
        id: 'delivery',
        batchId: 'batch-0001',
        limit: 20,
        onProgress: (_) {},
      );
      expect(result.entries, hasLength(2));
      expect(result.entries.first.attempt, 'native-copy-1');
      expect(calls.single.method, 'inboundAcquireMany');
      expect(calls.single.arguments, {
        'id': 'delivery',
        'batch': 'batch-0001',
        'limit': 20,
      });
      await platform.cancelMany('batch-0001');
      expect(calls.last.method, 'cancelInput');
      expect(calls.last.arguments, {'attempt': 'batch-0001'});
      await expectLater(
        platform.acquireMany(
          id: 'delivery',
          batchId: 'batch-0001',
          limit: 21,
          onProgress: (_) {},
        ),
        throwsArgumentError,
      );
      expect(calls.length, 2);
    } finally {
      messenger.setMockMethodCallHandler(events, null);
    }
  });

  test('native acquisition failures retain stable error categories', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(
            code: 'busy',
            message: 'private provider detail',
          );
        });
    await expectLater(
      MethodInboundPlatform().choose('delivery', 0),
      throwsA(
        isA<InputFailure>().having((e) => e.code, 'code', InputError.busy),
      ),
    );
  });
}
