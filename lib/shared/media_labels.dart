import '../media/media_info.dart';

String mediaSize(int bytes) => bytes < 1000
    ? '$bytes bytes'
    : bytes < 1000000
    ? '${(bytes / 1000).toStringAsFixed(1)} KB'
    : '${(bytes / 1000000).toStringAsFixed(1)} MB';

String mediaDuration(Duration duration) {
  final seconds = duration.inSeconds;
  final minutes = (seconds ~/ 60).remainder(60).toString().padLeft(2, '0');
  final remainder = seconds.remainder(60).toString().padLeft(2, '0');
  return seconds >= 3600
      ? '${seconds ~/ 3600}:$minutes:$remainder'
      : '$minutes:$remainder';
}

String mediaSummary(MediaInfo media, int bytes) =>
    '${mediaSize(bytes)} · ${mediaDuration(media.duration)} · ${media.video == null ? 'Audio' : 'Video'}';
