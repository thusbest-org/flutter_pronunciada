## 2.0.0+1

* Switched project license to **MIT + NO CLAUDE License (MITNC-1.0)** (`LicenseRef-MITNC-1.0`).
* Updated `README.md` and iOS/macOS podspec license metadata accordingly.

## 2.0.0

* Initial release aligned with upstream `moglearn/pronunciada` `v2.0.0` and ONNX Runtime `1.28.2`.
* Added on-device CPU English pronunciation scoring via `dart:ffi` on a dedicated worker Isolate.
* Added prebuilt native binaries for Android (`arm64-v8a`), iOS (`arm64` device + `arm64`/`x86_64` simulator), and macOS (`universal2`).
* Added offline English target JSON builder (`en-GB` / `en-US` mutual alternatives + IPA fallback), 16 kHz PCM16 VAD recorder, online model manager, and configurable `strictness`.
