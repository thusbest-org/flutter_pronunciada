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

/// 单词发音采集与轻量 VAD 抽象接口（测试可注入 fake）。
abstract class PronunciationRecorder {
  Future<bool> requestPermission();

  Future<PronunciationRecording> recordWord({
    Duration speechStartTimeout = const Duration(seconds: 4),
    Duration endSilenceDuration = const Duration(milliseconds: 850),
    Duration maxDuration = const Duration(seconds: 5),
    void Function(double amplitude)? onAmplitude,
    VoidCallback? onSpeechDetected,
  });

  /// 提前结束当前录音并立即返回已录制的音频。
  Future<void> finishEarly();

  /// 取消当前录音（丢弃音频）。
  Future<void> cancel();

  Future<void> dispose();
}

/// 生产实现：复用 `record` 插件 16 kHz 单声道 PCM16 流式采集 + 轻量能量 VAD。
class RecordPronunciationRecorder implements PronunciationRecorder {
  RecordPronunciationRecorder({
    this.sampleRate = 16000,
    this.speechOnsetRms = 0.035,
    this.speechContinueRms = 0.022,
    this.onsetHoldMs = 100,
    this.trimPadMs = 150,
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
    Duration speechStartTimeout = const Duration(seconds: 4),
    Duration endSilenceDuration = const Duration(milliseconds: 850),
    Duration maxDuration = const Duration(seconds: 5),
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
    var carry = -1;
    var speechStarted = false;
    var firstSpeechSample = 0;
    var lastSpeechSample = 0;
    var consecutiveOnsetMs = 0;
    var consecutiveSilenceMs = 0;
    var finished = false;
    StreamSubscription<Uint8List>? sub;
    Timer? maxTimer;
    Timer? startTimer;

    Future<void> finish({required bool cancelled}) async {
      if (finished) return;
      finished = true;
      maxTimer?.cancel();
      startTimer?.cancel();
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

      startTimer = Timer(speechStartTimeout, () {
        if (!speechStarted) {
          unawaited(finish(cancelled: false));
        }
      });
      maxTimer = Timer(maxDuration, () {
        unawaited(finish(cancelled: false));
      });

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
          final chunkMs = (chunkCount * 1000) / sampleRate;
          onAmplitude?.call((rms / 0.25).clamp(0.0, 1.0));

          if (!speechStarted) {
            if (rms >= speechOnsetRms) {
              if (consecutiveOnsetMs == 0) firstSpeechSample = chunkStart;
              consecutiveOnsetMs += chunkMs.round();
              lastSpeechSample = samples.length;
              if (consecutiveOnsetMs >= onsetHoldMs) {
                speechStarted = true;
                startTimer?.cancel();
                consecutiveSilenceMs = 0;
                onSpeechDetected?.call();
              }
            } else {
              consecutiveOnsetMs = 0;
            }
          } else {
            if (rms >= speechContinueRms) {
              consecutiveSilenceMs = 0;
              lastSpeechSample = samples.length;
            } else {
              consecutiveSilenceMs += chunkMs.round();
              if (consecutiveSilenceMs >= endSilenceDuration.inMilliseconds) {
                unawaited(finish(cancelled: false));
              }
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
