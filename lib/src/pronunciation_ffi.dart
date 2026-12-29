import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'pronunciation_engine.dart';

// ---------------- Pronunciada C API FFI 绑定 ----------------
//
// 严格对齐 moglearn/pronunciada 官方 release v2.0.0 的 cpp/pronunciada/c-api/c-api.h。

final class _PronunciadaScorerConfig extends Struct {
  external Pointer<Utf8> model;
  external Pointer<Utf8> bundle;

  @Int32()
  external int numThreads;

  external Pointer<Utf8> provider;

  @Int32()
  external int debug;

  @Int32()
  external int leadIn;
}

final class _PronunciadaSound extends Struct {
  external Pointer<Utf8> ipa;

  @Float()
  external double prob;

  @Float()
  external double probLenient;

  @Float()
  external double probStrict;

  @Float()
  external double start;

  @Float()
  external double end;

  @Float()
  external double contrast;
}

final class _PronunciadaSyllable extends Struct {
  external Pointer<Utf8> text;

  @Int32()
  external int firstSound;

  @Int32()
  external int numSounds;

  @Float()
  external double start;

  @Float()
  external double end;

  @Int32()
  external int toneExpected;

  @Int32()
  external int toneHeard;

  @Float()
  external double toneProb;

  @Float()
  external double prob;

  @Int32()
  external int stressExpected;

  @Float()
  external double stressProb;
}

final class _PronunciadaWord extends Struct {
  external Pointer<Utf8> text;

  @Float()
  external double prob;

  @Float()
  external double soundsProb;

  @Float()
  external double presentProb;

  @Float()
  external double toneProb;

  @Int32()
  external int omitted;

  @Float()
  external double start;

  @Float()
  external double end;

  @Int32()
  external int firstSound;

  @Int32()
  external int numSounds;

  @Int32()
  external int firstSyllable;

  @Int32()
  external int numSyllables;

  @Float()
  external double stressProb;
}

final class _PronunciadaResult extends Struct {
  external Pointer<Utf8> error;

  @Float()
  external double prob;

  @Float()
  external double strictness;

  @Float()
  external double completeness;

  @Int32()
  external int numWords;

  @Int32()
  external int numSyllables;

  @Int32()
  external int numSounds;

  external Pointer<_PronunciadaWord> words;
  external Pointer<_PronunciadaSyllable> syllables;
  external Pointer<_PronunciadaSound> sounds;
  external Pointer<Utf8> warnings;
  external Pointer<Utf8> json;
}

final class _PronunciadaScorer extends Opaque {}

typedef _CreateScorerC =
    Pointer<_PronunciadaScorer> Function(Pointer<_PronunciadaScorerConfig>);
typedef _CreateScorerDart =
    Pointer<_PronunciadaScorer> Function(Pointer<_PronunciadaScorerConfig>);

typedef _DestroyScorerC = Void Function(Pointer<_PronunciadaScorer>);
typedef _DestroyScorerDart = void Function(Pointer<_PronunciadaScorer>);

typedef _ScoreC =
    Pointer<_PronunciadaResult> Function(
      Pointer<_PronunciadaScorer>,
      Pointer<Float>,
      Int32,
      Int32,
      Pointer<Utf8>,
      Float,
    );
typedef _ScoreDart =
    Pointer<_PronunciadaResult> Function(
      Pointer<_PronunciadaScorer>,
      Pointer<Float>,
      int,
      int,
      Pointer<Utf8>,
      double,
    );

typedef _DestroyResultC = Void Function(Pointer<_PronunciadaResult>);
typedef _DestroyResultDart = void Function(Pointer<_PronunciadaResult>);

class _NativeBindings {
  _NativeBindings(this.lib)
    : createScorer = lib.lookupFunction<_CreateScorerC, _CreateScorerDart>(
        'PronunciadaCreateScorer',
      ),
      destroyScorer = lib.lookupFunction<_DestroyScorerC, _DestroyScorerDart>(
        'PronunciadaDestroyScorer',
      ),
      score = lib.lookupFunction<_ScoreC, _ScoreDart>('PronunciadaScore'),
      destroyResult = lib.lookupFunction<_DestroyResultC, _DestroyResultDart>(
        'PronunciadaDestroyResult',
      );

  final DynamicLibrary lib;
  final _CreateScorerDart createScorer;
  final _DestroyScorerDart destroyScorer;
  final _ScoreDart score;
  final _DestroyResultDart destroyResult;

  static DynamicLibrary open({String? libraryPath}) {
    if (libraryPath != null && libraryPath.isNotEmpty) {
      return DynamicLibrary.open(libraryPath);
    }
    if (Platform.isAndroid) {
      try {
        DynamicLibrary.open('libonnxruntime.so');
      } catch (_) {}
      return DynamicLibrary.open('libpronunciada-c-api.so');
    }
    if (Platform.isMacOS) {
      try {
        return DynamicLibrary.open('libpronunciada-c-api.dylib');
      } catch (_) {
        return DynamicLibrary.open('PronunciadaCApi.framework/PronunciadaCApi');
      }
    }
    if (Platform.isIOS) {
      try {
        return DynamicLibrary.open('PronunciadaCApi.framework/PronunciadaCApi');
      } catch (_) {
        return DynamicLibrary.process();
      }
    }
    throw UnsupportedError('Pronunciada FFI 暂不支持当前平台: ${Platform.operatingSystem}');
  }
}

/// 运行在独立后台 Isolate 中的 Pronunciada CPU 推理引擎。
class FfiPronunciationEngine implements PronunciationEngine {
  FfiPronunciationEngine({this.libraryPath, this.numThreads});

  /// 可选动态库绝对路径（用于 macOS 主机本地 FFI 验证测试）。
  final String? libraryPath;

  /// CPU 推理线程数（默认 2..4，取核心数的一半）。
  final int? numThreads;

  Isolate? _isolate;
  SendPort? _workerPort;
  Future<SendPort>? _spawning;
  Timer? _idleTimer;
  int _nextId = 1;
  final _pending = <int, Completer<Map<String, Object?>>>{};
  bool _disposed = false;

  int get _effectiveThreads =>
      numThreads ?? math.max(2, math.min(4, Platform.numberOfProcessors ~/ 2));

  Future<SendPort> _ensureIsolate() {
    if (_disposed) return Future.error(StateError('engine disposed'));
    final existing = _workerPort;
    if (existing != null) return Future.value(existing);
    final running = _spawning;
    if (running != null) return running;
    final completer = Completer<SendPort>();
    final f = completer.future;
    _spawning = f;

    final readyPort = ReceivePort();
    Isolate.spawn(
      _workerMain,
      (readyPort.sendPort, libraryPath, _effectiveThreads),
      debugName: 'pronunciada-worker',
    ).then(
      (iso) {
        if (_disposed) {
          iso.kill(priority: Isolate.immediate);
          readyPort.close();
          if (!completer.isCompleted) {
            completer.completeError(StateError('engine disposed'));
          }
          return;
        }
        _isolate = iso;
      },
      onError: (Object e, StackTrace st) {
        readyPort.close();
        _spawning = null;
        if (!completer.isCompleted) completer.completeError(e, st);
      },
    );

    readyPort.listen((msg) {
      if (msg is SendPort) {
        _workerPort = msg;
        _spawning = null;
        if (!completer.isCompleted) completer.complete(msg);
        return;
      }
      if (msg is Map) {
        final id = (msg['id'] as num?)?.toInt();
        final c = id == null ? null : _pending.remove(id);
        c?.complete(msg.cast<String, Object?>());
      }
    });

    return f;
  }

  Future<Map<String, Object?>> _send(Map<String, Object?> payload) async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final port = await _ensureIsolate();
    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    port.send({...payload, 'id': id});
    return completer.future;
  }

  @override
  Future<void> warmup({
    required String modelPath,
    required String bundlePath,
  }) async {
    if (_disposed) return;
    final resp = await _send({
      'cmd': 'warmup',
      'modelPath': modelPath,
      'bundlePath': bundlePath,
    });
    final err = resp['error'] as String?;
    if (err != null && err.isNotEmpty) {
      throw StateError(err);
    }
  }

  @override
  Future<PronunciationScoreResult> score({
    required Float32List samples,
    required int sampleRate,
    required String targetJson,
    required String modelPath,
    required String bundlePath,
    double strictness = 0.65,
  }) async {
    if (_disposed) {
      return PronunciationScoreResult.failure('engine disposed');
    }
    try {
      final resp = await _send({
        'cmd': 'score',
        'samples': samples,
        'sampleRate': sampleRate,
        'targetJson': targetJson,
        'modelPath': modelPath,
        'bundlePath': bundlePath,
        'strictness': strictness.clamp(0.0, 1.0),
      });
      return PronunciationScoreResult.fromMap(resp);
    } catch (e) {
      return PronunciationScoreResult.failure(e.toString());
    }
  }

  @override
  Future<void> unload() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final port = _workerPort;
    if (port == null) return;
    await _send({'cmd': 'unload'});
  }

  @override
  void scheduleIdleUnload([Duration delay = const Duration(minutes: 2)]) {
    _idleTimer?.cancel();
    if (_disposed || _workerPort == null) return;
    _idleTimer = Timer(delay, () {
      _idleTimer = null;
      unawaited(unload());
    });
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _idleTimer?.cancel();
    _idleTimer = null;
    final port = _workerPort;
    _workerPort = null;
    if (port != null) {
      try {
        port.send({'cmd': 'dispose'});
      } catch (_) {}
    }
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.complete({'error': 'engine disposed'});
      }
    }
    _pending.clear();
    _isolate?.kill(priority: Isolate.beforeNextEvent);
    _isolate = null;
  }
}

void _workerMain((SendPort reply, String? libraryPath, int numThreads) init) {
  final (reply, libraryPath, numThreads) = init;
  final inbox = ReceivePort();
  reply.send(inbox.sendPort);

  _NativeBindings? bindings;
  Pointer<_PronunciadaScorer>? scorer;
  String? loadedModel;
  String? loadedBundle;

  void destroyCurrentScorer() {
    final s = scorer;
    final b = bindings;
    scorer = null;
    loadedModel = null;
    loadedBundle = null;
    if (s != null && s != nullptr && b != null) {
      b.destroyScorer(s);
    }
  }

  String? ensureScorer(String modelPath, String bundlePath) {
    if (scorer != null &&
        loadedModel == modelPath &&
        loadedBundle == bundlePath) {
      return null;
    }
    try {
      bindings ??= _NativeBindings(
        _NativeBindings.open(libraryPath: libraryPath),
      );
    } catch (e) {
      return '加载发音引擎动态库失败: $e';
    }
    destroyCurrentScorer();

    final cfg = calloc<_PronunciadaScorerConfig>();
    final modelPtr = modelPath.toNativeUtf8();
    final bundlePtr = bundlePath.toNativeUtf8();
    final providerPtr = 'cpu'.toNativeUtf8();
    try {
      cfg.ref
        ..model = modelPtr
        ..bundle = bundlePtr
        ..numThreads = numThreads
        ..provider = providerPtr
        ..debug = 0
        ..leadIn = 0;
      final created = bindings!.createScorer(cfg);
      if (created == nullptr) {
        return '初始化发音模型失败（请检查模型文件是否完整）';
      }
      scorer = created;
      loadedModel = modelPath;
      loadedBundle = bundlePath;
      return null;
    } finally {
      calloc.free(providerPtr);
      calloc.free(bundlePtr);
      calloc.free(modelPtr);
      calloc.free(cfg);
    }
  }

  inbox.listen((raw) {
    if (raw is! Map) return;
    final cmd = raw['cmd'] as String?;
    final id = (raw['id'] as num?)?.toInt();

    if (cmd == 'dispose') {
      destroyCurrentScorer();
      inbox.close();
      return;
    }

    if (cmd == 'unload') {
      destroyCurrentScorer();
      if (id != null) reply.send({'id': id, 'ok': true});
      return;
    }

    if (cmd == 'warmup') {
      final err = ensureScorer(
        raw['modelPath'] as String,
        raw['bundlePath'] as String,
      );
      if (id != null) {
        reply.send({'id': id, 'ok': err == null, 'error': ?err});
      }
      return;
    }

    if (cmd == 'score') {
      final modelPath = raw['modelPath'] as String;
      final bundlePath = raw['bundlePath'] as String;
      final err = ensureScorer(modelPath, bundlePath);
      if (err != null) {
        if (id != null) {
          reply.send({
            'id': id,
            'score': 0,
            'wordProb': 0.0,
            'soundsProb': 0.0,
            'presentProb': 0.0,
            'omitted': true,
            'error': err,
          });
        }
        return;
      }

      final samples = raw['samples'] as Float32List;
      final sampleRate = (raw['sampleRate'] as num).toInt();
      final targetJson = raw['targetJson'] as String;
      final strictness = (raw['strictness'] as num?)?.toDouble() ?? 0.65;

      final samplesPtr = samples.isEmpty
          ? Pointer<Float>.fromAddress(0)
          : calloc<Float>(samples.length);
      final targetPtr = targetJson.toNativeUtf8();
      Pointer<_PronunciadaResult> resPtr = nullptr;

      try {
        if (samples.isNotEmpty) {
          samplesPtr.asTypedList(samples.length).setAll(0, samples);
        }
        resPtr = bindings!.score(
          scorer!,
          samplesPtr,
          samples.length,
          sampleRate,
          targetPtr,
          strictness,
        );
        if (resPtr == nullptr) {
          if (id != null) {
            reply.send({
              'id': id,
              'score': 0,
              'wordProb': 0.0,
              'soundsProb': 0.0,
              'presentProb': 0.0,
              'omitted': true,
              'error': 'out of memory during scoring',
            });
          }
          return;
        }

        final r = resPtr.ref;
        final errStr = r.error == nullptr ? '' : r.error.toDartString();
        double wordProb = r.prob;
        double soundsProb = r.prob;
        double presentProb = r.completeness;
        var omitted = r.numWords <= 0;
        final phonemes = <Map<String, Object?>>[];
        final syllables = <Map<String, Object?>>[];

        if (errStr.isEmpty && r.numWords > 0 && r.words != nullptr) {
          if (r.numWords == 1) {
            final w = r.words[0];
            wordProb = w.prob;
            soundsProb = w.soundsProb;
            presentProb = w.presentProb;
            omitted = w.omitted != 0;
          } else {
            var sumProb = 0.0;
            var sumSounds = 0.0;
            var minPresent = 1.0;
            var anyOmitted = false;
            for (var i = 0; i < r.numWords; i++) {
              final w = r.words[i];
              sumProb += w.prob;
              sumSounds += w.soundsProb;
              if (w.presentProb < minPresent) minPresent = w.presentProb;
              if (w.omitted != 0) anyOmitted = true;
            }
            wordProb = sumProb / r.numWords;
            soundsProb = sumSounds / r.numWords;
            presentProb = minPresent;
            omitted = anyOmitted;
          }

          if (r.numSounds > 0 && r.sounds != nullptr) {
            for (var j = 0; j < r.numSounds; j++) {
              final s = r.sounds[j];
              phonemes.add({
                'ipa': s.ipa == nullptr ? '' : s.ipa.toDartString(),
                'prob': s.prob,
                'startSec': s.start,
                'endSec': s.end,
              });
            }
          }

          if (r.numSyllables > 0 && r.syllables != nullptr && phonemes.isNotEmpty) {
            for (var i = 0; i < r.numSyllables; i++) {
              final sy = r.syllables[i];
              final startIdx = sy.firstSound.clamp(0, phonemes.length).toInt();
              final endIdx = (sy.firstSound + math.max<int>(0, sy.numSounds))
                  .clamp(startIdx, phonemes.length)
                  .toInt();
              if (endIdx <= startIdx) continue;
              final slice = phonemes.sublist(startIdx, endIdx);
              final rawProb = sy.prob;
              final double sylProb;
              if (rawProb.isFinite && rawProb >= 0.0) {
                sylProb = rawProb.clamp(0.0, 1.0);
              } else {
                var sum = 0.0;
                var cnt = 0;
                for (final p in slice) {
                  final ipa = (p['ipa'] as String?) ?? '';
                  if (ipa.isEmpty) continue;
                  final v = (p['prob'] as num?)?.toDouble() ?? 0.0;
                  sum += v.isFinite ? v.clamp(0.0, 1.0) : 0.0;
                  cnt++;
                }
                sylProb = cnt > 0 ? (sum / cnt).clamp(0.0, 1.0) : 0.0;
              }
              syllables.add({
                'text': sy.text == nullptr ? '' : sy.text.toDartString(),
                'prob': sylProb,
                'startSec': sy.start,
                'endSec': sy.end,
                'phonemes': slice,
              });
            }
          }
        }

        final parsed = PronunciationScoreResult.fromCResult(
          sentenceProb: r.prob,
          wordProb: wordProb,
          soundsProb: soundsProb,
          presentProb: presentProb,
          omitted: omitted,
          phonemes: [for (final p in phonemes) PhonemeScore.fromMap(p)],
          syllables: [for (final s in syllables) SyllableScore.fromMap(s)],
          error: errStr.isEmpty ? null : errStr,
          wordCount: r.numWords,
        );

        if (id != null) {
          reply.send({
            'id': id,
            'score': parsed.score,
            'wordProb': parsed.wordProb,
            'soundsProb': parsed.soundsProb,
            'presentProb': parsed.presentProb,
            'omitted': parsed.omitted,
            'error': parsed.error,
            'phonemes': [for (final p in parsed.phonemes) p.toMap()],
            'syllables': [for (final s in parsed.syllables) s.toMap()],
          });
        }
      } finally {
        if (resPtr != nullptr) bindings!.destroyResult(resPtr);
        calloc.free(targetPtr);
        if (samples.isNotEmpty) calloc.free(samplesPtr);
      }
    }
  });
}
