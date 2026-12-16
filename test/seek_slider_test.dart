import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/shared/seek_slider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('app.clipsail/native_seek_slider/41');
  Future<void> event(
    Object? value, {
    String method = 'onChanged',
    MethodChannel target = channel,
  }) => messenger.handlePlatformMessage(
    target.name,
    target.codec.encodeMethodCall(MethodCall(method, value)),
    (_) {},
  );

  test('current native view revision maps exact microseconds; stale, foreign and malformed events refuse', () async {
    final updates = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      updates.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final positions = <int>[];
    final binding = SeekSliderPlatformBinding(
      viewId: 41,
      semanticId: 'input-a.seek',
      onChanged: positions.add,
    );
    addTearDown(binding.dispose);
    binding.update(
      positionUs: 0,
      durationUs: 3000000,
      enabled: true,
      revision: 0,
    );
    await Future<void>.delayed(Duration.zero);
    expect(updates.single.method, 'update');
    expect(updates.single.arguments, {
      'semanticId': 'input-a.seek',
      'positionUs': 0,
      'durationUs': 3000000,
      'enabled': true,
      'revision': 0,
    });
    await event({
      'semanticId': 'input-a.seek',
      'positionUs': 750000,
      'revision': 0,
    });
    expect(positions, [750000]);
    binding.update(
      positionUs: 750000,
      durationUs: 3000000,
      enabled: true,
      revision: 1,
    );
    for (final bad in <Object?>[
      {'semanticId': 'input-a.seek', 'positionUs': 1500000, 'revision': 0},
      {'semanticId': 'input-b.seek', 'positionUs': 1500000, 'revision': 1},
      {'semanticId': 'input-a.seek', 'positionUs': -1, 'revision': 1},
      {'semanticId': 'input-a.seek', 'positionUs': 3000001, 'revision': 1},
      {'semanticId': 'input-a.seek', 'positionUs': 1.0, 'revision': 1},
      {'semanticId': 'input-a.seek', 'positionUs': 1, 'revision': true},
      {
        'semanticId': 'input-a.seek',
        'positionUs': 1,
        'revision': 1,
        'extra': true,
      },
      null,
    ]) {
      await event(bad);
    }
    await event({
      'semanticId': 'input-a.seek',
      'positionUs': 1500000,
      'revision': 1,
    }, method: 'other');
    await event({
      'semanticId': 'input-a.seek',
      'positionUs': 1500000,
      'revision': 1,
    }, target: const MethodChannel('app.clipsail/native_seek_slider/42'));
    expect(positions, [750000]);
    await event({
      'semanticId': 'input-a.seek',
      'positionUs': 2250000,
      'revision': 1,
    });
    expect(positions, [750000, 2250000]);
  });

  test(
    'the reply says whether a release was taken or must be offered again',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final positions = <int>[];
      final binding = SeekSliderPlatformBinding(
        viewId: 41,
        semanticId: 'seek',
        onChanged: positions.add,
      );
      addTearDown(binding.dispose);
      binding.update(
        positionUs: 0,
        durationUs: 3000000,
        enabled: true,
        revision: 4,
      );
      Future<Object?> offer(int revision) async {
        Object? reply;
        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(
            MethodCall('onChanged', {
              'semanticId': 'seek',
              'positionUs': 300000,
              'revision': revision,
            }),
          ),
          (data) => reply = channel.codec.decodeEnvelope(data!),
        );
        return reply;
      }

      expect(await offer(3), isFalse);
      expect(positions, isEmpty);
      expect(await offer(4), isTrue);
      expect(positions, [300000]);
    },
  );

  test('disabled, invalid-range and disposed bindings cannot seek', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final positions = <int>[];
    final binding = SeekSliderPlatformBinding(
      viewId: 41,
      semanticId: 'seek',
      onChanged: positions.add,
    );
    binding.update(
      positionUs: 0,
      durationUs: 3000000,
      enabled: false,
      revision: 0,
    );
    await event({'semanticId': 'seek', 'positionUs': 1, 'revision': 0});
    binding.update(
      positionUs: 0,
      durationUs: 3000000,
      enabled: true,
      revision: 1,
    );
    binding.update(positionUs: 0, durationUs: 0, enabled: true, revision: 2);
    await event({'semanticId': 'seek', 'positionUs': 1, 'revision': 1});
    binding.update(
      positionUs: 0,
      durationUs: 3000000,
      enabled: true,
      revision: 3,
    );
    binding.dispose();
    await event({'semanticId': 'seek', 'positionUs': 1, 'revision': 3});
    expect(positions, isEmpty);
  });

  testWidgets(
    'Android retains Material Slider time range, formatter, semantics and disabled callback',
    (tester) async {
      final previous = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        Duration? position;
        await tester.pumpWidget(
          MaterialApp(
            home: Material(
              child: SeekSlider(
                semanticId: 'seek',
                position: const Duration(microseconds: 750000),
                duration: const Duration(seconds: 3),
                onChanged: (value) => position = value,
              ),
            ),
          ),
        );
        final slider = tester.widget<Slider>(find.byType(Slider));
        expect(slider.value, 750000);
        expect(slider.max, 3000000);
        expect(
          slider.semanticFormatterCallback!(750000),
          '0.8 seconds in range',
        );
        expect(find.bySemanticsIdentifier('seek'), findsOneWidget);
        slider.onChanged!(2250000);
        expect(position, const Duration(microseconds: 2250000));
        await tester.pumpWidget(
          const MaterialApp(
            home: Material(
              child: SeekSlider(
                semanticId: 'seek',
                position: Duration.zero,
                duration: Duration(seconds: 3),
                onChanged: null,
              ),
            ),
          ),
        );
        expect(tester.widget<Slider>(find.byType(Slider)).onChanged, isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = previous;
      }
    },
  );

  testWidgets(
    'iOS position updates keep one native view and replace it only for a different input',
    (tester) async {
      final previous = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final creates = <Map<dynamic, dynamic>>[];
      final channels = <MethodChannel>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') {
          final value = call.arguments as Map<dynamic, dynamic>;
          creates.add(value);
          final native = MethodChannel(
            'app.clipsail/native_seek_slider/${value['id']}',
          );
          channels.add(native);
          messenger.setMockMethodCallHandler(native, (_) async => null);
        }
        return null;
      });
      Widget page(String id, int position) => MaterialApp(
        home: SeekSlider(
          semanticId: id,
          position: Duration(microseconds: position),
          duration: const Duration(seconds: 3),
          onChanged: (_) {},
        ),
      );
      try {
        await tester.pumpWidget(page('input-a.seek', 0));
        await tester.pump();
        expect(creates, hasLength(1));
        final view = tester.widget<UiKitView>(find.byType(UiKitView));
        expect(view.viewType, 'app.clipsail/native_seek_slider');
        final factories = view.gestureRecognizers!;
        expect(factories, hasLength(1));
        final firstRecognizer = factories.single.constructor();
        final secondRecognizer = factories.single.constructor();
        try {
          expect(firstRecognizer, isA<HorizontalDragGestureRecognizer>());
          expect(firstRecognizer, isNot(isA<EagerGestureRecognizer>()));
          expect(firstRecognizer, isNot(isA<VerticalDragGestureRecognizer>()));
          expect(identical(firstRecognizer, secondRecognizer), isFalse);
        } finally {
          firstRecognizer.dispose();
          secondRecognizer.dispose();
        }

        expect(view.creationParams, {
          'semanticId': 'input-a.seek',
          'positionUs': 0,
          'durationUs': 3000000,
          'enabled': true,
          'revision': 0,
        });
        await tester.pumpWidget(page('input-a.seek', 750000));
        await tester.pump();
        expect(creates, hasLength(1));
        expect(
          identical(
            tester.widget<UiKitView>(find.byType(UiKitView)).gestureRecognizers,
            factories,
          ),
          isTrue,
        );
        await tester.pumpWidget(page('input-b.seek', 0));
        await tester.pump();
        expect(creates, hasLength(2));
        expect(find.byType(Slider), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox());
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
        for (final native in channels) {
          messenger.setMockMethodCallHandler(native, null);
        }
        debugDefaultTargetPlatformOverride = previous;
      }
    },
  );
}
