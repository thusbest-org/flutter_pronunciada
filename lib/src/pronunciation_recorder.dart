import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

/// 单次单词发音录音结果（16 kHz 单声道 float32 PCM，值域 [-1, 1]）。
class PronunciationRecording {
  const PronunciationRecording({
    required this.samples,
    this.sampleRate = 16000,
    required this.hadSpeech,
    required this.duration,
  });

  final Float32List samples;
  final int sampleRate;
  final bool hadSpeech;
  final Duration duration;
}

/// 自适应能量 VAD 单帧事件。
enum AdaptiveVadEvent { none, speechStarted, speechEnded }

/// 自适应环境底噪能量 VAD（纯 Dart，无平台依赖，可独立单测）。
///
/// 相比固定 RMS 阈值：
/// - 起说前前 [calibrationMs] 对低能量环境帧校准底噪，高能量抢先开口不污染底噪；
/// - 校准后以非对称 EMA 缓慢跟踪环境底噪（下降快、上升慢）；
/// - 起说需连续达标 [onsetHoldMs] 以过滤瞬态敲击；
/// - 停说需在至少说满 [minSpeechMs] 且静音达 [endSilenceMs] 后触发。
class AdaptiveEnergyVad {
  AdaptiveEnergyVad({
    this.minOnsetRms = 0.018,
    this.minContinueRms = 0.011,
    this.onsetMultiplier = 2.2,
    this.onsetMargin = 0.014,
    this.continueMultiplier = 1.5,
    this.continueMargin = 0.007,
    this.minNoiseFloor = 0.003,
    this.maxNoiseFloor = 0.055,
    this.initialNoiseFloor = 0.008,
    this.calibrationMs = 150,
    this.calibrationSkipRms = 0.045,
    this.onsetHoldMs = 80,
    this.minSpeechMs = 180,
    this.endSilenceMs = 900,
  }) : _noiseFloorRms = initialNoiseFloor.clamp(minNoiseFloor, maxNoiseFloor);

  final double minOnsetRms;
  final double minContinueRms;
  final double onsetMultiplier;
  final double onsetMargin;
  final double continueMultiplier;
  final double continueMargin;
  final double minNoiseFloor;
  final double maxNoiseFloor;
  final double initialNoiseFloor;
  final int calibrationMs;
  final double calibrationSkipRms;
  final int onsetHoldMs;
  final int minSpeechMs;
  final int endSilenceMs;

  double _noiseFloorRms;
  int _calibrationElapsedMs = 0;
  double _calibrationWeightedSum = 0.0;
  int _calibrationWeightMs = 0;
  bool _calibrated = false;

  bool _speechStarted = false;
  bool _lastFrameWasVoice = false;
  int _consecutiveOnsetMs = 0;
  int _speechElapsedMs = 0;
  int _consecutiveSilenceMs = 0;

  bool get speechStarted => _speechStarted;
  double get noiseFloorRms => _noiseFloorRms;
  bool get lastFrameWasVoice => _lastFrameWasVoice;

  double get onsetThreshold => math.max(
    minOnsetRms,
    math.max(_noiseFloorRms * onsetMultiplier, _noiseFloorRms + onsetMargin),
  );

  double get continueThreshold => math.max(
    minContinueRms,
    math.max(
      _noiseFloorRms * continueMultiplier,
      _noiseFloorRms + continueMargin,
    ),
  );

  AdaptiveVadEvent processFrame({required double rms, required int frameMs}) {
    final dt = math.max(0, frameMs);
    if (!_speechStarted) {
      final thresholdBeforeUpdate = onsetThreshold;
      if (!_calibrated) {
        _calibrationElapsedMs += dt;
        if (rms < calibrationSkipRms) {
          _calibrationWeightedSum += rms * dt;
          _calibrationWeightMs += dt;
          if (_calibrationWeightMs > 0) {
            _noiseFloorRms = (_calibrationWeightedSum / _calibrationWeightMs)
                .clamp(minNoiseFloor, maxNoiseFloor);
          }
        }
        if (_calibrationElapsedMs >= calibrationMs) {
          _calibrated = true;
        }
      } else if (rms < thresholdBeforeUpdate) {
        final alpha = rms < _noiseFloorRms ? 0.15 : 0.05;
        _noiseFloorRms = (_noiseFloorRms * (1 - alpha) + rms * alpha).clamp(
          minNoiseFloor,
          maxNoiseFloor,
        );
      }

      if (rms >= onsetThreshold) {
        _lastFrameWasVoice = true;
        _consecutiveOnsetMs += dt;
        if (_consecutiveOnsetMs >= onsetHoldMs) {
          _speechStarted = true;
          _speechElapsedMs = _consecutiveOnsetMs;
          _consecutiveSilenceMs = 0;
          return AdaptiveVadEvent.speechStarted;
        }
      } else {
        _lastFrameWasVoice = false;
        _consecutiveOnsetMs = 0;
      }
      return AdaptiveVadEvent.none;
    }

    _speechElapsedMs += dt;
    if (rms >= continueThreshold) {
      _lastFrameWasVoice = true;
      _consecutiveSilenceMs = 0;
    } else {
      _lastFrameWasVoice = false;
      _consecutiveSilenceMs += dt;
      if (_speechElapsedMs >= minSpeechMs &&
          _consecutiveSilenceMs >= endSilenceMs) {
        return AdaptiveVadEvent.speechEnded;
      }
    }
    return AdaptiveVadEvent.none;
  }
}

/// 单词发音采集与轻量 VAD 抽象接口（测试可注入 fake）。
abstract class PronunciationRecorder {
  Future<bool> requestPermission();

  Future<PronunciationRecording> recordWord({
    Duration? speechStartTimeout = const Duration(seconds: 5),
    Duration endSilenceDuration = const Duration(milliseconds: 900),
    Duration maxSpeechDuration = const Duration(seconds: 5),
    Duration maxDuration = const Duration(seconds: 14),
    void Function(double amplitude)? onAmplitude,
    VoidCallback? onSpeechDetected,
  });

  /// 提前结束当前录音并立即返回已录制的音频。
  Future<void> finishEarly();

  /// 取消当前录音（丢弃音频）。
  Future<void> cancel();

  Future<void> dispose();
}

/// 生产实现：复用 `record` 插件 16 kHz 单声道 PCM16 流式采集 + 自适应能量 VAD。
class RecordPronunciationRecorder implements PronunciationRecorder {
  RecordPronunciationRecorder({
    this.sampleRate = 16000,
    this.speechOnsetRms = 0.018,
    this.speechContinueRms = 0.011,
    this.onsetHoldMs = 80,
    this.trimPadMs = 220,
    RecordConfig? recordConfig,
  }) : _recordConfig = recordConfig ?? defaultRecordConfig;

  /// 默认 16 kHz 单声道 PCM16 录音配置，避免抢占宿主播放器音频焦点。
  static const RecordConfig defaultRecordConfig = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: 16000,
    numChannels: 1,
    autoGain: true,
    echoCancel: true,
    audioInterruption: AudioInterruptionMode.none,
    iosConfig: IosRecordConfig(
      categoryOptions: [
        IosAudioCategoryOption.defaultToSpeaker,
        IosAudioCategoryOption.allowBluetooth,
        IosAudioCategoryOption.allowBluetoothA2DP,
        IosAudioCategoryOption.mixWithOthers,
      ],
    ),
  );

  final int sampleRate;
  final double speechOnsetRms;
  final double speechContinueRms;
  final int onsetHoldMs;
  final int trimPadMs;
  final RecordConfig _recordConfig;

  final AudioRecorder _recorder = AudioRecorder();
  bool _disposed = false;
  int _sessionToken = 0;
  _ActiveCapture? _active;

  @override
  Future<bool> requestPermission() async {
    if (_disposed) return false;
    try {
      return await _recorder.hasPermission();
    } catch (e) {
      debugPrint('pronunciation mic permission failed: $e');
      return false;
    }
  }

  @override
  Future<PronunciationRecording> recordWord({
    Duration? speechStartTimeout = const Duration(seconds: 5),
    Duration endSilenceDuration = const Duration(milliseconds: 900),
    Duration maxSpeechDuration = const Duration(seconds: 5),
    Duration maxDuration = const Duration(seconds: 14),
    void Function(double amplitude)? onAmplitude,
    VoidCallback? onSpeechDetected,
  }) async {
    if (_disposed) {
      return PronunciationRecording(
        samples: Float32List(0),
        sampleRate: sampleRate,
        hadSpeech: false,
        duration: Duration.zero,
      );
    }
    await cancel();
    final token = ++_sessionToken;
    final completer = Completer<PronunciationRecording>();
    final samples = <int>[];
    final vad = AdaptiveEnergyVad(
      minOnsetRms: speechOnsetRms,
      minContinueRms: speechContinueRms,
      onsetHoldMs: onsetHoldMs,
      endSilenceMs: endSilenceDuration.inMilliseconds,
    );
    var carry = -1;
    var speechStarted = false;
    var firstSpeechSample = 0;
    var lastSpeechSample = 0;
    var trackingOnset = false;
    var finished = false;
    StreamSubscription<Uint8List>? sub;
    Timer? startTimer;
    Timer? speechMaxTimer;

    Future<void> finish({required bool cancelled}) async {
      if (finished) return;
      finished = true;
      startTimer?.cancel();
      speechMaxTimer?.cancel();
      final s = sub;
      sub = null;
      await s?.cancel();
      try {
        if (await _recorder.isRecording()) {
          await _recorder.stop();
        }
      } catch (_) {}
      if (identical(_active?.completer, completer)) {
        _active = null;
      }
      if (completer.isCompleted) return;
      if (cancelled || !speechStarted || samples.isEmpty) {
        completer.complete(
          PronunciationRecording(
            samples: Float32List(0),
            sampleRate: sampleRate,
            hadSpeech: false,
            duration: Duration(
              milliseconds: (samples.length * 1000) ~/ sampleRate,
            ),
          ),
        );
        return;
      }
      final padSamples = (sampleRate * trimPadMs) ~/ 1000;
      final startIdx = math.max(0, firstSpeechSample - padSamples);
      final endIdx = math.min(samples.length, lastSpeechSample + padSamples);
      final outLen = math.max(0, endIdx - startIdx);
      final floats = Float32List(outLen);
      for (var i = 0; i < outLen; i++) {
        floats[i] = samples[startIdx + i] / 32768.0;
      }
      completer.complete(
        PronunciationRecording(
          samples: floats,
          sampleRate: sampleRate,
          hadSpeech: true,
          duration: Duration(milliseconds: (outLen * 1000) ~/ sampleRate),
        ),
      );
    }

    _active = _ActiveCapture(completer: completer, finish: finish);

    try {
      final stream = await _recorder.startStream(_recordConfig);
      if (_disposed || token != _sessionToken || finished) {
        await finish(cancelled: true);
        return await completer.future;
      }

      // VAD 检测到真正开口前不启动说话时长计时，仅按需触发静音提醒间隔。
      if (speechStartTimeout != null) {
        startTimer = Timer(speechStartTimeout, () {
          if (!speechStarted) {
            unawaited(finish(cancelled: false));
          }
        });
      }

      sub = stream.listen(
        (bytes) {
          if (finished || _disposed || token != _sessionToken) return;
          var chunkSumSq = 0.0;
          var chunkCount = 0;
          final chunkStart = samples.length;
          for (var i = 0; i < bytes.length; i++) {
            if (carry < 0) {
              carry = bytes[i];
              continue;
            }
            final sample = (carry | (bytes[i] << 8)).toSigned(16);
            samples.add(sample);
            final norm = sample / 32768.0;
            chunkSumSq += norm * norm;
            chunkCount++;
            carry = -1;
          }
          if (chunkCount == 0) return;

          final rms = math.sqrt(chunkSumSq / chunkCount);
          final chunkMs = ((chunkCount * 1000) / sampleRate).round();
          onAmplitude?.call((rms / 0.25).clamp(0.0, 1.0));

          final event = vad.processFrame(rms: rms, frameMs: chunkMs);
          if (!speechStarted) {
            if (vad.lastFrameWasVoice) {
              if (!trackingOnset) {
                trackingOnset = true;
                firstSpeechSample = chunkStart;
              }
              lastSpeechSample = samples.length;
            } else {
              trackingOnset = false;
            }
            if (event == AdaptiveVadEvent.speechStarted) {
              speechStarted = true;
              startTimer?.cancel();
              speechMaxTimer?.cancel();
              final effectiveMaxSpeech = maxSpeechDuration <= maxDuration
                  ? maxSpeechDuration
                  : maxDuration;
              speechMaxTimer = Timer(effectiveMaxSpeech, () {
                unawaited(finish(cancelled: false));
              });
              onSpeechDetected?.call();
            }
          } else {
            if (vad.lastFrameWasVoice) {
              lastSpeechSample = samples.length;
            }
            if (event == AdaptiveVadEvent.speechEnded) {
              unawaited(finish(cancelled: false));
            }
          }
        },
        onError: (Object e) {
          debugPrint('pronunciation recorder stream error: $e');
          unawaited(finish(cancelled: true));
        },
        onDone: () {
          unawaited(finish(cancelled: false));
        },
      );
    } catch (e) {
      debugPrint('pronunciation recorder start failed: $e');
      await finish(cancelled: true);
    }

    return completer.future;
  }

  @override
  Future<void> finishEarly() async {
    final active = _active;
    if (active != null) {
      await active.finish(cancelled: false);
    }
  }

  @override
  Future<void> cancel() async {
    _sessionToken++;
    final active = _active;
    if (active != null) {
      await active.finish(cancelled: true);
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await cancel();
    try {
      await _recorder.dispose();
    } catch (_) {}
  }
}

class _ActiveCapture {
  const _ActiveCapture({required this.completer, required this.finish});

  final Completer<PronunciationRecording> completer;
  final Future<void> Function({required bool cancelled}) finish;
}
