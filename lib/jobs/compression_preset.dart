/// The user's quality choice. Codec settings remain in the immutable request.
enum CompressionPreset {
  smaller('Smaller', 'Less detail. A smaller file for sharing.'),
  balanced('Balanced', 'A balance of detail and file size.'),
  higherQuality(
    'Higher quality',
    'More detail. A larger file than other quality levels.',
  );

  const CompressionPreset(this.label, this.description);
  final String label, description;
}
