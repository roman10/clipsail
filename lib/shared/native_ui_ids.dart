import 'package:flutter/widgets.dart';

/// Public, nonlocalized accessibility identifiers. They carry no authority:
/// actions still pass through the ordinary route, lifecycle and owner guards.
abstract final class NativeUiIds {
  static const libraryRoute = 'clipsail.route.library';
  static const addMediaImportedCopies = 'clipsail.add-media.imported-copies';
  static const sourceRoute = 'clipsail.route.source';
  static const sourceChoosePhotos = 'clipsail.source.choose-photos';
  static const sourceChooseFile = 'clipsail.source.choose-file';
  static const sourceAppendPhotos = 'clipsail.source.append-photos';
  static const sourceSelectFiles = 'clipsail.source.select-files';
  static const sourceImportedCopies = 'clipsail.source.imported-copies';
  static const importedCopiesRoute = 'clipsail.route.imported-copies';
  static const importedCopiesClose = 'clipsail.imported-copies.close';
  static const sourceReplace = 'clipsail.source.replace';
  static const sourceReplaceSheet = 'clipsail.route.source-replace';
  static const sourceRecentSeeAll = 'clipsail.source.recent-see-all';
  static const sourceAppendFiles = 'clipsail.source.append-files';
  static const sourceContinue = 'continue';
  static const sourceSelectionCount = 'clipsail.source.selection-count';
  static const batchReviewRoute = 'clipsail.route.batch-review';
  static const batchAddToQueue = 'clipsail.batch.add-to-queue';
  static const queueTab = 'clipsail.navigation.queue';
  static const settingsOpenSource = 'clipsail.settings.open-source';
  static const thirdPartyLicenses = 'clipsail.open-source.licenses';
  static const configureRoute = 'clipsail.route.configure';
  static const audioConfigureRoute = 'clipsail.route.audio-configure';
  static const presetsRoute = 'clipsail.route.presets';
  static const presetsSaveCurrent = 'clipsail.presets.save-current';
  static const sampleRoute = 'clipsail.route.compression-sample';
  static const processingRoute = 'clipsail.route.processing';
  static const queueRoute = 'clipsail.route.queue';
  static const queueContent = 'clipsail.queue.content';
  static const resultRoute = 'clipsail.route.result';
  static const detailsRoute = 'clipsail.route.result-details';
  static const incomingStatus = 'clipsail.incoming.status';
  static const incomingReview = 'clipsail.incoming.review';
  static const incomingDismiss = 'clipsail.incoming.dismiss';

  // Owner prefix separates a real ID from the no-job-yet sentinel. Encode dots
  // too (Uri.encodeComponent leaves them unchanged) to reserve delimiters.
  static String _owner(String id) =>
      'id-${Uri.encodeComponent(id).replaceAll(".", "%2E")}';
  // Input and sample controls precede job creation. Receipt attempt identity
  // scopes them without inventing a job or exposing a private file path.
  static String homeTask(String task) => 'clipsail.home.task.${_owner(task)}';

  static String inputQuality(String attempt, String quality) =>
      input(attempt, 'quality-$quality');

  /// Extract audio format rows; [format] is an `AudioTarget.name`.
  static String inputFormat(String attempt, String format) =>
      input(attempt, 'format-$format');
  static String inputEdit(String attempt, String edit) =>
      input(attempt, 'edit-$edit');

  static String input(String? attempt, String action) =>
      'clipsail.input.${attempt == null ? "pending" : _owner(attempt)}.$action';
  static String job(String? id, String action) =>
      'clipsail.job.${id == null ? "pending" : _owner(id)}.$action';
  static String jobState(String? id, String state) => job(id, 'state-$state');
  static String queue(String id, String action) =>
      'clipsail.queue.${_owner(id)}.$action';
}

extension NativeUiIdentifier on Widget {
  /// Leaf controls already create semantic boundaries (e.g. Material buttons).
  /// Merge that ONE control so its identifier, label, value and action occupy
  /// the same node. Never merge a page/card containing other identified nodes.
  Widget nativeUiId(String identifier, {bool mergeDescendants = true}) =>
      mergeDescendants
      ? MergeSemantics(
          child: Semantics(identifier: identifier, child: this),
        )
      : Semantics(
          identifier: identifier,
          explicitChildNodes: true,
          child: this,
        );
}
