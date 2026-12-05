import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// Synthetic mono PCM; no personal media or network is needed for smoke tests.
Future<File> createToneFixture(Directory directory, {int seconds = 3}) async {
  await directory.create(recursive: true);
  const sampleRate = 44100;
  final samples = sampleRate * seconds;
  final data = ByteData(44 + samples * 2);
  void ascii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      data.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  data.setUint32(4, 36 + samples * 2, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, samples * 2, Endian.little);
  for (var i = 0; i < samples; i++) {
    data.setInt16(
      44 + i * 2,
      (math.sin(2 * math.pi * 440 * i / sampleRate) * 8192).round(),
      Endian.little,
    );
  }
  return File('${directory.path}/synthetic tone.wav')
      .writeAsBytes(data.buffer.asUint8List(), flush: true);
}
