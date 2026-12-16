import '../l10n/number_style.dart';
import '../media/media_info.dart';
import 'media_edit_labels.dart';

String mediaSize(int bytes, [NumberStyle numbers = NumberStyle.english]) =>
    bytes < 1000
    ? '$bytes bytes'
    : bytes < 1000000
    ? '${numbers.fixed(bytes / 1000, 1)} KB'
    : '${numbers.fixed(bytes / 1000000, 1)} MB';

/// A size range such as "1.7–4.4 MB". Drops the lower unit when both ends
/// share one; collapses to a single figure when both round to the same text.
String mediaSizeRange(
  int low,
  int high, [
  NumberStyle numbers = NumberStyle.english,
]) {
  final lo = mediaSize(low, numbers);
  final hi = mediaSize(high, numbers);
  if (lo == hi || high <= low) return lo;
  final loUnit = lo.substring(lo.lastIndexOf(' ') + 1);
  final hiUnit = hi.substring(hi.lastIndexOf(' ') + 1);
  return loUnit == hiUnit
      ? '${lo.substring(0, lo.length - loUnit.length - 1)}–$hi'
      : '$lo–$hi';
}

/// Display duration: m:ss, or h:mm:ss from one hour. Same as [shortTime].
String mediaDuration(Duration duration) => shortTime(duration);

String mediaSummary(
  MediaInfo media,
  int bytes, [
  NumberStyle numbers = NumberStyle.english,
]) =>
    '${mediaSize(bytes, numbers)} · ${mediaDuration(media.duration)} · ${media.video == null ? 'Audio' : 'Video'}';

/// Resolution badge text from the display short side, e.g. 1080p or 4K.
String? mediaResolutionLabel(MediaStreamInfo? video) {
  if (video == null) return null;
  final short = video.displayWidth < video.displayHeight
      ? video.displayWidth
      : video.displayHeight;
  if (short <= 0) return null;
  final long = video.displayWidth < video.displayHeight
      ? video.displayHeight
      : video.displayWidth;
  if (long >= 3800) return '4K';
  return '${short.round()}p';
}

String _codecLabel(String codec) => switch (codec.toLowerCase()) {
  'h264' => 'H.264',
  'hevc' || 'h265' => 'HEVC',
  'mpeg4' => 'MPEG-4',
  'vp9' => 'VP9',
  'vp8' => 'VP8',
  'av1' => 'AV1',
  'unknown' || '' => '',
  final other => other.toUpperCase(),
};

/// The single metadata line under the result name. Unknown parts are omitted.
/// Video: container · codec · W × H · fps. Audio: container · codec ·
/// sample rate · channels. [tr] translates channel words.
String mediaMetaLine(
  MediaInfo media,
  String extension,
  String Function(String source, [List<Object?> values]) tr, [
  NumberStyle numbers = NumberStyle.english,
]) {
  final parts = <String>[];
  final container = extension.trim().toUpperCase();
  if (container.isNotEmpty) parts.add(container);
  final video = media.video;
  if (video != null) {
    final codec = _codecLabel(video.codec);
    if (codec.isNotEmpty && codec.toLowerCase() != container.toLowerCase()) {
      parts.add(codec);
    }
    final w = video.displayWidth.round(), h = video.displayHeight.round();
    if (w > 0 && h > 0) parts.add('$w × $h');
    final fps = video.frameRate;
    if (fps != null && fps.isFinite && fps > 0) {
      final text = (fps - fps.roundToDouble()).abs() < .005
          ? fps.round().toString()
          : fps.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '');
      parts.add('${numbers.decimal(text)} fps');
    }
  } else {
    final audio = media.streams.where((s) => s.type == 'audio').firstOrNull;
    if (audio != null) {
      final codec = _codecLabel(audio.codec);
      if (codec.isNotEmpty && codec.toLowerCase() != container.toLowerCase()) {
        parts.add(codec);
      }
      final rate = audio.sampleRate;
      if (rate != null && rate > 0) {
        final khz = (rate / 1000).toStringAsFixed(1).replaceFirst('.0', '');
        parts.add('${numbers.decimal(khz)} kHz');
      }
      final channels = audio.channels;
      if (channels != null && channels > 0) {
        parts.add(switch (channels) {
          1 => tr('mono'),
          2 => tr('stereo'),
          _ => tr('{0} channels', [channels]),
        });
      }
    }
  }
  return parts.join(' · ');
}
