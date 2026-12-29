import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_pronunciada/flutter_pronunciada.dart';
import 'package:flutter_test/flutter_test.dart';

Float32List _readWavMono16(File file) {
  final bytes = file.readAsBytesSync();
  final data = ByteData.sublistView(bytes);
  var offset = 12;
  while (offset + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    final size = data.getUint32(offset + 4, Endian.little);
    if (id == 'data') {
      final start = offset + 8;
      final sampleCount = size ~/ 2;
      final out = Float32List(sampleCount);
      for (var i = 0; i < sampleCount; i++) {
        out[i] = data.getInt16(start + i * 2, Endian.little) / 32768.0;
      }
      return out;
    }
    offset += 8 + size + (size.isOdd ? 1 : 0);
  }
  throw StateError('No data chunk in WAV ${file.path}');
}

File _firstExisting(List<String> candidates) {
  for (final c in candidates) {
    final f = File(c);
    if (f.existsSync()) return f;
  }
  return File(candidates.first);
}

void main() {
  final ortFw = File(
    'macos/flutter_pronunciada/Frameworks/onnxruntime.xcframework/macos-arm64_x86_64/libonnxruntime.dylib',
  );
  final dylib = _firstExisting([
    'macos/flutter_pronunciada/Frameworks/PronunciadaCApi.xcframework/macos-arm64_x86_64/libpronunciada-c-api.dylib',
    'build/pronunciada-macos/libpronunciada-c-api.dylib',
    '../mr_reader/build/pronunciada-macos/libpronunciada-c-api.dylib',
  ]);
  final model = _firstExisting([
    'dist/pronunciada-en/pronunciada.onnx',
    '../mr_reader/dist/pronunciada-en/pronunciada.onnx',
  ]);
  final bundle = _firstExisting([
    'dist/pronunciada-en/pronunciada-en.bin',
    '../mr_reader/dist/pronunciada-en/pronunciada-en.bin',
  ]);
  final lex = _firstExisting([
    'dist/pronunciada-en/pronunciada-en-lexicon.json.gz',
    '../mr_reader/dist/pronunciada-en/pronunciada-en-lexicon.json.gz',
  ]);
  final sampleWav = _firstExisting([
    '.cache/samples/en-clean.wav',
    '../mr_reader/.cache/samples/en-clean.wav',
  ]);

  final ready =
      dylib.existsSync() &&
      model.existsSync() &&
      bundle.existsSync() &&
      lex.existsSync() &&
      sampleWav.existsSync();

  test(
    'real macOS CPU FFI scoring honors strictness and distinguishes clean vs silence',
    () async {
      if (ortFw.existsSync() && dylib.path.contains('xcframework')) {
        DynamicLibrary.open(ortFw.absolute.path);
      }
      final engine = FfiPronunciationEngine(
        libraryPath: dylib.absolute.path,
        numThreads: 4,
      );
      addTearDown(engine.dispose);

      final builder = EnglishTargetBuilder();
      await builder.ensureLoaded(lex);

      final targetJson = builder.buildTargetJson(
        'It was good for me',
        accent: 'en-US',
      )!;
      final wavSamples = _readWavMono16(sampleWav);

      final lenient = await engine.score(
        samples: wavSamples,
        sampleRate: 16000,
        targetJson: targetJson,
        modelPath: model.absolute.path,
        bundlePath: bundle.absolute.path,
        strictness: 0.2,
      );
      final strict = await engine.score(
        samples: wavSamples,
        sampleRate: 16000,
        targetJson: targetJson,
        modelPath: model.absolute.path,
        bundlePath: bundle.absolute.path,
        strictness: 0.8,
      );
      expect(lenient.isOk, isTrue);
      expect(strict.isOk, isTrue);
      expect(lenient.score, greaterThanOrEqualTo(strict.score));
      expect(lenient.syllables, isNotEmpty);
      final groupedCount = lenient.syllables.fold<int>(
        0,
        (sum, s) => sum + s.phonemes.length,
      );
      expect(groupedCount, lenient.phonemes.length);

      final silence = await engine.score(
        samples: Float32List(16000),
        sampleRate: 16000,
        targetJson: builder.buildTargetJson('apple', accent: 'en-US')!,
        modelPath: model.absolute.path,
        bundlePath: bundle.absolute.path,
      );
      expect(silence.score, lessThan(40));
    },
    skip: !ready,
  );
}
