/// FFmpeg's pinned legend/row shape plus an explicitly synthetic large catalog.
/// This stresses production admission without claiming a measured device list.
String nativeEncoderListing() =>
    '''
Encoders:
 V..... = Video
 A..... = Audio
 S..... = Subtitle
 .F.... = Frame-level multithreading
 ..S... = Slice-level multithreading
 ...X.. = Codec is experimental
 ....B. = Supports draw_horiz_band
 .....D = Supports direct rendering method 1
 ------
 V....D h264_mediacodec Android MediaCodec H.264
 V....D h264_videotoolbox VideoToolbox H.264
 A..... aac AAC
 A....D libmp3lame MP3
 A....D pcm_s16le PCM signed 16-bit little-endian
 V....D libaom-av1 AV1 (not a product output)
${List.generate(190, (index) => ' A....D synthetic_codec_$index unrelated stress encoder').join('\n')}
''';
