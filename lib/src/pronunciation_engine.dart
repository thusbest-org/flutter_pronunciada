import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// 单个音素的评分结果。
@immutable
class PhonemeScore {
  const PhonemeScore({
    required this.ipa,
    required this.prob,
    this.startSec = 0.0,
    this.endSec = 0.0,
  });

  final String ipa;

  /// 通过概率（0.0–1.0）。
  final double prob;
  final double startSec;
  final double endSec;

  factory PhonemeScore.fromMap(Map<String, Object?> m) => PhonemeScore(
    ipa: (m['ipa'] as String?) ?? '',
    prob: (m['prob'] as num?)?.toDouble() ?? 0.0,
    startSec: (m['startSec'] as num?)?.toDouble() ?? 0.0,
    endSec: (m['endSec'] as num?)?.toDouble() ?? 0.0,
  );

  Map<String, Object?> toMap() => {
    'ipa': ipa,
    'prob': prob,
    'startSec': startSec,
    'endSec': endSec,
  };
}

/// 单个音节的评分结果（包含归属该音节的逐音素列表）。
@immutable
class SyllableScore {
  const SyllableScore({
    this.text = '',
    required this.prob,
    this.phonemes = const [],
    this.startSec = 0.0,
    this.endSec = 0.0,
  });

  final String text;

  /// 音节综合通过概率（0.0–1.0）。
  final double prob;
  final List<PhonemeScore> phonemes;
  final double startSec;
  final double endSec;

  /// 该音节内最低的音素概率（用于直观决定音节块整体着色）。
  double get minPhonemeProb {
    var minP = prob.isFinite ? prob.clamp(0.0, 1.0) : 0.0;
    var found = false;
    for (final p in phonemes) {
      if (p.ipa.isEmpty) continue;
      final v = p.prob.isFinite ? p.prob.clamp(0.0, 1.0) : 0.0;
      if (!found || v < minP) {
        minP = v;
        found = true;
      }
    }
    return minP;
  }

  factory SyllableScore.fromMap(Map<String, Object?> m) {
    final rawPhones = (m['phonemes'] as List?) ?? const [];
    return SyllableScore(
      text: (m['text'] as String?) ?? '',
      prob: (m['prob'] as num?)?.toDouble() ?? 0.0,
      startSec: (m['startSec'] as num?)?.toDouble() ?? 0.0,
      endSec: (m['endSec'] as num?)?.toDouble() ?? 0.0,
      phonemes: [
        for (final p in rawPhones)
          if (p is Map) PhonemeScore.fromMap(p.cast<String, Object?>()),
      ],
    );
  }

  Map<String, Object?> toMap() => {
    'text': text,
    'prob': prob,
    'startSec': startSec,
    'endSec': endSec,
    'phonemes': [for (final p in phonemes) p.toMap()],
  };
}

/// 单次单词发音评分结果。
@immutable
class PronunciationScoreResult {
  const PronunciationScoreResult({
    required this.score,
    required this.wordProb,
    required this.soundsProb,
    required this.presentProb,
    required this.omitted,
    this.phonemes = const [],
    this.syllables = const [],
    this.error,
    this.noSpeech = false,
  });

  /// 百分制得分（0–100）。
  final int score;

  /// 单词综合通过概率（0.0–1.0）。
  final double wordProb;
  final double soundsProb;
  final double presentProb;
  final bool omitted;
  final List<PhonemeScore> phonemes;
  final List<SyllableScore> syllables;
  final String? error;
  final bool noSpeech;

  bool get isOk => error == null || error!.isEmpty;

  /// 按配置的通关分数（默认 85）判定是否合格。
  bool passed(int passScore) =>
      isOk && !omitted && !noSpeech && score >= passScore;

  /// 未检测到有效语音（超时未开口 / 音频过短）。
  const factory PronunciationScoreResult.noSpeech() = _NoSpeechResult;

  factory PronunciationScoreResult.failure(String message) =>
      PronunciationScoreResult(
        score: 0,
        wordProb: 0,
        soundsProb: 0,
        presentProb: 0,
        omitted: true,
        error: message,
      );

  /// 将 Pronunciada C API 输出换算为业务百分制结果。
  factory PronunciationScoreResult.fromCResult({
    required double sentenceProb,
    required double wordProb,
    required double soundsProb,
    required double presentProb,
    required bool omitted,
    required List<PhonemeScore> phonemes,
    List<SyllableScore> syllables = const [],
    String? error,
    int wordCount = 1,
  }) {
    if (error != null && error.isNotEmpty) {
      return PronunciationScoreResult.failure(error);
    }
    if (wordCount <= 0 || omitted || presentProb < 0.25) {
      return PronunciationScoreResult(
        score: 0,
        wordProb: wordProb,
        soundsProb: soundsProb,
        presentProb: presentProb,
        omitted: true,
        phonemes: phonemes,
        syllables: syllables,
      );
    }
    final safeWord = wordProb.isFinite
        ? wordProb.clamp(0.0, 1.0)
        : sentenceProb.clamp(0.0, 1.0);
    final safeSounds = soundsProb.isFinite
        ? soundsProb.clamp(0.0, 1.0)
        : safeWord;
    // 同时受整体词分与音素平均分约束，防止尾音节缺失仍拿到虚高 wordProb。
    final baseProb = math.min(safeWord, safeSounds);
    // 对严重缺失/吞掉的音素（prob < 0.45）施加平滑扣分，杜绝只读前半词混过关。
    var missingPenalty = 0.0;
    for (final p in phonemes) {
      if (p.ipa.isEmpty) continue;
      final prob = p.prob.isFinite ? p.prob.clamp(0.0, 1.0) : 0.0;
      if (prob < 0.45) {
        missingPenalty += ((0.45 - prob) / 0.45) * 0.28;
      }
    }
    missingPenalty = missingPenalty.clamp(0.0, 0.55);
    final effectiveProb = (baseProb * (1.0 - missingPenalty)).clamp(0.0, 1.0);
    final pct = (effectiveProb * 100.0).round().clamp(0, 100);
    return PronunciationScoreResult(
      score: pct,
      wordProb: baseProb,
      soundsProb: safeSounds,
      presentProb: presentProb.clamp(0.0, 1.0),
      omitted: false,
      phonemes: phonemes,
      syllables: syllables,
    );
  }

  factory PronunciationScoreResult.fromMap(Map<String, Object?> m) {
    final rawPhones = (m['phonemes'] as List?) ?? const [];
    final rawSyls = (m['syllables'] as List?) ?? const [];
    return PronunciationScoreResult(
      score: (m['score'] as num?)?.toInt() ?? 0,
      wordProb: (m['wordProb'] as num?)?.toDouble() ?? 0.0,
      soundsProb: (m['soundsProb'] as num?)?.toDouble() ?? 0.0,
      presentProb: (m['presentProb'] as num?)?.toDouble() ?? 0.0,
      omitted: m['omitted'] == true,
      noSpeech: m['noSpeech'] == true,
      error: m['error'] as String?,
      phonemes: [
        for (final p in rawPhones)
          if (p is Map) PhonemeScore.fromMap(p.cast<String, Object?>()),
      ],
      syllables: [
        for (final s in rawSyls)
          if (s is Map) SyllableScore.fromMap(s.cast<String, Object?>()),
      ],
    );
  }
}

class _NoSpeechResult extends PronunciationScoreResult {
  const _NoSpeechResult()
    : super(
        score: 0,
        wordProb: 0,
        soundsProb: 0,
        presentProb: 0,
        omitted: true,
        noSpeech: true,
      );
}

/// 端侧发音评分引擎抽象接口（测试可注入 fake，生产走 [FfiPronunciationEngine]）。
abstract class PronunciationEngine {
  /// 异步预热加载声学模型与语言包。
  Future<void> warmup({
    required String modelPath,
    required String bundlePath,
  });

  /// 对 16 kHz 单声道 float32 PCM 音频执行端侧评分。
  ///
  /// [strictness]：评分严格度（`0.0` 宽松 .. `1.0` 严格，默认 `0.65`）。
  Future<PronunciationScoreResult> score({
    required Float32List samples,
    required int sampleRate,
    required String targetJson,
    required String modelPath,
    required String bundlePath,
    double strictness = 0.65,
  });

  /// 立即销毁原生 scorer 释放内存。
  Future<void> unload();

  /// 延迟自动释放内存（离开学习页后调用；再次评分会自动取消）。
  void scheduleIdleUnload([Duration delay = const Duration(minutes: 2)]);

  Future<void> dispose();
}
