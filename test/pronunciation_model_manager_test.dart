import 'dart:io';

import 'package:flutter_pronunciada/flutter_pronunciada.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('downloads, aggregates progress, manifests, and clears', () async {
    final tmpDir = await Directory.systemTemp.createTemp('pron_mgr_');
    addTearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    var cleared = 0;
    final progress = <double>[];
    final manager = PronunciationModelManager(
      modelDir: tmpDir,
      assets: const [
        PronunciationModelAssetSpec(
          fileName: 'a.bin',
          label: 'Model A',
          estimatedBytes: 100,
        ),
        PronunciationModelAssetSpec(
          fileName: 'b.bin',
          label: 'Model B',
          estimatedBytes: 100,
        ),
      ],
      downloader: ({
        required spec,
        required target,
        required onProgress,
        required onResolvedSize,
      }) async {
        onResolvedSize(100);
        onProgress(50, 100);
        await target.writeAsBytes(List<int>.filled(100, 1));
        onProgress(100, 100);
        return target;
      },
      onCleared: () => cleared++,
    );
    manager.addListener(() => progress.add(manager.progress));

    await manager.refreshStatus();
    expect(manager.status, PronunciationModelStatus.notDownloaded);

    expect(await manager.download(), isTrue);
    expect(manager.isReady, isTrue);
    expect(manager.localBytes, 200);
    expect(await manager.manifestFile.exists(), isTrue);
    expect(progress.any((p) => p > 0 && p < 1), isTrue);

    await manager.clear();
    expect(cleared, 1);
    expect(manager.status, PronunciationModelStatus.notDownloaded);
  });

  test('transitions to error and recovers on retry', () async {
    final tmpDir = await Directory.systemTemp.createTemp('pron_mgr_err_');
    addTearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    var fail = true;
    final manager = PronunciationModelManager(
      modelDir: tmpDir,
      assets: const [
        PronunciationModelAssetSpec(
          fileName: 'a.bin',
          label: 'Model A',
          estimatedBytes: 64,
        ),
      ],
      downloader: ({
        required spec,
        required target,
        required onProgress,
        required onResolvedSize,
      }) async {
        if (fail) throw const SocketException('offline');
        await target.writeAsBytes(List<int>.filled(64, 7));
        onProgress(64, 64);
        return target;
      },
    );

    expect(await manager.download(), isFalse);
    expect(manager.status, PronunciationModelStatus.error);
    fail = false;
    expect(await manager.download(), isTrue);
    expect(manager.isReady, isTrue);
  });
}
