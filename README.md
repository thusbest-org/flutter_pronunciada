# flutter_pronunciada

Reusable Flutter FFI plugin for **on-device CPU English pronunciation scoring**, powered by [`moglearn/pronunciada`](https://github.com/moglearn/pronunciada) (pinned commit `6825999bcb5e98ba801f8f95e4e052b99452a7f8`).

## Features

- **100% On-device CPU inference** via `dart:ffi` on a single long-lived worker `Isolate` (zero UI jank, lazy-loaded, idle auto-unload).
- **Prebuilt Android `arm64-v8a` native libs tracked in git** (`android/src/main/jniLibs/arm64-v8a/libonnxruntime.so` & `libpronunciada-c-api.so`). No 32-bit `armeabi-v7a` support.
- **Models downloaded online (not bundled in APK)**:
  - `pronunciada.onnx` (~29.4 MB)
  - `pronunciada-en.bin` (~13.6 MB)
  - `pronunciada-en-lexicon.json.gz` (~1.2 MB, 124k English words)
- **Offline `pronunciada-target` v1 JSON builder** with British (`en-GB`) + American (`en-US`) mutual `alternatives` and pure-Dart IPA fallback for OOV words.
- **16 kHz mono PCM16 recorder + lightweight energy VAD** (reusing `package:record`).
- **Configurable `strictness` (`0.0–1.0`, default `0.5`)** passed straight through to `PronunciadaScore`.

## Install

Via local path:

```yaml
dependencies:
  flutter_pronunciada:
    path: ../flutter_pronunciada
```

Or via git once pushed to your remote:

```yaml
dependencies:
  flutter_pronunciada:
    git:
      url: <your-git-remote-url>
      ref: main
```

## Quick Start

```dart
import 'dart:io';
import 'package:flutter_pronunciada/flutter_pronunciada.dart';

// 1. Manage online model download (supports direct URLs or a custom downloader).
final manager = PronunciationModelManager(
  modelDirProvider: () => Directory('$appSupportDir/models/pronunciada'),
  assets: [
    const PronunciationModelAssetSpec(
      fileName: 'pronunciada.onnx',
      label: 'Acoustic model',
      estimatedBytes: 30807363,
      downloadUrl: 'https://cdn.example.com/pronunciada.onnx',
    ),
    // ... bundle & lexicon
  ],
);
await manager.download();

// 2. Build offline target JSON (supports en-GB / en-US).
final targetBuilder = EnglishTargetBuilder();
await targetBuilder.ensureLoaded(manager.enLexiconFile);
final targetJson = targetBuilder.buildTargetJson(
  'apple',
  phoneticUk: 'ˈæpəl',
  phoneticUs: 'ˈæpəl',
  accent: 'en-GB',
)!;

// 3. Record + score on CPU isolate with configurable strictness.
final engine = FfiPronunciationEngine();
final recorder = RecordPronunciationRecorder();
final evaluator = PronunciationScorerEvaluator(
  recorder: recorder,
  engine: engine,
  modelPath: manager.acousticModelFile.path,
  bundlePath: manager.enBundleFile.path,
  targetJson: targetJson,
  strictness: 0.5, // 0.0 lenient .. 1.0 strict
);

final result = await evaluator.captureAndScore(
  onAmplitude: (amp) {},
  onSpeechDetected: () {},
  onScoringStarted: () {},
);
print('score=${result.score}, passed(85)=${result.passed(85)}');
```

## `strictness` Parameter

- `0.0` — **lenient**: closer to "is the word understandable?"
- `0.5` — **default**: balanced standard operating point recommended by `pronunciada`
- `1.0` — **strict**: closer to "is every sound pronounced accurately?"

`strictness` changes every `prob` (sentence / word / sound) returned by `PronunciadaScore` without reloading or re-exporting any model files.

## Rebuilding Native Libraries & Exporting Models

```bash
# Build Android arm64-v8a .so directly into android/src/main/jniLibs/arm64-v8a/
./tool/build_pronunciada_native.sh --target android-arm64

# Build macOS host .dylib for local FFI tests
./tool/build_pronunciada_native.sh --target macos

# Export pronunciada.onnx, pronunciada-en.bin, and pronunciada-en-lexicon.json.gz
python3 tool/export_pronunciada_en.py --out dist/pronunciada-en
```

Future iOS (`xcframework`) and macOS (`.dylib`) plugin platforms can reuse the exact same Dart API and downloaded model files.
