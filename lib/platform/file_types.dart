import 'dart:io';

enum ExportKind { save, share }

enum SaveTarget { files, library }

/// Byte readback and OS library confirmation are different guarantees.
enum SaveConfirmation { bytesVerified, systemConfirmed }

enum FileActionError {
  busy,
  invalidResult,
  invalidName,
  permissionDenied,
  destinationUnavailable,
  alreadyExists,
  insufficientStorage,
  verificationFailed,
  unavailableViewer,
  outcomeUnknown,
  failed,
}

class FileActionFailure implements Exception {
  const FileActionFailure(this.code, {this.cleanupPending = false});
  final FileActionError code;
  final bool cleanupPending;
  String get message => switch (code) {
    FileActionError.busy => 'Finish the current file action first.',
    FileActionError.invalidName => 'Choose a safe output file name.',
    FileActionError.invalidResult =>
      'This result is no longer available or failed its integrity check.',
    FileActionError.permissionDenied => 'Access to the selected destination was denied. Your result is still in the app.',
    FileActionError.destinationUnavailable => 'The selected destination is no longer available. Your result is still in the app.',
    FileActionError.alreadyExists => 'A file already exists at that destination. Choose another name or folder.',
    FileActionError.insufficientStorage => 'The destination has insufficient space. Your result is still in the app.',
    FileActionError.verificationFailed =>
      'The saved copy could not be verified. Your result is still in the app.',
    FileActionError.unavailableViewer =>
      'No available app can open this result.',
    FileActionError.outcomeUnknown => 'The file action outcome could not be recorded. Check the selected destination before saving another copy. Your result is still in the app.',
    FileActionError.failed =>
      'The file action failed. Your result is still in the app.',
  };
  @override
  String toString() => message;
}

enum FileActionOutcome { saved, canceled, handedOff }

enum SaveCheckStatus {
  systemConfirmed,
  verified,
  incomplete,
  missing,
  unknown,
  canceled,
}

/// A read-only observation, never permission to retry or remove a provider file.
class SaveCheck {
  const SaveCheck(this.status, {this.destination, this.bytes, this.sha256});
  final SaveCheckStatus status;
  final String? destination, sha256;
  final int? bytes;
}

class SavedCopy {
  const SavedCopy({
    required this.outcome,
    this.destination,
    this.bytes,
    this.sha256,
    this.cleanupPending = false,
    this.confirmation = SaveConfirmation.bytesVerified,
  });
  final FileActionOutcome outcome;
  final SaveConfirmation confirmation;

  /// Opaque native URI/bookmark. Private persistence only, never diagnostics.
  final String? destination;
  final int? bytes;
  final String? sha256;
  final bool cleanupPending;
}

abstract interface class ResultPlatform {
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
  });
  Future<SaveCheck> checkSave({
    required File source,
    required String attempt,
    required int bytes,
    required String sha256,
  });
  Future<SavedCopy> writeCopy({
    required File source,
    required String destination,
    required String attempt,
    required int bytes,
    required String sha256,
    void Function(int bytes, int total)? onProgress,
  });
  Future<FileActionOutcome> share({
    required File source,
    required String mime,
    required String attempt,
  });
  Future<void> open({
    required File source,
    required String mime,
    String? destination,
  });
  Future<void> cancel(String attempt);
}

/// Private cached display name only. This never resolves or queries a provider.
abstract interface class RememberedDestinationPlatform {
  Future<String?> rememberedFolderLabel();
}
