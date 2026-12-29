# flutter_pronunciada

Reusable Flutter FFI plugin for **on-device CPU English pronunciation scoring**, wrapping the official release of [`moglearn/pronunciada`](https://github.com/moglearn/pronunciada).

> **License**: This project is licensed under the **[MIT + NO CLAUDE License (MITNC-1.0)](https://github.com/the-shop/mitnc/blob/main/versions/MITNC-1.0/LICENSE)** (`LicenseRef-MITNC-1.0`). See [License](#license) below.

## Version & Upstream Alignment

This plugin's version **mirrors the upstream `moglearn/pronunciada` release version**. All prebuilt native binaries are compiled directly from official upstream release tags (never from untagged `main` commits).

| Component | Version | Source |
| --- | --- | --- |
| `flutter_pronunciada` | **`2.0.0+1`** | https://github.com/thusbest-org/flutter_pronunciada |
| Upstream `moglearn/pronunciada` | **`v2.0.0`** | [Release `v2.0.0`](https://github.com/moglearn/pronunciada/releases/tag/v2.0.0) |
| ONNX Runtime (prebuilt) | **`1.28.2`** | [csukuangfj/onnxruntime-libs `v1.28.2`](https://github.com/csukuangfj/onnxruntime-libs/releases/tag/v1.28.2) |

## Platform Support Matrix

| Platform | Target / Architectures | Min OS | Prebuilt Artifact (tracked in git) |
| --- | --- | --- | --- |
| **Android** | `arm64-v8a` (64-bit only; no 32-bit `armeabi-v7a`) | API 24 | `android/src/main/jniLibs/arm64-v8a/{libpronunciada-c-api.so,libonnxruntime.so}` |
| **iOS** | `ios-arm64` device + `ios-arm64_x86_64-simulator` | iOS 15.0 | `ios/flutter_pronunciada/Frameworks/{PronunciadaCApi.xcframework,onnxruntime.xcframework}` |
| **macOS** | universal2 (`arm64` + `x86_64`) | macOS 12.0 | `macos/flutter_pronunciada/Frameworks/{PronunciadaCApi.xcframework,onnxruntime.xcframework}` |

## Features

- **100% On-device CPU inference** via `dart:ffi` on a single long-lived worker `Isolate` (zero UI jank, lazy-loaded, idle auto-unload).
- **Models downloaded online (not bundled in app binary)**:
  - `pronunciada.onnx` (~29.4 MB)
  - `pronunciada-en.bin` (~13.6 MB)
  - `pronunciada-en-lexicon.json.gz` (~1.2 MB, 124k English words)
- **Offline `pronunciada-target` v1 JSON builder** with British (`en-GB`) + American (`en-US`) mutual `alternatives` and pure-Dart IPA fallback for OOV words.
- **16 kHz mono PCM16 recorder + lightweight energy VAD** (reusing `package:record`).
- **Configurable `strictness` (`0.0–1.0`, default `0.5`)** passed straight through to `PronunciadaScore`.

## Install

Via git:

```yaml
dependencies:
  flutter_pronunciada:
    git:
      url: https://github.com/thusbest-org/flutter_pronunciada.git
      ref: v2.0.0
```

Or via local path:

```yaml
dependencies:
  flutter_pronunciada:
    path: ../flutter_pronunciada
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

## Rebuilding Native Binaries & Exporting Models

All build scripts download and compile from the official **`moglearn/pronunciada` `v2.0.0`** release archive.

```bash
# Android arm64-v8a (.so -> android/src/main/jniLibs/arm64-v8a/)
./tool/build_pronunciada_native.sh --target android-arm64

# iOS device + simulator (.xcframework -> ios/flutter_pronunciada/Frameworks/)
./tool/build_pronunciada_native.sh --target ios

# macOS universal2 (.xcframework -> macos/flutter_pronunciada/Frameworks/)
./tool/build_pronunciada_native.sh --target macos

# Build all targets
./tool/build_pronunciada_native.sh --target all

# Export pronunciada.onnx, pronunciada-en.bin, and pronunciada-en-lexicon.json.gz
python3 tool/export_pronunciada_en.py --out dist/pronunciada-en
```

## License

This project is licensed under the **[MIT + NO CLAUDE License (MITNC-1.0)](https://github.com/the-shop/mitnc/blob/main/versions/MITNC-1.0/LICENSE)** (`SPDX-License-Identifier: LicenseRef-MITNC-1.0`). See the [LICENSE](LICENSE) file for the full text.

Third-party components bundled or wrapped by this plugin retain their respective licenses (see [NOTICE](NOTICE)):

- **`moglearn/pronunciada` (`v2.0.0`)**: Apache License 2.0
- **`ONNX Runtime` (`1.28.2`)**: MIT License
- **`kaldi-native-fbank` (`v1.23.3`)**: Apache License 2.0
