import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum ProcessingNotificationAccess {
  enabled,
  permissionRequired,
  disabled,
  notApplicable,
}

abstract interface class ProcessingNotifications {
  Future<ProcessingNotificationAccess> status();
  Future<ProcessingNotificationAccess> request();
  Future<void> openSettings();
}

/// Uses the existing native channel without replacing its lease stop handler.
class NativeProcessingNotifications implements ProcessingNotifications {
  const NativeProcessingNotifications({
    this.channel = const MethodChannel('video_converter/processing_lifecycle'),
  });
  final MethodChannel channel;
  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<ProcessingNotificationAccess> status() async {
    if (!_android) return ProcessingNotificationAccess.notApplicable;
    return ProcessingNotificationAccess.values.byName(
      (await channel.invokeMethod<String>('notificationStatus'))!,
    );
  }

  @override
  Future<ProcessingNotificationAccess> request() async {
    if (!_android) return ProcessingNotificationAccess.notApplicable;
    return ProcessingNotificationAccess.values.byName(
      (await channel.invokeMethod<String>('requestNotifications'))!,
    );
  }

  @override
  Future<void> openSettings() async {
    if (_android) await channel.invokeMethod<void>('notificationSettings');
  }
}
