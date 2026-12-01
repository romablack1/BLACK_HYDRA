import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/services/host_server.dart';
import 'package:black_hydra/services/remote_control_client.dart';

class _HydraRealHttpTestBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _HydraRealHttpTestBinding();

  group('BLACK HYDRA streaming client integration', () {
    late Directory drop;
    late Directory sourceDirectory;
    late Directory destinationDirectory;
    late HydraHostServer host;
    late HydraRemoteClient client;

    setUp(() async {
      drop = await Directory.systemTemp.createTemp('black-hydra-client-host-');
      sourceDirectory = await Directory.systemTemp.createTemp(
        'black-hydra-client-source-',
      );
      destinationDirectory = await Directory.systemTemp.createTemp(
        'black-hydra-client-destination-',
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
        if (await directory.exists()) await directory.delete(recursive: true);
      }
    });

    test('streams an upload from disk and downloads it with a resumable destination', () async {
      final source = File(
        '${sourceDirectory.path}${Platform.pathSeparator}payload.bin',
      );
      final bytes = List<int>.generate(256 * 1024 + 17, (index) => index % 251);
      await source.writeAsBytes(bytes, flush: true);

      var lastUploadProgress = 0;
      await client.uploadFile(
        source,
        onProgress: (progress) =>
            lastUploadProgress = progress.transferredBytes,
      );
      expect(lastUploadProgress, bytes.length);

      final files = await client.listFiles();
      expect(files.map((item) => item['name']), contains('payload.bin'));

      final downloaded = await client.downloadFile(
        'payload.bin',
        destinationDirectory,
        expectedSize: bytes.length,
      );
      expect(await downloaded.length(), bytes.length);
      expect(await downloaded.readAsBytes(), bytes);
      expect(await File('${downloaded.path}.part').exists(), isFalse);
    });

    test('resumes a local partial download with Range and finalizes an unknown-size complete part', () async {
      final source = File(
        '${drop.path}${Platform.pathSeparator}range-payload.bin',
      );
      final bytes = List<int>.generate(4096, (index) => (index * 7) % 253);
      await source.writeAsBytes(bytes, flush: true);

      final partial = File(
        '${destinationDirectory.path}${Platform.pathSeparator}.range-payload.bin.part',
      );
      await partial.writeAsBytes(bytes.sublist(0, 1700), flush: true);
      final resumed = await client.downloadFile(
        'range-payload.bin',
        destinationDirectory,
      );
      expect(await resumed.readAsBytes(), bytes);

      final source2 = File(
        '${drop.path}${Platform.pathSeparator}complete-part.bin',
      );
      final bytes2 = List<int>.generate(777, (index) => index % 251);
      await source2.writeAsBytes(bytes2, flush: true);
      final completePartial = File(
        '${destinationDirectory.path}${Platform.pathSeparator}.complete-part.bin.part',
      );
      await completePartial.writeAsBytes(bytes2, flush: true);
      final finalized = await client.downloadFile(
        'complete-part.bin',
        destinationDirectory,
      );
      expect(await finalized.readAsBytes(), bytes2);
    });

    test('rejects invalid names before opening a local destination', () async {
      await expectLater(
        client.downloadFile('../escape.bin', destinationDirectory),
        throwsArgumentError,
      );
    });
  });
}
