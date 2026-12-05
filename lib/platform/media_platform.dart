import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'file_types.dart';
export 'file_types.dart';

class MethodResultPlatform
    implements ResultPlatform, RememberedDestinationPlatform {
  static const _methods = MethodChannel('video_converter/media_platform');
  static const _events = EventChannel('video_converter/media_platform_events');
  static final _progress = _events.receiveBroadcastStream();
  Future<T?> _call<T>(String method, Map<String, Object?> args) async {
    try {
      return await _methods.invokeMethod<T>(method, args);
    } on PlatformException catch (error) {
      final code = FileActionError.values
          .where((e) => e.name == error.code)
          .firstOrNull;
      throw FileActionFailure(
        code ?? FileActionError.failed,
        cleanupPending:
            error.details is Map && error.details['cleanupPending'] == true,
      );
    } on MissingPluginException {
      throw const FileActionFailure(FileActionError.failed);
    }
  }

  @override
  Future<String?> rememberedFolderLabel() =>
      _call<String>('rememberedFolderLabel', const {});

  @override
  Future<String?> chooseSave({
    SaveTarget target = SaveTarget.files,
    bool rememberFolder = false,
    bool useRememberedFolder = true,
    required File source,
    required String name,
    required String mime,
    required String attempt,
    required int bytes,
    required String sha256,
  }) => _call<String>('chooseSave', {
    'path': source.path,
    'target': target.name,
    'rememberFolder': rememberFolder,
    'useRememberedFolder': rememberFolder && useRememberedFolder,
    'name': name,
    'mime': mime,
    'attempt': attempt,
    'bytes': bytes,
    'sha256': sha256,
  });
  @override
  Future<SaveCheck> checkSave({
    required File source,
    required String attempt,
    required int bytes,
    required String sha256,
  }) async {
    final result = (await _call<Map>('checkSave', {
      'path': source.path,
      'attempt': attempt,
      'bytes': bytes,
      'sha256': sha256,
    }))!;
    return SaveCheck(
      SaveCheckStatus.values.byName(result['status'] as String),
      destination: result['destination'] as String?,
      bytes: result['bytes'] as int?,
      sha256: result['sha256'] as String?,
    );
  }

  @override
  Future<SavedCopy> writeCopy({
    required File source,
    required String destination,
    required String attempt,
    required int bytes,
    required String sha256,
    void Function(int, int)? onProgress,
  }) async {
    final subscription = _progress.listen((dynamic event) {
      if (event is Map &&
          event['attempt'] == attempt &&
          event['type'] == 'exportProgress') {
        onProgress?.call(event['bytes'] as int, event['total'] as int);
      }
    }, onError: (Object _) {});
    try {
      final result = (await _call<Map>('writeCopy', {
        'path': source.path,
        'destination': destination,
        'attempt': attempt,
        'bytes': bytes,
        'sha256': sha256,
      }))!;
      return SavedCopy(
        outcome: FileActionOutcome.values.byName(result['outcome'] as String),
        confirmation: SaveConfirmation.values.byName(
          result['confirmation'] as String? ?? 'bytesVerified',
        ),
        destination: destination,
        bytes: result['bytes'] as int?,
        sha256: result['sha256'] as String?,
        cleanupPending: result['cleanupPending'] == true,
      );
    } finally {
      await subscription.cancel();
    }
  }

  @override
  Future<FileActionOutcome> share({
    required File source,
    required String mime,
    required String attempt,
  }) async => FileActionOutcome.values.byName(
    (await _call<String>('share', {
      'path': source.path,
      'mime': mime,
      'attempt': attempt,
    }))!,
  );
  @override
  Future<void> open({
    required File source,
    required String mime,
    String? destination,
  }) => _call<void>('open', {
    'path': source.path,
    'mime': mime,
    'destination': destination,
  });
  @override
  Future<void> cancel(String attempt) =>
      _call<void>('cancelExport', {'attempt': attempt});
}
