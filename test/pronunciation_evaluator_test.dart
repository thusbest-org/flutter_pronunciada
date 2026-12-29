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
    Duration speechStartTimeout = const Duration(seconds: 4),
    Duration endSilenceDuration = const Duration(milliseconds: 850),
    Duration maxDuration = const Duration(seconds: 5),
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
    double strictness = 0.5,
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
}
