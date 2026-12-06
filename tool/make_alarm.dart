import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Writes assets/audio/alarm.wav: a 2 second looping two-tone siren.
void main() {
  const rate = 22050;
  const seconds = 2;
  final frames = rate * seconds;
  final samples = Int16List(frames);

  for (var i = 0; i < frames; i++) {
    final t = i / rate;
    final phase = t % 0.5; // 0.5 s per tone
    final freq = (t ~/ 0.5).isEven ? 880.0 : 660.0;
    // Short fade in/out on each tone so the loop has no clicks.
    final fade = phase < 0.05 ? phase / 0.05 : (0.5 - phase) < 0.05 ? (0.5 - phase) / 0.05 : 1.0;
    samples[i] = (sin(2 * pi * freq * t) * 0.6 * fade * 32767).round();
  }

  final header = BytesBuilder();
  void ascii(String s) => header.add(s.codeUnits);
  void u32(int v) => header.add(Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little));
  void u16(int v) => header.add(Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little));

  final dataBytes = Uint8List(samples.length * 2);
  final dv = dataBytes.buffer.asByteData();
  for (var i = 0; i < samples.length; i++) {
    dv.setInt16(i * 2, samples[i], Endian.little);
  }

  ascii('RIFF');
  u32(36 + dataBytes.length);
  ascii('WAVE');
  ascii('fmt ');
  u32(16);
  u16(1); // PCM
  u16(1); // mono
  u32(rate);
  u32(rate * 2);
  u16(2);
  u16(16);
  ascii('data');
  u32(dataBytes.length);
  header.add(dataBytes);

  final dir = Directory('assets/audio');
  dir.createSync(recursive: true);
  final f = File('assets/audio/alarm.wav')..writeAsBytesSync(header.toBytes());
  stdout.writeln('wrote ${f.path} (${f.lengthSync()} bytes)');
}
