import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/services/remote_control_client.dart';

void main() {
  group('HydraRemoteClient public contract', () {
    test('transfer fraction is zero for unknown or zero total size', () {
      const unknown = HydraFileTransferProgress(
        direction: 'download',
        fileName: 'unknown.bin',
        transferredBytes: 120,
        totalBytes: -1,
        bytesPerSecond: 100,
        status: 'Receiving',
      );
      const empty = HydraFileTransferProgress(
        direction: 'download',
        fileName: 'empty.bin',
        transferredBytes: 0,
        totalBytes: 0,
        bytesPerSecond: 0,
        status: 'Complete',
      );
      expect(unknown.fraction, 0);
      expect(empty.fraction, 0);
    });

    test('transfer fraction is accurate and clamped to the valid range', () {
      const halfway = HydraFileTransferProgress(
        direction: 'upload',
        fileName: 'payload.bin',
        transferredBytes: 50,
        totalBytes: 100,
        bytesPerSecond: 10,
        status: 'Uploading',
      );
      const beyondEnd = HydraFileTransferProgress(
        direction: 'upload',
        fileName: 'payload.bin',
        transferredBytes: 150,
        totalBytes: 100,
        bytesPerSecond: 10,
        status: 'Uploading',
      );
      expect(halfway.fraction, 0.5);
      expect(beyondEnd.fraction, 1);
    });

    test(
      'request and send fail clearly when there is no WebSocket session',
      () async {
        final client = HydraRemoteClient();
        addTearDown(client.dispose);
        await expectLater(client.request({'type': 'ping'}), throwsStateError);
        await expectLater(client.send({'type': 'ping'}), throwsStateError);
        expect(client.isConnected, isFalse);
      },
    );

    test(
      'connect rejects non-HTTP schemes before making a network request',
      () async {
        final client = HydraRemoteClient();
        addTearDown(client.dispose);
        await expectLater(
          client.connect(serverUrl: 'ftp://127.0.0.1:8088', token: 'a' * 64),
          throwsFormatException,
        );
      },
    );

    test('connect rejects a token shorter than 32 characters', () async {
      final client = HydraRemoteClient();
      addTearDown(client.dispose);
      await expectLater(
        client.connect(
          serverUrl: 'http://127.0.0.1:8088',
          token: 'short-token',
        ),
        throwsFormatException,
      );
    });

    test('file transfer methods reject use before connect', () async {
      final client = HydraRemoteClient();
      final directory = await Directory.systemTemp.createTemp(
        'black-hydra-client-contract-',
      );
      addTearDown(() async {
        await client.dispose();
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      });

      final source = File(
        '${directory.path}${Platform.pathSeparator}source.bin',
      );
      await source.writeAsBytes([1, 2, 3]);
      await expectLater(client.uploadFile(source), throwsStateError);
      await expectLater(
        client.downloadFile('remote.bin', directory),
        throwsStateError,
      );
    });

    test('disposed client cannot be reconnected', () async {
      final client = HydraRemoteClient();
      await client.dispose();
      await client.dispose();
      await expectLater(
        client.connect(serverUrl: 'http://127.0.0.1:8088', token: 'a' * 64),
        throwsStateError,
      );
    });

    test('cancellation exception has a user-readable message', () {
      expect(const HydraTransferCancelled().toString(), contains('отменена'));
    });
  });
}
