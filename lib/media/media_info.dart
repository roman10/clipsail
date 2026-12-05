import 'media_types.dart' show MediaError, MediaFailure;

class MediaStreamInfo {
  const MediaStreamInfo({
    required this.type,
    required this.codec,
    this.width,
    this.height,
    this.sampleRate,
    this.channels,
    this.rotation = 0,
    this.sampleAspectRatio = 1,
    this.frameRate,
    this.nominalFrameRate,
    this.pixelFormat,
    this.colorTransfer,
    this.colorPrimaries,
    this.codecTag,
    this.attachedPicture = false,
    this.dolbyVision = false,
    this.dolbyVisionProfile,
    this.dolbyVisionCompatibility,
    this.encrypted = false,
  });
  final String type, codec;
  final int? width, height, sampleRate, channels;
  final int rotation;
  final double sampleAspectRatio;
  final double? frameRate, nominalFrameRate;
  final String? pixelFormat, colorTransfer, colorPrimaries, codecTag;
  final bool attachedPicture, dolbyVision, encrypted;

  /// Dolby Vision configuration record `dv_profile` and
  /// `dv_bl_signal_compatibility_id`, when present.
  final int? dolbyVisionProfile, dolbyVisionCompatibility;
  static const hdrTransfers = {'smpte2084', 'arib-std-b67'};
  bool get isHdr => dolbyVision || hdrTransfers.contains(colorTransfer);

  /// Transfer characteristic of the decodable base layer that must be tone
  /// mapped to SDR, or null when no tone mapping is required. Dolby Vision
  /// streams are decoded as their cross-compatible HEVC/AVC base layer only.
  String? get hdrTransfer {
    if (hdrTransfers.contains(colorTransfer)) return colorTransfer;
    if (!dolbyVision) return null;
    return switch (dolbyVisionCompatibility) {
      1 || 6 => 'smpte2084',
      4 => 'arib-std-b67',
      _ => null,
    };
  }

  /// Dolby Vision without an HDR10, SDR or HLG compatible base layer (for
  /// example profile 5, IPTPQc2) cannot be decoded into correct colors
  /// without the Dolby reshaping metadata, which this engine does not apply.
  bool get unsupportedDolbyVision =>
      dolbyVision &&
      (dolbyVisionProfile == 5 ||
          !const {1, 2, 4, 6}.contains(dolbyVisionCompatibility));
  bool get isVideo => type == 'video' && !attachedPicture;
  double get displayWidth => rotation.abs() % 180 == 90
      ? (height ?? 0).toDouble()
      : (width ?? 0) * sampleAspectRatio;
  double get displayHeight => rotation.abs() % 180 == 90
      ? (width ?? 0) * sampleAspectRatio
      : (height ?? 0).toDouble();
  Map<String, Object?> toJson() => {
    'codec_type': type,
    'codec_name': codec,
    if (sampleRate != null) 'sample_rate': '$sampleRate',
    if (channels != null) 'channels': channels,
    'width': width,
    'height': height,
    'sample_aspect_ratio': '$sampleAspectRatio:1',
    'avg_frame_rate': '$frameRate',
    'r_frame_rate': '${nominalFrameRate ?? frameRate}',
    'pix_fmt': pixelFormat,
    'color_transfer': colorTransfer,
    'color_primaries': colorPrimaries,
    'codec_tag_string': codecTag,
    'disposition': {'attached_pic': attachedPicture ? 1 : 0},
    'side_data_list': [
      {'rotation': rotation},
      if (dolbyVision)
        {
          'side_data_type': 'DOVI configuration record',
          if (dolbyVisionProfile != null) 'dv_profile': dolbyVisionProfile,
          if (dolbyVisionCompatibility != null)
            'dv_bl_signal_compatibility_id': dolbyVisionCompatibility,
        },
      if (encrypted) {'side_data_type': 'Encryption initialization data'},
    ],
  };
  static double? ratio(Object? value) {
    final parts = '$value'.split(RegExp(r'[:/]'));
    final first = double.tryParse(parts.first);
    if (first == null || !first.isFinite) return null;
    if (parts.length == 1) return first > 0 ? first : null;
    final second = double.tryParse(parts[1]);
    return second == null || !second.isFinite || second <= 0 || first <= 0
        ? null
        : first / second;
  }

  factory MediaStreamInfo.fromJson(Map value) {
    final sideData = (value['side_data_list'] as List? ?? [])
        .whereType<Map>()
        .toList();
    final rotations = sideData
        .map((s) => num.tryParse('${s['rotation']}'))
        .whereType<num>();
    final tagRotation = num.tryParse('${(value['tags'] as Map?)?['rotate']}');
    final rotation = (rotations.firstOrNull ?? tagRotation ?? 0).round();
    final tag = '${value['codec_tag_string'] ?? ''}';
    final dovi = sideData
        .where((s) => '${s['side_data_type']}'.toLowerCase().contains('dovi'))
        .firstOrNull;
    return MediaStreamInfo(
      type: '${value['codec_type'] ?? 'unknown'}',
      codec: '${value['codec_name'] ?? 'unknown'}',
      width: int.tryParse('${value['width']}'),
      height: int.tryParse('${value['height']}'),
      sampleRate: int.tryParse('${value['sample_rate']}'),
      channels: int.tryParse('${value['channels']}'),
      rotation: rotation,
      sampleAspectRatio: ratio(value['sample_aspect_ratio']) ?? 1,
      frameRate: ratio(value['avg_frame_rate']),
      nominalFrameRate: ratio(value['r_frame_rate']),
      pixelFormat: value['pix_fmt'] as String?,
      colorTransfer: value['color_transfer'] as String?,
      colorPrimaries: value['color_primaries'] as String?,
      codecTag: tag,
      attachedPicture: (value['disposition'] as Map?)?['attached_pic'] == 1,
      dolbyVision: dovi != null,
      dolbyVisionProfile: int.tryParse('${dovi?['dv_profile']}'),
      dolbyVisionCompatibility: int.tryParse(
        '${dovi?['dv_bl_signal_compatibility_id']}',
      ),
      encrypted:
          ['encv', 'enca', 'drms', 'drmi'].contains(tag) ||
          // Matroska/WebM exports its ContentEncryption key ID as a tag.
          // Retain only the boolean; the key metadata never enters snapshots.
          (value['tags'] as Map?)?.containsKey('enc_key_id') == true ||
          sideData.any(
            (s) =>
                '${s['side_data_type']}'.toLowerCase().contains('encryption'),
          ),
    );
  }
}

class MediaInfo {
  const MediaInfo({
    required this.format,
    required this.duration,
    required this.streams,
  });
  final String format;
  final Duration duration;
  final List<MediaStreamInfo> streams;
  bool get hasAudio => streams.any((s) => s.type == 'audio');
  MediaStreamInfo? get video => streams.where((s) => s.isVideo).firstOrNull;
  bool get isHdr => streams.any((s) => s.isHdr);
  bool get hasUnsupportedDolbyVision =>
      streams.any((s) => s.isVideo && s.unsupportedDolbyVision);
  bool get isProtected => streams.any((s) => s.encrypted);
  Map<String, Object?> toJson() => {
    'format': {
      'format_name': format,
      'duration': '${duration.inMicroseconds / 1000000}',
    },
    'streams': streams.map((s) => s.toJson()).toList(),
  };
  static MediaInfo fromProbe(Map<String, dynamic> json) {
    try {
      final format = json['format'] as Map? ?? {};
      final seconds = double.tryParse('${format['duration']}');
      if (seconds == null || !seconds.isFinite || seconds <= 0) {
        throw const MediaFailure(MediaError.invalidMedia);
      }
      final streams = (json['streams'] as List? ?? [])
          .whereType<Map>()
          .map(MediaStreamInfo.fromJson)
          .toList(growable: false);
      if (streams.isEmpty) throw const MediaFailure(MediaError.invalidMedia);
      return MediaInfo(
        format: '${format['format_name'] ?? 'unknown'}',
        duration: Duration(microseconds: (seconds * 1000000).round()),
        streams: List.unmodifiable(streams),
      );
    } on TypeError {
      throw const MediaFailure(MediaError.invalidMedia);
    }
  }
}
