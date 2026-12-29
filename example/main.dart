import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_pronunciada/flutter_pronunciada.dart';

/// Minimal example showing model management, target building, and scoring.
Future<void> main() async {
  final modelDir = Directory('${Directory.systemTemp.path}/pronunciada_models');
  final manager = PronunciationModelManager(
    modelDirProvider: () => modelDir,
    assets: const [
      PronunciationModelAssetSpec(
        fileName: 'pronunciada.onnx',
        label: 'Acoustic model',
        estimatedBytes: 30807363,
        downloadUrl: 'https://cdn.example.com/pronunciada.onnx',
      ),
      PronunciationModelAssetSpec(
        fileName: 'pronunciada-en.bin',
        label: 'English calibration bundle',
        estimatedBytes: 14218520,
        downloadUrl: 'https://cdn.example.com/pronunciada-en.bin',
      ),
      PronunciationModelAssetSpec(
        fileName: 'pronunciada-en-lexicon.json.gz',
        label: 'English phone lexicon',
        estimatedBytes: 1271980,
        downloadUrl: 'https://cdn.example.com/pronunciada-en-lexicon.json.gz',
      ),
    ],
  );

  await manager.download();

  final targetBuilder = EnglishTargetBuilder();
  await targetBuilder.ensureLoaded(manager.enLexiconFile);
  final targetJson = targetBuilder.buildTargetJson(
    'apple',
    phoneticUk: 'ˈæpəl',
    phoneticUs: 'ˈæpəl',
    accent: 'en-GB',
  );
  if (targetJson == null) return;

  final engine = FfiPronunciationEngine();
  final recorder = RecordPronunciationRecorder();
  final evaluator = PronunciationScorerEvaluator(
    recorder: recorder,
    engine: engine,
    modelPath: manager.acousticModelFile.path,
    bundlePath: manager.enBundleFile.path,
    targetJson: targetJson,
    strictness: 0.5,
  );

  final result = await evaluator.captureAndScore(
    onAmplitude: (_) {},
    onSpeechDetected: () {},
    onScoringStarted: () {},
  );
  debugPrint('Score: ${result.score}, passed(85): ${result.passed(85)}');

  await recorder.dispose();
  await engine.dispose();
}
