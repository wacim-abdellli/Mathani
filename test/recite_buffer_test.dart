import 'dart:typed_data';

import 'package:ayah_atlas/data/services/tajweed_former_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('encodePcm16ToWav emits valid 44-byte RIFF/WAVE PCM16 header (raw & padded)', () {
    final samples = Int16List.fromList([0, 1000, -1000, 32767, -32768]);
    final wav = encodePcm16ToWav(samples, sampleRate: 16000, padMs: 0, fadeMs: 0);
    expect(wav.length, 44 + samples.length * 2);
    expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
    expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    expect(String.fromCharCodes(wav.sublist(12, 16)), 'fmt ');
    expect(String.fromCharCodes(wav.sublist(36, 40)), 'data');
    final bd = ByteData.sublistView(wav);
    expect(bd.getUint16(20, Endian.little), 1); // PCM
    expect(bd.getUint16(22, Endian.little), 1); // mono
    expect(bd.getUint32(24, Endian.little), 16000);
    expect(bd.getUint16(34, Endian.little), 16);
    expect(bd.getUint32(40, Endian.little), samples.length * 2);
    expect(bd.getInt16(44 + 2, Endian.little), 1000);
    expect(bd.getInt16(44 + 4, Endian.little), -1000);

    // Default padded WAV cushions both ends with 80 ms silence (1280 samples each).
    final padded = encodePcm16ToWav(samples, sampleRate: 16000);
    expect(padded.length, 44 + (samples.length + 1280 * 2) * 2);
    final pbd = ByteData.sublistView(padded);
    expect(pbd.getInt16(44, Endian.little), 0);
    expect(pbd.getInt16(padded.length - 2, Endian.little), 0);
  });

  test('PcmTakeBuffer keeps monotonic timestamps after dropping oldest chunks', () {
    final buf = PcmTakeBuffer(sampleRate: 1000, maxSeconds: 2);
    // Push 3 x 1000-sample (1000 ms) chunks with distinct constant values.
    buf.add(Int16List(1000)..fillRange(0, 1000, 1)); // [0..1000 ms)
    buf.add(Int16List(1000)..fillRange(0, 1000, 2)); // [1000..2000 ms)
    buf.add(Int16List(1000)..fillRange(0, 1000, 3)); // [2000..3000 ms) -> drops chunk 1!

    expect(buf.originMs, 1000);
    expect(buf.totalMs, 3000);

    // Slicing [2200..2500 ms) MUST return samples with value 3, NOT drift!
    final slice = buf.sliceMs(startMs: 2200, endMs: 2500);
    expect(slice.length, 300);
    expect(slice.every((s) => s == 3), isTrue);

    // Slicing [1500..2100 ms) spans chunk 2 (500) + chunk 3 (100).
    final cross = buf.sliceMs(startMs: 1500, endMs: 2100);
    expect(cross.length, 600);
    expect(cross.sublist(0, 500).every((s) => s == 2), isTrue);
    expect(cross.sublist(500).every((s) => s == 3), isTrue);
  });
}
