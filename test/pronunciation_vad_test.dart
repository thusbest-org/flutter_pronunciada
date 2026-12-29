import 'package:flutter_pronunciada/flutter_pronunciada.dart';
import 'package:flutter_test/flutter_test.dart';

List<AdaptiveVadEvent> feedFrames(
  AdaptiveEnergyVad vad,
  double rms, {
  required int durationMs,
  int frameMs = 20,
}) {
  final events = <AdaptiveVadEvent>[];
  var elapsed = 0;
  while (elapsed < durationMs) {
    events.add(vad.processFrame(rms: rms, frameMs: frameMs));
    elapsed += frameMs;
  }
  return events;
}

void main() {
  group('AdaptiveEnergyVad', () {
    test('quiet room detects soft child speech and ends after silence', () {
      final vad = AdaptiveEnergyVad();
      // 160ms quiet calibration (~0.004)
      expect(
        feedFrames(vad, 0.004, durationMs: 160),
        everyElement(AdaptiveVadEvent.none),
      );
      expect(vad.noiseFloorRms, closeTo(0.004, 0.001));
      // Soft child speech (~0.024 > minOnsetRms 0.018)
      final startEvents = feedFrames(vad, 0.024, durationMs: 100);
      expect(startEvents, contains(AdaptiveVadEvent.speechStarted));
      expect(vad.speechStarted, isTrue);
      // Continue speaking softly (~0.016)
      expect(
        feedFrames(vad, 0.016, durationMs: 400),
        everyElement(AdaptiveVadEvent.none),
      );
      // Silence 900ms triggers speechEnded
      final endEvents = feedFrames(vad, 0.004, durationMs: 900);
      expect(endEvents.last, AdaptiveVadEvent.speechEnded);
    });

    test('noisy room raises threshold to ignore AC hum and detects speech', () {
      final vad = AdaptiveEnergyVad();
      // AC hum ~0.020 during calibration
      expect(
        feedFrames(vad, 0.020, durationMs: 200),
        everyElement(AdaptiveVadEvent.none),
      );
      expect(vad.noiseFloorRms, closeTo(0.020, 0.001));
      expect(vad.onsetThreshold, greaterThan(0.04));
      // Slightly louder hum (0.032) must NOT trigger speech
      expect(
        feedFrames(vad, 0.032, durationMs: 300),
        everyElement(AdaptiveVadEvent.none),
      );
      expect(vad.speechStarted, isFalse);
      // Real speech (0.080) triggers start
      final startEvents = feedFrames(vad, 0.080, durationMs: 100);
      expect(startEvents, contains(AdaptiveVadEvent.speechStarted));
      // Returns to hum (0.020 < continueThreshold) -> ends after 900ms
      final endEvents = feedFrames(vad, 0.020, durationMs: 920);
      expect(endEvents.last, AdaptiveVadEvent.speechEnded);
    });

    test('immediate speech at t=0ms does not pollute noise floor', () {
      final vad = AdaptiveEnergyVad();
      final events = feedFrames(vad, 0.090, durationMs: 100);
      expect(events, contains(AdaptiveVadEvent.speechStarted));
      expect(vad.noiseFloorRms, closeTo(vad.initialNoiseFloor, 0.001));
    });

    test('delayed speech after 6s still triggers normally', () {
      final vad = AdaptiveEnergyVad();
      expect(
        feedFrames(vad, 0.006, durationMs: 6000),
        everyElement(AdaptiveVadEvent.none),
      );
      expect(vad.speechStarted, isFalse);
      final events = feedFrames(vad, 0.035, durationMs: 100);
      expect(events, contains(AdaptiveVadEvent.speechStarted));
    });

    test('short intra-word pause does not prematurely cut off speech', () {
      final vad = AdaptiveEnergyVad();
      feedFrames(vad, 0.005, durationMs: 160);
      expect(
        feedFrames(vad, 0.050, durationMs: 220),
        contains(AdaptiveVadEvent.speechStarted),
      );
      // 400ms pause inside a word / phrase
      expect(
        feedFrames(vad, 0.005, durationMs: 400),
        everyElement(AdaptiveVadEvent.none),
      );
      // Continue speaking resets silence counter
      expect(
        feedFrames(vad, 0.050, durationMs: 200),
        everyElement(AdaptiveVadEvent.none),
      );
      // Another 500ms silence still below 900ms
      expect(
        feedFrames(vad, 0.005, durationMs: 500),
        everyElement(AdaptiveVadEvent.none),
      );
      // Final 400ms completes the 900ms silence threshold
      expect(
        feedFrames(vad, 0.005, durationMs: 400),
        contains(AdaptiveVadEvent.speechEnded),
      );
    });

    test('20ms transient tap noise is filtered out', () {
      final vad = AdaptiveEnergyVad();
      feedFrames(vad, 0.005, durationMs: 160);
      expect(
        vad.processFrame(rms: 0.25, frameMs: 20),
        AdaptiveVadEvent.none,
      );
      expect(
        vad.processFrame(rms: 0.005, frameMs: 20),
        AdaptiveVadEvent.none,
      );
      expect(vad.speechStarted, isFalse);
    });

    test('pure silence never triggers speechStarted', () {
      final vad = AdaptiveEnergyVad();
      expect(
        feedFrames(vad, 0.004, durationMs: 8000),
        everyElement(AdaptiveVadEvent.none),
      );
      expect(vad.speechStarted, isFalse);
    });
  });
}
