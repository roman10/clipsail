import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/reviews/review_requests.dart';
import 'package:video_converter/features/help/help_page.dart';
import 'package:video_converter/diagnostics/diagnostic_report.dart';

import '../support/session_fixture.dart';

class Store implements ReviewPlatform {
  int prepared = 0, requested = 0;
  Future<bool> Function()? preparing;
  Future<void> Function()? requesting;
  @override
  Future<bool> prepare() async {
    prepared++;
    return preparing == null ? true : await preparing!();
  }

  @override
  Future<void> request() async {
    requested++;
    await requesting?.call();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final start = DateTime.utc(2026, 1, 1);
  ReviewPolicy ready() => ReviewPolicy()
      .completed('a', start)
      .completed('b', start)
      .completed('c', start);
  test('three distinct useful completions and seven days required', () {
    var p = ReviewPolicy().completed('a', start).completed('a', start);
    expect(p.completions, ['a']);
    expect(p.eligible(start.add(const Duration(days: 8))), false);
    p = p.completed('b', start).completed('c', start);
    expect(
      p.eligible(
        start
            .add(const Duration(days: 7))
            .subtract(const Duration(microseconds: 1)),
      ),
      false,
    );
    expect(p.eligible(start.add(const Duration(days: 7))), true);
  });
  test('120 days and three lifetime attempts; clock rollback suppresses', () {
    final at = start.add(const Duration(days: 7));
    var p = ready().reserve(at);
    expect(
      p.eligible(
        at
            .add(const Duration(days: 120))
            .subtract(const Duration(microseconds: 1)),
      ),
      false,
    );
    expect(p.eligible(at.add(const Duration(days: 120))), true);
    expect(p.eligible(start), false);
    p = p
        .reserve(at.add(const Duration(days: 120)))
        .reserve(at.add(const Duration(days: 240)));
    expect(p.eligible(at.add(const Duration(days: 1000))), false);
  });
  test('bounded latest IDs and strict versioned roundtrip', () {
    final p = ready().completed('d', start);
    expect(p.completions, ['b', 'c', 'd']);
    expect(
      ReviewPolicy.fromJson(jsonDecode(jsonEncode(p.toJson()))).toJson(),
      p.toJson(),
    );
    for (final bad in [
      {...p.toJson(), 'version': 2},
      {...p.toJson(), 'version': 1.0},
      {
        'version': 1,
        'completions': <String>[],
        'attempts': 0,
        'unknownA': 1,
        'unknownB': 2,
      },
      {...p.toJson(), 'other': true},
      {...p.toJson(), 'attempts': 4},
      {
        ...p.toJson(),
        'completions': ['x', 'x'],
      },
      {
        ...p.toJson(),
        'completions': ['../x'],
      },
      {...p.toJson(), 'first': null},
      {...p.toJson(), 'last': start.toIso8601String()},
    ]) {
      expect(() => ReviewPolicy.fromJson(bad), throwsA(anything));
    }
  });

  late Directory root;
  late File file;
  late Store store;
  late ReviewRequests reviews;
  late bool current, verified, owned;
  late int verifications;
  Future<void> idle(Future<void> Function() action) async {
    expect(owned, false);
    owned = true;
    try {
      await action();
    } finally {
      owned = false;
    }
  }

  Future<void> consider([String id = 'fresh']) => reviews.consider(
    id,
    verify: () async {
      expect(owned, true);
      verifications++;
      return verified;
    },
    canPresent: () => current,
    idle: idle,
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('review-policy-');
    file = File('${root.path}/review.json');
    store = Store();
    current = true;
    verified = true;
    owned = false;
    verifications = 0;
    reviews = ReviewRequests(
      file,
      platform: store,
      clock: () => start.add(const Duration(days: 8)),
    );
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  Future<void> seed() => file.writeAsString(jsonEncode(ready().toJson()));
  test('construction never reads files or calls store; first completion does not ask', () async {
    expect(await file.exists(), false);
    expect(store.prepared, 0);
    await consider();
    expect(store.prepared, 0);
    expect(jsonDecode(await file.readAsString())['completions'], ['fresh']);
  });
  test('reservation persists before prepare; OS attempt has no shown/rating result', () async {
    await seed();
    store.preparing = () async {
      expect(owned, false);
      expect(jsonDecode(await file.readAsString())['attempts'], 1);
      return true;
    };
    await consider();
    expect(store.prepared, 1);
    expect(store.requested, 1);
    expect(owned, false);
    await consider('next');
    expect(store.requested, 1);
  });
  test('same completed result never retries', () async {
    await seed();
    await consider('a');
    expect(store.prepared, 0);
  });
  test(
    'unverified or background result does not create policy or ask',
    () async {
      verified = false;
      await consider();
      expect(await file.exists(), false);
      current = false;
      await consider();
      expect(verifications, 1);
      expect(store.prepared, 0);
    },
  );
  test('lost idle admission does nothing', () async {
    await reviews.consider(
      'fresh',
      verify: () async => true,
      canPresent: () => true,
      idle: (_) async {},
    );
    expect(await file.exists(), false);
    expect(store.prepared, 0);
  });
  test('navigation/background during prepare suppresses request and consumes reservation', () async {
    await seed();
    store.preparing = () async {
      current = false;
      return true;
    };
    await consider();
    expect(store.requested, 0);
    expect(jsonDecode(await file.readAsString())['attempts'], 1);
  });
  test(
    'unavailable store and thrown bridge fail closed without reset',
    () async {
      await seed();
      store.preparing = () async =>
          throw PlatformException(code: 'unavailable');
      await consider();
      expect(store.requested, 0);
      expect(jsonDecode(await file.readAsString())['attempts'], 1);
    },
  );
  test('concurrent Done cannot reserve or ask twice', () async {
    await seed();
    final held = Completer<bool>();
    store.preparing = () => held.future;
    final first = consider();
    while (store.prepared == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    await consider('second');
    held.complete(true);
    await first;
    expect(store.requested, 1);
  });
  test(
    'corrupt, oversized, symlink and orphan pending policy fail closed',
    () async {
      for (final bytes in ['bad', 'x' * 2049]) {
        await file.writeAsString(bytes);
        await consider();
        expect(store.prepared, 0);
      }
      await file.delete();
      await Link(file.path).create('${root.path}/other');
      await consider();
      expect(store.prepared, 0);
      await Link(file.path).delete();
      await File('${file.path}.pending').writeAsString('preserved');
      await consider();
      expect(store.prepared, 0);
      expect(await File('${file.path}.pending').readAsString(), 'preserved');
    },
  );
  test(
    'hung request acknowledgement releases actual session owner without retry',
    () async {
      await seed();
      final fixture = await SessionFixture.create();
      final entered = Completer<void>(), hung = Completer<void>();
      store.requesting = () {
        entered.complete();
        return hung.future;
      };
      Future<void> attempt(String id) => reviews.consider(
        id,
        verify: () async => true,
        canPresent: () => true,
        idle: fixture.session.withAppTools,
      );
      try {
        final work = attempt('fresh');
        await entered.future.timeout(const Duration(seconds: 1));
        expect(fixture.session.isBusy, true);
        await work; // The production two-second acknowledgement deadline releases.
        expect(fixture.session.isBusy, false);
        expect(jsonDecode(await file.readAsString())['attempts'], 1);
        await attempt('another-completion');
        expect(store.prepared, 1);
        expect(store.requested, 1);
        var acquired = false;
        await fixture.session.withAppTools(() async {
          acquired = true;
        });
        expect(acquired, true);
        hung.complete();
        await Future<void>.value();
        expect(fixture.session.isBusy, false);
        expect(store.requested, 1);
      } finally {
        if (!hung.isCompleted) hung.complete();
        await fixture.dispose();
      }
    },
  );
  test('unknown five-key record stays byte-exact and suppresses request', () async {
    const raw =
        '{"version":1,"completions":[],"attempts":0,"unknownA":1,"unknownB":2}';
    await file.writeAsString(raw);
    await consider();
    expect(await file.readAsString(), raw);
    expect(store.prepared, 0);
  });
  test('method channel uses only supported prepare/request protocol', () async {
    const channel = MethodChannel('test/reviews');
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          expect(call.arguments, isNull);
          return call.method == 'prepare' ? true : null;
        });
    final native = MethodReviewPlatform(channel: channel);
    expect(await native.prepare(), true);
    await native.request();
    expect(calls, ['prepare', 'request']);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
  testWidgets(
    'support stays independently available with no rating/satisfaction gate',
    (tester) async {
      var supported = false;
      await tester.pumpWidget(
        MaterialApp(
          home: HelpPage(
            onSupportReport: () {
              supported = true;
            },
            loadEnvironment: () async =>
                const DiagnosticEnvironment('test', '1', '1', '1'),
          ),
        ),
      );
      await tester.scrollUntilVisible(
        find.text('Create support report'),
        250,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create support report'));
      expect(supported, true);
      expect(find.textContaining('Rate'), findsNothing);
    },
  );
}
