import 'dart:io';

import 'package:path/path.dart' as p;

import 'media_types.dart';

/// The launch contract accepts self-contained local containers. A local
/// playlist can still point at another file/URL, so protocol restrictions alone
/// are insufficient. Keep this demuxer list aligned with the certified formats.
class LocalInputPolicy {
  static const protocols = 'file';
  static const demuxers = 'mov,mp3,wav,aac,matroska,flac,ogg,avi';
  static const options = [
    '-protocol_whitelist',
    protocols,
    '-format_whitelist',
    demuxers,
  ];

  static Future<String> file(String path) async {
    if (!p.isAbsolute(path) || path.contains('\u0000')) {
      throw const MediaFailure(MediaError.unsupportedInput);
    }
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const MediaFailure(MediaError.inputUnavailable);
    }
    return File(path).resolveSymbolicLinks();
  }

  /// Install the policy immediately before every input group. It also applies
  /// to output validation, and overrides any earlier permissive input options.
  static Future<List<String>> command(List<String> arguments) async {
    final result = <String>[];
    for (var i = 0; i < arguments.length; i++) {
      if (arguments[i] == '-i') {
        if (++i == arguments.length) {
          throw const MediaFailure(MediaError.unsupportedInput);
        }
        result.addAll([...options, '-i', await file(arguments[i])]);
      } else {
        result.add(arguments[i]);
      }
    }
    return result;
  }

  static Set<String> inputProtocols(String listing) {
    final protocols = <String>{};
    var input = false;
    for (final raw in listing.split('\n')) {
      final line = raw.trim();
      if (line == 'Input:') {
        input = true;
        continue;
      }
      if (line == 'Output:') {
        input = false;
        continue;
      }
      if (input && RegExp(r'^[a-z0-9_]+$').hasMatch(line)) protocols.add(line);
    }
    return protocols;
  }

  static bool localOnlyBuild(
    String configuration,
    Set<String> inputProtocols,
  ) =>
      configuration.contains('--disable-network') &&
      configuration.contains('--disable-protocols') &&
      RegExp(r'''--enable-protocol=['"]?file,pipe['"]?(?:\s|$)''')
          .hasMatch(configuration) &&
      inputProtocols.length == 2 &&
      inputProtocols.containsAll({'file', 'pipe'});
}
