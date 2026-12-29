import 'package:flutter/foundation.dart';

import 'pronunciation_engine.dart';
import 'pronunciation_recorder.dart';

/// 单轮发音评分执行器抽象接口（供上层学习/跟读状态机接入）。
abstract class PronunciationRoundEvaluator {
  Future<bool> requestPermission();

  Future<PronunciationScoreResult> captureAndScore({
    required void Function(double amplitude) onAmplitude,
    required VoidCallback onSpeechDetected,
    required VoidCallback onScoringStarted,
  });

  Future<void> finishRecordingEarly();

  Future<void> cancel();

  Future<void> dispose();
}

/// 默认实现：串联 [PronunciationRecorder] 与端侧 [PronunciationEngine]。
///
/// 通过 [strictness] 控制发音严格度（`0.0` 宽松 .. `1.0` 严格，默认 `0.5`）。
class PronunciationScorerEvaluator implements PronunciationRoundEvaluator {
  PronunciationScorerEvaluator({
    required this.recorder,
    required this.engine,
    required this.modelPath,
    required this.bundlePath,
    required this.targetJson,
    this.strictness = 0.5,
    this.speechStartTimeout = const Duration(seconds: 4),
    this.endSilenceDuration = const Duration(milliseconds: 850),
    this.maxDuration = const Duration(seconds: 5),
  });

  final PronunciationRecorder recorder;
  final PronunciationEngine engine;
  final String modelPath;
  final String bundlePath;
  final String targetJson;

  /// 评分严格度（`0.0` 宽松 .. `1.0` 严格，默认 `0.5`）。
  final double strictness;
  final Duration speechStartTimeout;
  final Duration endSilenceDuration;
  final Duration maxDuration;

  @override
  Future<bool> requestPermission() => recorder.requestPermission();

  @override
  Future<PronunciationScoreResult> captureAndScore({
    required void Function(double amplitude) onAmplitude,
    required VoidCallback onSpeechDetected,
    required VoidCallback onScoringStarted,
  }) async {
    final rec = await recorder.recordWord(
      speechStartTimeout: speechStartTimeout,
      endSilenceDuration: endSilenceDuration,
      maxDuration: maxDuration,
      onAmplitude: onAmplitude,
      onSpeechDetected: onSpeechDetected,
    );
    if (!rec.hadSpeech || rec.samples.isEmpty) {
      return const PronunciationScoreResult.noSpeech();
    }
    onScoringStarted();
    return engine.score(
      samples: rec.samples,
      sampleRate: rec.sampleRate,
      targetJson: targetJson,
      modelPath: modelPath,
      bundlePath: bundlePath,
      strictness: strictness.clamp(0.0, 1.0),
    );
  }

  @override
  Future<void> finishRecordingEarly() => recorder.finishEarly();

  @override
  Future<void> cancel() => recorder.cancel();

  @override
  Future<void> dispose() async {}
}
