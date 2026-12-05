import 'package:flutter/foundation.dart';

/// Build configuration only; this never represents ownership or grants Pro.
/// Production uses [current]. Explicit values let tests cover the build matrix
/// without running a purchase or changing the process compilation mode.
class CommerceConfiguration {
  const CommerceConfiguration({
    required this.platform,
    this.billingEnabled = const bool.fromEnvironment(
      'CLIPSAIL_BILLING_ENABLED',
    ),
    this.communityBuild = const bool.fromEnvironment(
      'CLIPSAIL_COMMUNITY_BUILD',
    ),
    this.releaseMode = kReleaseMode,
    this.web = kIsWeb,
  });

  static CommerceConfiguration get current =>
      CommerceConfiguration(platform: defaultTargetPlatform);

  final TargetPlatform platform;
  final bool billingEnabled;
  final bool communityBuild;
  final bool releaseMode;
  final bool web;

  bool get nativeStoreEnabled =>
      billingEnabled &&
      !communityBuild &&
      !web &&
      (platform == TargetPlatform.android || platform == TargetPlatform.iOS);

  /// Debug injection remains available to existing host fixtures. In Release,
  /// current native verification is usable only in an opted-in mobile build.
  bool get permitsVerifiedStoreAccess =>
      !communityBuild && (!releaseMode || nativeStoreEnabled);
}
