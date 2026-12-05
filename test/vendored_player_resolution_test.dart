import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_avfoundation/video_player_avfoundation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('actual iOS player import resolves to tracked override at its Dart 3.11 language', () async {
    final configuration = File('.dart_tool/package_config.json').absolute;
    final config = jsonDecode(await configuration.readAsString()) as Map;
    final entry = (config['packages'] as List).cast<Map>().singleWhere(
      (entry) => entry['name'] == 'video_player_avfoundation',
    );
    final root = configuration.uri.resolve(entry['rootUri'] as String);
    final expected = Directory('tooling/vendor/video_player_avfoundation')
        .absolute
        .uri;
    expect(
      await Directory.fromUri(root).resolveSymbolicLinks(),
      await Directory.fromUri(expected).resolveSymbolicLinks(),
    );
    expect(entry['languageVersion'], '3.11');
    // Importing this concrete implementation requires compiling the actual library;
    // no native channel operation, provider access, playback or platform claim follows.
    expect(AVFoundationVideoPlayer(), isA<AVFoundationVideoPlayer>());
  });
}
