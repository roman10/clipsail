import 'package:flutter/material.dart';

/// A user's intended outcome, independent of the engine's execution routes.
/// Declaration order is the order shown to users.
enum ConversionTask {
  compress(
    'Make smaller',
    'Easier to send in chats and email',
    Icons.compress_outlined,
  ),
  video(
    'Convert to MP4',
    'Plays on almost any device',
    Icons.video_file_outlined,
  ),
  audio(
    'Extract audio',
    'MP3 or M4A, from a video or audio file',
    Icons.graphic_eq,
  );

  const ConversionTask(this.label, this.description, this.icon);
  final String label, description;
  final IconData icon;
}
