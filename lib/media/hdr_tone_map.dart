import 'media_info.dart';

/// Builtin-only HDR (PQ/HLG) to SDR BT.709 conversion.
///
/// libswscale's color-management graph (FFmpeg 8+) converts the transfer,
/// gamut and matrix and, with the perceptual intent, tone maps highlights
/// using the frame's mastering/content-light metadata. It needs no external
/// library (no zscale/libplacebo/OpenCL). The source is first converted to
/// 10-bit 4:2:0 so callers can resize before the per-pixel color mapping;
/// the mapping runs at the size it receives.
abstract final class HdrToneMap {
  /// Encoder/muxer color tags for the SDR output.
  static const outputColorArguments = [
    '-color_primaries',
    'bt709',
    '-color_trc',
    'bt709',
    '-colorspace',
    'bt709',
  ];

  /// Filters to append after resizing [video], or empty for SDR sources.
  ///
  /// The input transfer is always explicit. A Dolby Vision base layer whose
  /// stream carries no HDR transfer tag (identified only by its compatibility
  /// ID) is also given BT.2020 primaries and matrix.
  static List<String> filters(MediaStreamInfo video) {
    final transfer = video.hdrTransfer;
    if (transfer == null) return const [];
    final tagged = MediaStreamInfo.hdrTransfers.contains(video.colorTransfer);
    return [
      'format=yuv420p10le',
      [
        'scale=in_transfer=$transfer',
        if (!tagged) 'in_primaries=bt2020:in_color_matrix=bt2020nc',
        'out_transfer=bt709:out_primaries=bt709:out_color_matrix=bt709',
        'out_range=tv:intent=perceptual',
      ].join(':'),
    ];
  }
}
