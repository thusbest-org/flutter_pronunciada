import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

/// 英语端侧发音评分模型状态。
enum PronunciationModelStatus { notDownloaded, downloading, ready, error }

/// 单个待下载模型资源描述。
class PronunciationModelAssetSpec {
  const PronunciationModelAssetSpec({
    required this.fileName,
    required this.label,
    required this.estimatedBytes,
    this.assetKey,
    this.downloadUrl,
    this.fallbackPath,
    this.sha256,
  });

  final String fileName;
  final String label;
  final int estimatedBytes;

  /// 可选资源键（供宿主自定义 downloader 对接后端资源接口）。
  final String? assetKey;

  /// 可选直链（未注入自定义 downloader 时使用内置 Dio 下载）。
  final String? downloadUrl;

  /// 可选回退路径（供宿主自定义 downloader 使用）。
  final String? fallbackPath;

  /// 可选 SHA-256 校验值（使用内置 Dio 下载时自动核验）。
  final String? sha256;
}

/// 外部可注入的模型下载器（测试或对接私有 CDN/接口）。
typedef PronunciationAssetDownloader = Future<File> Function({
  required PronunciationModelAssetSpec spec,
  required File target,
  required void Function(int received, int total) onProgress,
  required void Function(int? expectedSize) onResolvedSize,
});

/// Pronunciada 端侧评分模型本地管理器。
class PronunciationModelManager extends ChangeNotifier {
  PronunciationModelManager({
    Directory? modelDir,
    Directory Function()? modelDirProvider,
    List<PronunciationModelAssetSpec>? assets,
    PronunciationAssetDownloader? downloader,
    Dio? dio,
    this.onCleared,
  }) : assert(
         modelDir != null || modelDirProvider != null,
         'Either modelDir or modelDirProvider must be provided',
       ),
       _modelDir = modelDir,
       _modelDirProvider = modelDirProvider,
       assets = assets ?? defaultEnglishAssets,
       _downloader = downloader,
       _dio = dio;

  static const List<PronunciationModelAssetSpec> defaultEnglishAssets = [
    PronunciationModelAssetSpec(
      fileName: 'pronunciada.onnx',
      assetKey: 'models/pronunciada/pronunciada.onnx',
      fallbackPath: '/data/models/pronunciada/pronunciada.onnx',
      label: '声学模型',
      estimatedBytes: 30807363,
    ),
    PronunciationModelAssetSpec(
      fileName: 'pronunciada-en.bin',
      assetKey: 'models/pronunciada/pronunciada-en.bin',
      fallbackPath: '/data/models/pronunciada/pronunciada-en.bin',
      label: '英语校准包',
      estimatedBytes: 14218520,
    ),
    PronunciationModelAssetSpec(
      fileName: 'pronunciada-en-lexicon.json.gz',
      assetKey: 'models/pronunciada/pronunciada-en-lexicon.json.gz',
      fallbackPath: '/data/models/pronunciada/pronunciada-en-lexicon.json.gz',
      label: '英语音素词典',
      estimatedBytes: 1271980,
    ),
  ];

  final Directory? _modelDir;
  final Directory Function()? _modelDirProvider;
  final List<PronunciationModelAssetSpec> assets;
  final PronunciationAssetDownloader? _downloader;
  final Dio? _dio;

  /// 模型被清理时的回调（宿主用来卸载已加载的 FFI Scorer，释放内存）。
  VoidCallback? onCleared;

  PronunciationModelStatus _status = PronunciationModelStatus.notDownloaded;
  int _receivedBytes = 0;
  int _totalBytes = 0;
  int _localBytes = 0;
  String _currentStepLabel = '';
  String? _errorMessage;
  Future<void>? _refreshing;
  Future<bool>? _inflight;
  bool _disposed = false;

  PronunciationModelStatus get status => _status;
  bool get isReady => _status == PronunciationModelStatus.ready;
  bool get isDownloading => _status == PronunciationModelStatus.downloading;
  int get receivedBytes => _receivedBytes;
  int get totalBytes => _totalBytes;
  int get localBytes => _localBytes;
  String get currentStepLabel => _currentStepLabel;
  String? get errorMessage => _errorMessage;

  double get progress {
    if (_status == PronunciationModelStatus.ready) return 1.0;
    if (_totalBytes <= 0) return 0.0;
    return (_receivedBytes / _totalBytes).clamp(0.0, 1.0);
  }

  int get estimatedTotalBytes =>
      assets.fold<int>(0, (sum, a) => sum + a.estimatedBytes);

  Directory get modelDir => _modelDir ?? _modelDirProvider!();

  File fileFor(String fileName) => File('${modelDir.path}/$fileName');

  File get acousticModelFile => fileFor('pronunciada.onnx');
  File get enBundleFile => fileFor('pronunciada-en.bin');
  File get enLexiconFile => fileFor('pronunciada-en-lexicon.json.gz');
  File get manifestFile => fileFor('manifest.json');

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 检查本地文件完整性并更新状态（并发调用自动合并）。
  Future<void> refreshStatus() {
    if (_status == PronunciationModelStatus.downloading) return Future.value();
    final running = _refreshing;
    if (running != null) return running;
    final future = _doRefreshStatus();
    _refreshing = future;
    future.whenComplete(() {
      if (identical(_refreshing, future)) _refreshing = null;
    });
    return future;
  }

  Future<void> _doRefreshStatus() async {
    if (_status == PronunciationModelStatus.downloading) return;
    try {
      final dir = modelDir;
      if (!await dir.exists()) {
        _localBytes = 0;
        _status = PronunciationModelStatus.notDownloaded;
        _notify();
        return;
      }
      var allPresent = true;
      var bytes = 0;
      for (final spec in assets) {
        final f = fileFor(spec.fileName);
        if (!await f.exists()) {
          allPresent = false;
          continue;
        }
        final len = await f.length();
        if (len <= 0) {
          allPresent = false;
          continue;
        }
        bytes += len;
      }
      _localBytes = bytes;
      _status = allPresent
          ? PronunciationModelStatus.ready
          : PronunciationModelStatus.notDownloaded;
      if (allPresent) _errorMessage = null;
    } on StateError {
      _localBytes = 0;
      _status = PronunciationModelStatus.notDownloaded;
    } catch (e) {
      _status = PronunciationModelStatus.error;
      _errorMessage = '读取模型状态失败';
      debugPrint('pronunciation model refreshStatus failed: $e');
    }
    _notify();
  }

  /// 下载全部模型文件（并发调用自动合并）。
  Future<bool> download({bool force = false}) {
    final running = _inflight;
    if (running != null) return running;
    if (!force && _status == PronunciationModelStatus.ready) {
      return Future.value(true);
    }
    final future = _doDownload(force: force);
    _inflight = future;
    future.whenComplete(() {
      if (identical(_inflight, future)) _inflight = null;
    });
    return future;
  }

  Future<bool> _doDownload({required bool force}) async {
    _status = PronunciationModelStatus.downloading;
    _errorMessage = null;
    _receivedBytes = 0;
    final totals = <String, int>{
      for (final a in assets) a.fileName: a.estimatedBytes,
    };
    final doneByAsset = <String, int>{for (final a in assets) a.fileName: 0};
    _totalBytes = totals.values.fold<int>(0, (s, v) => s + v);
    _currentStepLabel = '准备下载…';
    _notify();

    void updateAggregate() {
      _totalBytes = totals.values.fold<int>(0, (s, v) => s + v);
      _receivedBytes = doneByAsset.values.fold<int>(0, (s, v) => s + v);
      _notify();
    }

    try {
      await modelDir.create(recursive: true);
      final sizes = <String, int>{};

      for (final (i, spec) in assets.indexed) {
        final target = fileFor(spec.fileName);
        if (!force && await target.exists()) {
          final existingLen = await target.length();
          if (existingLen > 0) {
            totals[spec.fileName] = existingLen;
            doneByAsset[spec.fileName] = existingLen;
            sizes[spec.fileName] = existingLen;
            updateAggregate();
            continue;
          }
        }
        _currentStepLabel = '正在下载${spec.label} (${i + 1}/${assets.length})';
        _notify();

        final downloader = _downloader;
        if (downloader != null) {
          await downloader(
            spec: spec,
            target: target,
            onProgress: (received, total) {
              if (total > 0) totals[spec.fileName] = total;
              doneByAsset[spec.fileName] = received;
              updateAggregate();
            },
            onResolvedSize: (expectedSize) {
              if (expectedSize != null && expectedSize > 0) {
                totals[spec.fileName] = expectedSize;
                updateAggregate();
              }
            },
          );
        } else {
          await _defaultDownload(
            spec: spec,
            target: target,
            onProgress: (received, total) {
              if (total > 0) totals[spec.fileName] = total;
              doneByAsset[spec.fileName] = received;
              updateAggregate();
            },
          );
        }
        final finalLen = await target.length();
        totals[spec.fileName] = finalLen;
        doneByAsset[spec.fileName] = finalLen;
        sizes[spec.fileName] = finalLen;
        updateAggregate();
      }

      final manifest = {
        'lang': 'en',
        'version': 1,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
        'sizes': sizes,
      };
      await manifestFile.writeAsString(jsonEncode(manifest));
      _localBytes = sizes.values.fold<int>(0, (s, v) => s + v);
      _receivedBytes = _totalBytes;
      _currentStepLabel = '已就绪';
      _status = PronunciationModelStatus.ready;
      _errorMessage = null;
      _notify();
      return true;
    } catch (e) {
      debugPrint('pronunciation model download failed: $e');
      _status = PronunciationModelStatus.error;
      _currentStepLabel = '下载失败';
      _errorMessage = '下载失败，请检查网络后重试';
      _notify();
      return false;
    }
  }

  Future<File> _defaultDownload({
    required PronunciationModelAssetSpec spec,
    required File target,
    required void Function(int received, int total) onProgress,
  }) async {
    final url = spec.downloadUrl?.trim();
    if (url == null || url.isEmpty) {
      throw StateError(
        'Missing downloadUrl for ${spec.fileName}; provide a custom downloader or downloadUrl.',
      );
    }
    final tmp = File('${target.path}.part');
    await target.parent.create(recursive: true);
    if (await tmp.exists()) {
      try {
        await tmp.delete();
      } catch (_) {}
    }
    final client =
        _dio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(minutes: 10),
            followRedirects: true,
          ),
        );
    try {
      await client.download(
        url,
        tmp.path,
        deleteOnError: true,
        onReceiveProgress: onProgress,
      );
      final expectedSha = spec.sha256?.trim().toLowerCase();
      if (expectedSha != null && expectedSha.length == 64) {
        final digest = await sha256.bind(tmp.openRead()).first;
        if (digest.toString().toLowerCase() != expectedSha) {
          throw StateError('sha256 mismatch for ${spec.fileName}');
        }
      }
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      return target;
    } catch (_) {
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// 清理本地模型文件并通知卸载内存中的推理引擎。
  Future<void> clear() async {
    if (_status == PronunciationModelStatus.downloading) return;
    try {
      onCleared?.call();
      if (await modelDir.exists()) {
        await modelDir.delete(recursive: true);
      }
    } catch (e) {
      debugPrint('pronunciation model clear failed: $e');
    }
    _localBytes = 0;
    _receivedBytes = 0;
    _totalBytes = 0;
    _currentStepLabel = '';
    _errorMessage = null;
    _status = PronunciationModelStatus.notDownloaded;
    _notify();
  }

  String get formattedLocalSize {
    if (_localBytes <= 0) return '0 MB';
    final mb = _localBytes / (1024 * 1024);
    return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  }

  String get formattedEstimatedSize {
    final mb = estimatedTotalBytes / (1024 * 1024);
    return '约 ${mb.round()} MB';
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
