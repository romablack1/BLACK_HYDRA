import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/services/host_server.dart';

class _HydraRealTransferBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _HydraRealTransferBinding();

  group('BLACK HYDRA file-transfer API edge cases', () {
    late Directory drop;
    late HydraHostServer host;
    late HttpClient http;

    setUp(() async {
      drop = await Directory.systemTemp.createTemp(
        'black-hydra-transfer-edges-',
      );
      host = HydraHostServer(dropDirectory: drop);
      http = HttpClient();
      await host.start(port: 0, allowLan: false);
    });

    tearDown(() async {
      http.close(force: true);
      await host.stop();
      host.dispose();
      if (await drop.exists()) {
        await drop.delete(recursive: true);
      }
    });

    Uri endpoint(String path, [Map<String, String>? query]) => Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: host.port,
      path: path,
      queryParameters: query,
    );

    void authorize(HttpClientRequest request) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${host.token}',
      );
      request.persistentConnection = true;
    }

    Future<Map<String, dynamic>> readJson(HttpClientResponse response) async {
      return jsonDecode(await response.transform(utf8.decoder).join())
          as Map<String, dynamic>;
    }

    Future<HttpClientResponse> download(String name, {String? range}) async {
      final request = await http.getUrl(
        endpoint('/api/download', {'name': name}),
      );
      authorize(request);
      if (range != null) {
        request.headers.set(HttpHeaders.rangeHeader, range);
      }
      return request.close();
    }

    Future<HttpClientResponse> upload({
      required String name,
      required String uploadId,
      required int offset,
      required int total,
      required List<int> bytes,
    }) async {
      final request = await http.postUrl(
        endpoint('/api/upload', {
          'name': name,
          'uploadId': uploadId,
          'offset': '$offset',
          'total': '$total',
        }),
      );
      authorize(request);
      request.headers.contentLength = bytes.length;
      request.add(bytes);
      return request.close();
    }

    test(
      'invalid and hidden file names are rejected by the download endpoint',
      () async {
        final invalidNames = <String>[
          '.hidden',
          '..',
          '../escape.bin',
          'folder/file.bin',
          r'folder\file.bin',
          'file:stream',
          'file.part',
          List.filled(181, 'x').join(),
          'bad\u0000name',
        ];

        for (final name in invalidNames) {
          final response = await download(name);
          expect(
            response.statusCode,
            HttpStatus.badRequest,
            reason: 'The server must reject file name: ${jsonEncode(name)}',
          );
          await response.drain<void>();
        }
      },
    );

    test(
      'missing remote file returns JSON 404 without creating a file',
      () async {
        final response = await download('does-not-exist.bin');
        expect(response.statusCode, HttpStatus.notFound);
        final body = await readJson(response);
        expect(body['ok'], isFalse);
        expect(body['error'], 'File not found.');
        expect(
          await File('${drop.path}${Platform.pathSeparator}does-not-exist.bin')
              .exists(),
          isFalse,
        );
      },
    );

    test('malformed and out-of-range download ranges return 416', () async {
      final source = File(
        '${drop.path}${Platform.pathSeparator}range-edge.bin',
      );
      await source.writeAsBytes([10, 11, 12, 13, 14, 15], flush: true);

      final malformed = await download('range-edge.bin', range: 'bytes=abc-');
      expect(malformed.statusCode, HttpStatus.requestedRangeNotSatisfiable);
      expect(
        malformed.headers.value(HttpHeaders.contentRangeHeader),
        'bytes */6',
      );
      await malformed.drain<void>();

      final beyondEnd = await download('range-edge.bin', range: 'bytes=99-');
      expect(beyondEnd.statusCode, HttpStatus.requestedRangeNotSatisfiable);
      expect(
        beyondEnd.headers.value(HttpHeaders.contentRangeHeader),
        'bytes */6',
      );
      await beyondEnd.drain<void>();
    });

    test('DELETE upload endpoint also requires authentication', () async {
      final request = await http.deleteUrl(
        endpoint('/api/upload', {
          'name': 'partial.bin',
          'uploadId': 'abcdefghijklmnopqrstuvwxyz123456',
        }),
      );
      final response = await request.close();
      expect(response.statusCode, HttpStatus.forbidden);
      await response.drain<void>();
    });

    test('status endpoint rejects a negative total byte count', () async {
      final request = await http.getUrl(
        endpoint('/api/upload/status', {
          'name': 'bad-total.bin',
          'total': '-1',
        }),
      );
      authorize(request);
      final response = await request.close();
      expect(response.statusCode, HttpStatus.badRequest);
      expect((await readJson(response))['ok'], isFalse);
    });

    test('upload endpoint rejects an invalid upload identity', () async {
      final request = await http.postUrl(
        endpoint('/api/upload', {
          'name': 'bad-id.bin',
          'uploadId': 'short',
          'offset': '0',
          'total': '1',
        }),
      );
      authorize(request);
      request.headers.contentLength = 1;
      request.add([1]);
      final response = await request.close();
      expect(response.statusCode, HttpStatus.badRequest);
      expect((await readJson(response))['ok'], isFalse);
    });

    test(
      'one upload identity cannot take over an existing partial upload',
      () async {
        const name = 'identity-lock.bin';
        const firstId = 'abcdefghijklmnopqrstuvwxyz123456';
        const secondId = '0123456789abcdefghijklmnopqrstuv';

        final first = await upload(
          name: name,
          uploadId: firstId,
          offset: 0,
          total: 4,
          bytes: [1, 2],
        );
        expect(first.statusCode, HttpStatus.ok);
        await first.drain<void>();

        final takeover = await upload(
          name: name,
          uploadId: secondId,
          offset: 2,
          total: 4,
          bytes: [3, 4],
        );
        expect(takeover.statusCode, HttpStatus.conflict);
        expect((await readJson(takeover))['error'], 'upload_identity_mismatch');

        final partial = File('${drop.path}${Platform.pathSeparator}$name.part');
        expect(await partial.readAsBytes(), [1, 2]);
      },
    );

    test('changing declared total during resume is rejected', () async {
      const name = 'total-lock.bin';
      const uploadId = 'total-lock-upload-id-123456789012';

      final first = await upload(
        name: name,
        uploadId: uploadId,
        offset: 0,
        total: 4,
        bytes: [1, 2],
      );
      expect(first.statusCode, HttpStatus.ok);
      await first.drain<void>();

      final request = await http.getUrl(
        endpoint('/api/upload/status', {
          'name': name,
          'uploadId': uploadId,
          'total': '5',
        }),
      );
      authorize(request);
      final response = await request.close();

      expect(response.statusCode, HttpStatus.conflict);
      expect((await readJson(response))['error'], 'total_mismatch');
    });
  });
}
