import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/jobs/job_snapshots.dart';
import 'package:video_converter/media/ffmpeg_runtime.dart';

import 'support/native_encoder_inventory.dart';

void main() {
  test('pinned FFmpeg legends are not encoders; real names stay verbatim', () {
    final encoders = FfmpegRuntime.parseEncoderListing(nativeEncoderListing());
    expect(encoders, hasLength(196));
    expect(encoders, isNot(contains('=')));
    expect(
      encoders,
      containsAll([
        'h264_mediacodec',
        'h264_videotoolbox',
        'aac',
        'libmp3lame',
        'pcm_s16le',
        'libaom-av1',
      ]),
    );
    expect(encoders, isNot(contains('libaom_av1')));
    expect(() => encoders.add('other'), throwsUnsupportedError);
    expect(
      FfmpegRuntime.parseEncoderListing(
        ' V..... = Video\n A..... = Audio\n S..... = Subtitle\n',
      ),
      isEmpty,
    );
  });

  test(
    'product projection stays bounded and strict with a full native inventory',
    () {
      final inventory = FfmpegRuntime.parseEncoderListing(
        nativeEncoderListing(),
      );
      final snapshot = CapabilitySnapshot.forProduct(inventory);
      expect(snapshot.encoders, {
        'h264_mediacodec',
        'h264_videotoolbox',
        'aac',
        'libmp3lame',
        'pcm_s16le',
      });
      expect(
        CapabilitySnapshot.fromJson(snapshot.toJson()).toJson(),
        snapshot.toJson(),
      );
      expect(utf8.encode(jsonEncode(snapshot.toJson())).length, lessThan(1024));
      expect(inventory, hasLength(196));
      // Do not loosen the durable format to accept the full catalog or legends.
      expect(
        () => CapabilitySnapshot.fromJson({
          ...snapshot.toJson(),
          'encoders': inventory.toList(),
        }),
        throwsFormatException,
      );
      expect(
        () => CapabilitySnapshot.fromJson({
          ...snapshot.toJson(),
          'encoders': ['aac', '='],
        }),
        throwsFormatException,
      );
      expect(() => snapshot.encoders.add('libaom-av1'), throwsUnsupportedError);
    },
  );

  test('product projection never invents unavailable encoders', () {
    final snapshot = CapabilitySnapshot.forProduct([
      'aac',
      'libaom-av1',
      '=',
      'future',
    ]);
    expect(snapshot.encoders, {'aac'});
    expect(snapshot.maxLongEdge, 1920);
    expect(snapshot.maxShortEdge, 1080);
    expect(snapshot.maxFrameRate, 30);
    expect(CapabilitySnapshot.forProduct(['future']).encoders, isEmpty);
  });
}
