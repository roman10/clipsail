import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/inputs/batch_input_platform.dart';
import 'package:video_converter/inputs/input_types.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('video_converter/input_platform');
  const events = MethodChannel('video_converter/input_events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    messenger.setMockMethodCallHandler(events, (_) async => null);
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(methods, null);
    messenger.setMockMethodCallHandler(events, null);
  });

  test('cancellation retains ordered committed partials and canceled rows', () {
    final result = BatchInputResult.fromMap({
      'entries': [
        {'index': 0, 'status': 'staged', 'attempt': 'input-0001'},
        {'index': 1, 'status': 'failed', 'error': 'permissionDenied'},
        {'index': 2, 'status': 'canceled', 'error': 'canceled'},
      ],
      'canceled': true,
    }, 20);
    expect(result.canceled, isTrue);
    expect(result.entries.map((e) => e.status), [
      BatchInputStatus.staged,
      BatchInputStatus.failed,
      BatchInputStatus.canceled,
    ]);
    expect(result.entries.first.attempt, 'input-0001');
    expect(result.entries[1].error, InputError.permissionDenied);
  });

  test('rejects reordered, duplicate, missing and unbounded receipts', () {
    for (final rows in [
      [
        {'index': 1, 'status': 'staged', 'attempt': 'input-0001'},
      ],
      [
        {'index': 0, 'status': 'staged'},
      ],
      [
        {'index': 0, 'status': 'staged', 'attempt': '../source'},
      ],
      [
        {'index': 0, 'status': 'staged', 'attempt': 'input-0001'},
        {'index': 1, 'status': 'staged', 'attempt': 'input-0001'},
      ],
      List.generate(21, (i) => {'index': i, 'status': 'canceled'}),
    ]) {
      expect(
        () =>
            BatchInputResult.fromMap({'entries': rows, 'canceled': false}, 20),
        throwsFormatException,
      );
    }
  });

  test(
    'method bridge requests bounded explicit multiple acquisition',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(methods, (call) async {
        calls.add(call);
        if (call.method == 'acquireMany') {
          return {
            'entries': [
              {'index': 0, 'status': 'staged', 'attempt': 'input-0001'},
            ],
            'canceled': false,
          };
        }
        return null;
      });
      final platform = MethodBatchInputPlatform();
      final result = await platform.acquire(
        batchId: 'batch-0001',
        kind: InputKind.files,
        limit: 20,
        onProgress: (_) {},
      );
      expect(result.entries.single.attempt, 'input-0001');
      expect(calls.first.method, 'acquireMany');
      expect(calls.first.arguments, {
        'batch': 'batch-0001',
        'kind': 'files',
        'limit': 20,
      });
      await platform.cancel('batch-0001');
      expect(calls.last.arguments, {'attempt': 'batch-0001'});
      await expectLater(
        platform.acquire(
          batchId: 'batch-0001',
          kind: InputKind.photos,
          limit: 21,
          onProgress: (_) {},
        ),
        throwsArgumentError,
      );
      expect(calls.length, 2);
    },
  );
}
