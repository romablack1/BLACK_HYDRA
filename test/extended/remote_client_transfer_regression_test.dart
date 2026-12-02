import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/services/host_server.dart';
import 'package:black_hydra/services/remote_control_client.dart';

class _HydraRealTransferRegressionBinding
    extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _HydraRealTransferRegressionBinding();

  group('BLACK HYDRA client/server transfer regressions', () {
    late Directory drop;
    late Directory sourceDirectory;
    late Directory destinationDirectory;
    late HydraHostServer host;
    late HydraRemoteClient client;

    setUp(() async {
      drop = await Directory.systemTemp.createTemp(
        'black-hydra-transfer-host-',
      );
      sourceDirectory = await Directory.systemTemp.createTemp(
        'black-hydra-transfer-source-',
      );
      destinationDirectory = await Directory.systemTemp.createTemp(
        'black-hydra-transfer-destination-',
      );
      host = HydraHostServer(dropDirectory: drop);
      await host.start(port: 0, allowLan: false);
      client = HydraRemoteClient();
      await client.connect(
        serverUrl: 'http://127.0.0.1:${host.port}',
        token: host.token!,
      );
    });

    tearDown(() async {
      await client.dispose();
      await host.stop();
      host.dispose();
      for (final directory in [drop, sourceDirectory, destinationDirectory]) {
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      }
    });

    test(
      'uploads and downloads a zero-byte file without a phantom payload',
      () async {
        final source = File(
          '${sourceDirectory.path}${Platform.pathSeparator}empty.bin',
        );
        await source.writeAsBytes([], flush: true);

        final progress = <HydraFileTransferProgress>[];
        await client.uploadFile(source, onProgress: progress.add);

        final hostFile = File('${drop.path}${Platform.pathSeparator}empty.bin');
        expect(await hostFile.exists(), isTrue);
        expect(await hostFile.length(), 0);

        final downloaded = await client.downloadFile(
          'empty.bin',
          destinationDirectory,
          expectedSize: 0,
        );
        expect(await downloaded.exists(), isTrue);
        expect(await downloaded.length(), 0);
        expect(progress, isNotEmpty);
        expect(progress.last.direction, 'upload');
        expect(progress.last.transferredBytes, 0);
      },
    );

    test(
      'reports monotonic upload progress and final acknowledged byte count',
      () async {
        final source = File(
          '${sourceDirectory.path}${Platform.pathSeparator}progress.bin',
        );
        final bytes = List<int>.generate(
          512 * 1024 + 19,
          (index) => index % 251,
        );
        await source.writeAsBytes(bytes, flush: true);

        final progress = <HydraFileTransferProgress>[];
        await client.uploadFile(source, onProgress: progress.add);

        expect(progress, isNotEmpty);
        for (var index = 1; index < progress.length; index++) {
          expect(
            progress[index].transferredBytes,
            greaterThanOrEqualTo(progress[index - 1].transferredBytes),
          );
        }
        expect(progress.last.transferredBytes, bytes.length);
        expect(progress.last.totalBytes, bytes.length);
        expect(progress.last.fraction, 1);
        expect(
          await File('${drop.path}${Platform.pathSeparator}progress.bin')
              .readAsBytes(),
          bytes,
        );
      },
    );

    test('does not overwrite an existing local download destination', () async {
      final remote = File('${drop.path}${Platform.pathSeparator}same-name.bin');
      await remote.writeAsBytes([1, 2, 3, 4], flush: true);

      final local = File(
        '${destinationDirectory.path}${Platform.pathSeparator}same-name.bin',
      );
      await local.writeAsBytes([9, 9], flush: true);

      await expectLater(
        client.downloadFile('same-name.bin', destinationDirectory),
        throwsA(isA<FileSystemException>()),
      );
      expect(await local.readAsBytes(), [9, 9]);
    });

    test('rejects unsafe upload names before contacting the host', () async {
      final source = File(
        '${sourceDirectory.path}${Platform.pathSeparator}valid-local-file.bin',
      );
      await source.writeAsBytes([1, 2, 3], flush: true);

      await expectLater(
        client.uploadFile(source, fileName: '../escape.bin'),
        throwsArgumentError,
      );
      expect(
        await File('${drop.path}${Platform.pathSeparator}escape.bin').exists(),
        isFalse,
      );
    });
  });
}
