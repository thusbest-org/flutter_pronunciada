import 'package:flutter/foundation.dart';
import 'package:flutter_pronunciada/flutter_pronunciada.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeRecorder implements PronunciationRecorder {
  _FakeRecorder(this.recording);

  final PronunciationRecording recording;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<PronunciationRecording> recordWord({
    Duration? speechStartTimeout = const Duration(seconds: 5),
    Duration endSilenceDuration = const Duration(milliseconds: 900),
    Duration maxSpeechDuration = const Duration(seconds: 5),
    Duration maxDuration = const Duration(seconds: 14),
    void Function(double amplitude)? onAmplitude,
    VoidCallback? onSpeechDetected,
  }) async {
    onAmplitude?.call(0.5);
    onSpeechDetected?.call();
    return recording;
  }

  @override
  Future<void> finishEarly() async {}

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async {}
}

class _CapturingEngine implements PronunciationEngine {
  double? capturedStrictness;

  @override
  Future<void> warmup({
    required String modelPath,
    required String bundlePath,
  }) async {}

  @override
  Future<PronunciationScoreResult> score({
    required Float32List samples,
    required int sampleRate,
    required String targetJson,
    required String modelPath,
    required String bundlePath,
    double strictness = 0.65,
  }) async {
    capturedStrictness = strictness;
    return const PronunciationScoreResult(
      score: 90,
      wordProb: 0.90,
      soundsProb: 0.91,
      presentProb: 0.99,
      omitted: false,
    );
  }

  @override
  Future<void> unload() async {}

  @override
  void scheduleIdleUnload([Duration delay = const Duration(minutes: 2)]) {}

  @override
  Future<void> dispose() async {}
}

void main() {
  test('forwards strictness (clamped 0..1) from evaluator to engine', () async {
    final engine = _CapturingEngine();
    final evaluator = PronunciationScorerEvaluator(
      recorder: _FakeRecorder(
        PronunciationRecording(
          samples: Float32List(1600),
          hadSpeech: true,
          duration: const Duration(milliseconds: 100),
        ),
      ),
      engine: engine,
      modelPath: '/tmp/m.onnx',
      bundlePath: '/tmp/en.bin',
      targetJson: '{}',
      strictness: 0.7,
    );

    final res = await evaluator.captureAndScore(
      onAmplitude: (_) {},
      onSpeechDetected: () {},
      onScoringStarted: () {},
    );
    expect(res.score, 90);
    expect(engine.capturedStrictness, 0.7);
  });

  test('resolves and caches targetJson lazily via targetJsonProvider', () async {
    final engine = _CapturingEngine();
    var calls = 0;
    final evaluator = PronunciationScorerEvaluator(
      recorder: _FakeRecorder(
        PronunciationRecording(
          samples: Float32List(1600),
          hadSpeech: true,
          duration: const Duration(milliseconds: 100),
        ),
      ),
      engine: engine,
      modelPath: '/tmp/m.onnx',
      bundlePath: '/tmp/en.bin',
      targetJsonProvider: () async {
        calls++;
        return '{"format":"pronunciada-target"}';
      },
    );

    final first = await evaluator.captureAndScore(
      onAmplitude: (_) {},
      onSpeechDetected: () {},
      onScoringStarted: () {},
    );
    final second = await evaluator.captureAndScore(
      onAmplitude: (_) {},
      onSpeechDetected: () {},
      onScoringStarted: () {},
    );
    expect(first.score, 90);
    expect(second.score, 90);
    expect(calls, 1);
  });

  test('returns failure when targetJsonProvider yields null', () async {
    final engine = _CapturingEngine();
    final evaluator = PronunciationScorerEvaluator(
      recorder: _FakeRecorder(
        PronunciationRecording(
          samples: Float32List(1600),
          hadSpeech: true,
          duration: const Duration(milliseconds: 100),
        ),
      ),
      engine: engine,
      modelPath: '/tmp/m.onnx',
      bundlePath: '/tmp/en.bin',
      targetJsonProvider: () async => null,
    );

    final res = await evaluator.captureAndScore(
      onAmplitude: (_) {},
      onSpeechDetected: () {},
      onScoringStarted: () {},
    );
    expect(res.isOk, isFalse);
    expect(res.error, 'missing pronunciation target');
    expect(engine.capturedStrictness, isNull);
  });

  test('returns noSpeech without calling engine when no speech detected', () async {
    final engine = _CapturingEngine();
    final evaluator = PronunciationScorerEvaluator(
      recorder: _FakeRecorder(
        PronunciationRecording(
          samples: Float32List(0),
          hadSpeech: false,
          duration: Duration.zero,
        ),
      ),
      engine: engine,
      modelPath: '/tmp/m.onnx',
      bundlePath: '/tmp/en.bin',
      targetJson: '{}',
    );

    final res = await evaluator.captureAndScore(
      onAmplitude: (_) {},
      onSpeechDetected: () {},
      onScoringStarted: () {},
    );
    expect(res.noSpeech, isTrue);
    expect(engine.capturedStrictness, isNull);
  });

  test('PronunciationScoreResult.fromCResult uses min(wordProb, soundsProb) and penalizes missing phonemes', () {
    final full = PronunciationScoreResult.fromCResult(
      sentenceProb: 0.985,
      wordProb: 0.985,
      soundsProb: 0.975,
      presentProb: 0.997,
      omitted: false,
      phonemes: const [
        PhonemeScore(ipa: 'm', prob: 0.97),
        PhonemeScore(ipa: 'j', prob: 0.98),
        PhonemeScore(ipa: 'u', prob: 0.99),
        PhonemeScore(ipa: 'z', prob: 0.95),
        PhonemeScore(ipa: 'ɪ', prob: 0.96),
        PhonemeScore(ipa: 'k', prob: 0.98),
        PhonemeScore(ipa: 'ə', prob: 0.95),
        PhonemeScore(ipa: 'l̴', prob: 0.88),
      ],
    );
    expect(full.score, greaterThanOrEqualTo(95));

    // musical 只读 music：尾音素 l̴ 明显缺失（0.36）
    final musicOnly = PronunciationScoreResult.fromCResult(
      sentenceProb: 0.837,
      wordProb: 0.837,
      soundsProb: 0.88,
      presentProb: 0.998,
      omitted: false,
      phonemes: const [
        PhonemeScore(ipa: 'm', prob: 0.98),
        PhonemeScore(ipa: 'j', prob: 0.99),
        PhonemeScore(ipa: 'u', prob: 0.99),
        PhonemeScore(ipa: 'z', prob: 0.97),
        PhonemeScore(ipa: 'ɪ', prob: 0.97),
        PhonemeScore(ipa: 'k', prob: 0.98),
        PhonemeScore(ipa: 'ə', prob: 0.87),
        PhonemeScore(ipa: 'l̴', prob: 0.36),
      ],
    );
    expect(musicOnly.score, lessThan(85));

    // wonderful 只读 wonder：soundsProb 很低且尾音节缺失
    final wonderOnly = PronunciationScoreResult.fromCResult(
      sentenceProb: 0.911,
      wordProb: 0.911,
      soundsProb: 0.432,
      presentProb: 0.96,
      omitted: false,
      phonemes: const [
        PhonemeScore(ipa: 'w', prob: 0.95),
        PhonemeScore(ipa: 'ə', prob: 0.87),
        PhonemeScore(ipa: 'n', prob: 0.96),
        PhonemeScore(ipa: 'd', prob: 0.93),
        PhonemeScore(ipa: 'ɜ˞', prob: 0.88),
        PhonemeScore(ipa: 'f', prob: 0.27),
        PhonemeScore(ipa: 'ə', prob: 0.35),
        PhonemeScore(ipa: 'l̴', prob: 0.25),
      ],
    );
    expect(wonderOnly.score, lessThan(40));
  });

  test('PronunciationScorerEvaluator defaults strictness to 0.65', () {
    final evaluator = PronunciationScorerEvaluator(
      recorder: _FakeRecorder(
        PronunciationRecording(
          samples: Float32List(1600),
          hadSpeech: true,
          duration: const Duration(milliseconds: 100),
        ),
      ),
      engine: _CapturingEngine(),
      modelPath: '/tmp/m.onnx',
      bundlePath: '/tmp/en.bin',
      targetJson: '{}',
    );
    expect(evaluator.strictness, 0.65);
  });

  test('SyllableScore serializes and parses cleanly inside PronunciationScoreResult', () {
    const syl = SyllableScore(
      text: 'cal',
      prob: 0.75,
      phonemes: [
        PhonemeScore(ipa: 'k', prob: 0.96),
        PhonemeScore(ipa: 'ə', prob: 0.90),
        PhonemeScore(ipa: 'l̴', prob: 0.35),
      ],
    );
    expect(syl.minPhonemeProb, closeTo(0.35, 0.001));

    final parsed = PronunciationScoreResult.fromMap({
      'score': 78,
      'wordProb': 0.78,
      'soundsProb': 0.80,
      'presentProb': 0.99,
      'omitted': false,
      'syllables': [syl.toMap()],
    });
    expect(parsed.syllables, hasLength(1));
    expect(parsed.syllables.first.text, 'cal');
    expect(parsed.syllables.first.phonemes, hasLength(3));
    expect(parsed.syllables.first.minPhonemeProb, closeTo(0.35, 0.001));
  });
}
