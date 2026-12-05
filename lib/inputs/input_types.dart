enum InputKind { files, photos }

enum InputPhase { choosing, waiting, copying, verifying }

enum InputError {
  tooLarge,
  tooMany,
  busy,
  canceled,
  permissionDenied,
  unavailable,
  insufficientStorage,
  storageUnavailable,
  changed,
  verificationFailed,
  failed,
}

class InputFailure implements Exception {
  const InputFailure(this.code);
  final InputError code;
  String get message => switch (code) {
    InputError.tooMany =>
      'Choose at most 20 files at a time. No files were imported.',
    InputError.tooLarge => 'Choose a file no larger than 500 MB (500,000,000 bytes). The original was left untouched.',
    InputError.busy => 'Finish the current import first.',
    InputError.canceled =>
      'Import canceled. The original file was left untouched.',
    InputError.permissionDenied => 'Access to the selected media was denied. Select it again to grant access.',
    InputError.unavailable => 'The selected media is unavailable. Check its provider and select it again.',
    InputError.insufficientStorage =>
      'There is not enough space to import this media.',
    InputError.storageUnavailable =>
      'Available storage could not be checked. Try importing again.',
    InputError.changed => 'The source changed or ended before the import finished. Select it again.',
    InputError.verificationFailed =>
      'The imported copy failed its integrity check. Select the media again.',
    InputError.failed =>
      'The media could not be imported. The original file was left untouched.',
  };
  @override
  String toString() => message;
}

class InputProgress {
  const InputProgress(this.phase, this.bytes, this.total);
  final InputPhase phase;
  final int bytes;
  final int? total;
  double? get fraction =>
      total != null && total! > 0 ? (bytes / total!).clamp(0, .99) : null;
}

class InputRecovery {
  const InputRecovery(
    this.attempts, {
    this.interrupted = 0,
    this.retainedWarnings = 0,
  });
  final List<String> attempts;
  final int interrupted, retainedWarnings;
}

abstract interface class InputPlatform {
  /// True only after the private input directory has been committed. False is
  /// cancellation; errors use stable categories, never raw provider messages.
  Future<bool> acquire({
    required String attempt,
    required InputKind kind,
    required void Function(InputProgress) onProgress,
  });
  Future<void> cancel(String attempt);
  Future<InputRecovery> recover();
}
