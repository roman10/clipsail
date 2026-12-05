import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/platform/media_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('video_converter/media_platform');
  final calls = <MethodCall>[];
  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return call.method == 'rememberedFolderLabel'
              ? 'Holiday exports'
              : 'opaque-destination';
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );
  Future<void> choose(
    MethodResultPlatform platform, {
    bool remember = false,
    bool reuse = true,
  }) async {
    await platform.chooseSave(
      source: File('/private/result.mp4'),
      name: 'Holiday.mp4',
      mime: 'video/mp4',
      attempt: 'attempt-12345678',
      bytes: 123,
      sha256: 'a' * 64,
      rememberFolder: remember,
      useRememberedFolder: reuse,
    );
  }

  test('construction performs no destination or grant access', () {
    MethodResultPlatform();
    expect(calls, isEmpty);
  });
  test('label request uses only cached native text API', () async {
    expect(
      await MethodResultPlatform().rememberedFolderLabel(),
      'Holiday exports',
    );
    expect(calls.single.method, 'rememberedFolderLabel');
    expect(calls.single.arguments, isEmpty);
  });
  test('legacy default gates remembered use as well as persistence', () async {
    await choose(MethodResultPlatform());
    final args = calls.single.arguments as Map;
    expect(args['rememberFolder'], false);
    expect(args['useRememberedFolder'], false);
  });
  test('explicit save opts into remembered folder access', () async {
    await choose(MethodResultPlatform(), remember: true);
    final args = calls.single.arguments as Map;
    expect(args['rememberFolder'], true);
    expect(args['useRememberedFolder'], true);
    expect(args['name'], 'Holiday.mp4');
  });
  test(
    'different folder bypasses reuse but can remember a verified new selection',
    () async {
      await choose(MethodResultPlatform(), remember: true, reuse: false);
      final args = calls.single.arguments as Map;
      expect(args['rememberFolder'], true);
      expect(args['useRememberedFolder'], false);
    },
  );
}
