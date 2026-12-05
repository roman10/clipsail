import 'package:flutter/foundation.dart';

import '../commerce/commerce_configuration.dart';
import '../jobs/job_record.dart';
import '../media/media_engine.dart';

enum AppFeature {
  convert,
  trim,
  rotate,
  flip,
  mute,
  inboundShare,
  resultAccess,
  batch,
  savedPresets,
  advancedVideo,
  advancedAudio,
  wav,
  compressionPreview,
}

/// A single product gate table. Release paid access requires explicit mobile
/// billing configuration plus current verification; configuration grants nothing.
class FeaturePolicy {
  const FeaturePolicy({
    this.internalProEnabled = false,
    this.currentVerifiedPro,
    this.configuration,
  });
  final bool internalProEnabled;

  /// Presentation/synchronous admission gate only. A native store operation
  /// must still reconcile current ownership before issuing an admission permit.
  /// The native factory supplies this only behind its explicit build opt-in.
  final bool Function()? currentVerifiedPro;
  final CommerceConfiguration? configuration;
  CommerceConfiguration get _configuration =>
      configuration ?? CommerceConfiguration.current;
  bool get communityBuild => _configuration.communityBuild;
  bool get internalPreviewAllowed =>
      kDebugMode && !_configuration.releaseMode && internalProEnabled;
  bool get storeAdmissionEnabled => _configuration.permitsVerifiedStoreAccess;
  bool get requiresStoreRefresh =>
      !internalPreviewAllowed &&
      storeAdmissionEnabled &&
      currentVerifiedPro != null;
  static const proFeatures = {
    AppFeature.batch,
    AppFeature.savedPresets,
    AppFeature.advancedVideo,
    AppFeature.advancedAudio,
    AppFeature.wav,
    AppFeature.compressionPreview,
  };
  bool allows(AppFeature feature) =>
      !proFeatures.contains(feature) ||
      communityBuild ||
      internalPreviewAllowed ||
      (storeAdmissionEnabled && currentVerifiedPro?.call() == true);
  void require(AppFeature feature) {
    if (!allows(feature)) throw const FeatureUnavailable();
  }

  void requireRequest(JobRequest request) {
    validateRequest(request);
    for (final feature in requestFeatures(request)) {
      require(feature);
    }
  }

  static Set<AppFeature> requestFeatures(JobRequest request) => {
    if (request.audioTarget == AudioTarget.wav) AppFeature.wav,
    if (request.audioSettings != null) AppFeature.advancedAudio,
    if (request.videoSettings?.hasCustomDimensions == true ||
        request.videoSettings?.advancedControls == true)
      AppFeature.advancedVideo,
  };

  /// Revalidation of an already admitted operation never renews paid access.
  /// Safety/format checks remain in force after ordinary subscription expiry.
  static void validateRequest(JobRequest request) {
    if (request.audioSettings != null) {
      request.audioSettings!.validate();
    }
    if (request.videoSettings?.targetBytes != null ||
        request.videoSettings?.retainOversized == true) {
      throw const MediaFailure(MediaError.targetSizeUnavailable);
    }
  }
}

class FeatureUnavailable implements Exception {
  const FeatureUnavailable();
  @override
  String toString() => 'This Pro workflow is not available in this build.';
}
