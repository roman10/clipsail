import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/diagnostics/startup_timing.dart';

void main() {
  test('Debug AND explicit opt-in; disabled returns the exact original future', () async {
    for (final debug in [false, true]) {
      for (final optIn in [false, true]) {
        final lines = <String>[];
        final timing = StartupTiming(debugBuild: debug, optedIn: optIn, emit: lines.add);
        final gate = Completer<int>();
        var calls = 0;
        final result = timing.phase(StartupStage.startup, () { calls++; return gate.future; });
        expect(calls, 1);
        expect(timing.enabled, debug && optIn);
        if (!timing.enabled) expect(identical(result, gate.future), isTrue);
        gate.complete(7);
        expect(await result, 7);
        expect(lines.length, timing.enabled ? 2 : 0);
      }
    }
  });

  test('Gated stages preserve async order and only count verified active work', () async {
    final lines = <String>[];
    var clock = 0;
    final timing = StartupTiming(debugBuild: true, optedIn: true, emit: lines.add, microseconds: () => clock++);
    final first = Completer<void>(), second = Completer<void>();
    final order = <String>[];
    var published = false;
    final operation = timing.phase(StartupStage.startup, () async {
      await timing.phase(StartupStage.nativeInputRecovery, () async { order.add('native'); await first.future; });
      await timing.phase(StartupStage.dartInputValidation, () async {
        order.add('dart');
        await second.future;
        timing.verified(StartupStage.dartInputValidation, 111399);
      });
      await timing.phase(StartupStage.jobs, () async { order.add('jobs'); });
      await timing.phase(StartupStage.finalRetention, () async { order.add('maintenance'); });
      published = true;
    });
    expect(order, ['native']); expect(published, isFalse);
    first.complete(); await Future<void>.delayed(Duration.zero);
    expect(order, ['native', 'dart']); expect(published, isFalse);
    second.complete(); await operation;
    expect(order, ['native', 'dart', 'jobs', 'maintenance']); expect(published, isTrue);
    timing.verified(StartupStage.dartInputValidation, 999);
    final rows = lines.map((line) => jsonDecode(line) as Map<String, dynamic>).toList();
    final input = rows.singleWhere((r) => r['stage'] == 'dartInputValidation' && r['event'] == 'end');
    expect(input['verifiedItems'], 1); expect(input['verifiedBytes'], 111399);
    expect(rows.every((r) => r.keys.toSet().difference({'version', 'clock', 'stage', 'event', 'atUs', 'elapsedUs', 'verifiedItems', 'verifiedBytes'}).isEmpty), isTrue);
  });

  test('Observer and clock failures cannot replace the original error or success', () async {
    final original = StateError('private error must not be serialized');
    final timing = StartupTiming(debugBuild: true, optedIn: true,
      emit: (_) => throw StateError('observer'), microseconds: () => throw StateError('clock'));
    var calls = 0;
    await expectLater(timing.phase<void>(StartupStage.startup, () async { calls++; throw original; }), throwsA(same(original)));
    expect(calls, 1); expect(timing.active(StartupStage.startup), isFalse);
    expect(await timing.phase(StartupStage.startup, () async => 42), 42);
    // Synchronous work errors also retain their identity and no retry.
    await expectLater(timing.phase<void>(StartupStage.startup, () { throw original; }), throwsA(same(original)));
  });

  test('Bounded observations and no unrelated post-startup recovery events', () async {
    final lines = <String>[];
    final timing = StartupTiming(debugBuild: true, optedIn: true, emit: lines.add);
    await timing.phase(StartupStage.jobs, () async => 1);
    expect(lines, isEmpty);
    for (var i = 0; i < 100; i++) {
      await timing.phase(StartupStage.startup, () async => 1);
    }
    expect(lines, hasLength(StartupTiming.eventLimit));
    expect(lines.join(), isNot(contains('private error')));
  });
}
