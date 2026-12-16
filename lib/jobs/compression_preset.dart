/// The user's quality choice. Codec settings remain in the immutable request.
enum CompressionPreset {
  smaller('Smaller', 'Best for chat apps'),
  balanced('Balanced', 'Good detail, smaller file'),
  higherQuality('Higher quality', 'More detail, bigger file');

  const CompressionPreset(this.label, this.description);
  final String label, description;

  /// The default level, marked "Recommended" beside its label.
  bool get recommended => this == balanced;
}
