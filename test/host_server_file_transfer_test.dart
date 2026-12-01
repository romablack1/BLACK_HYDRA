import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/services/host_server.dart';

class _HydraRealHttpTestBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _HydraRealHttpTestBinding();

  group('BLACK HYDRA resumable streaming file transfer', () {
    late Directory drop;
    late HydraHostServer host;
    late HttpClient http;

    setUp(() async {
      drop = await Directory.systemTemp.createTemp('black-hydra-stream-drop-');
      host = HydraHostServer(dropDirectory: drop);
      http = HttpClient()..idleTimeout = Duration.zero;
      await host.start(port: 0, allowLan: false);
    });

    tearDown(() async {
      http.close(force: true);
      await host.stop();
      host.dispose();
      if (await drop.exists()) await drop.delete(recursive: true);
    });

    Uri endpoint(String path, [Map<String, String>? query]) => Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: host.port,
      path: path,
      queryParameters: query,
    );

    void authenticate(HttpClientRequest request) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${host.token}',
      );
      request.persistentConnection = true;
    }

    Future<Map<String, dynamic>> jsonBody(HttpClientResponse response) async =>
        jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>;

    Future<HttpClientResponse> uploadChunk({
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
      authenticate(request);
      request.headers
        ..set(HttpHeaders.contentTypeHeader, 'application/octet-stream')
        ..contentLength = bytes.length;
      request.add(bytes);
      return request.close();
    }

    test('port zero binds an automatically assigned loopback port', () {
      expect(host.port, greaterThan(0));
      expect(host.isRunning, isTrue);
    });

    test(
      'requires a valid token for status, upload, download and list',
      () async {
        final status = await (await http.getUrl(
          endpoint('/api/upload/status', {'name': 'a.bin'}),
        )).close();
        expect(status.statusCode, HttpStatus.forbidden);
        await status.drain<void>();

        final upload = await http.postUrl(
          endpoint('/api/upload', {
            'name': 'a.bin',
            'uploadId': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            'offset': '0',
            'total': '1',
          }),
        );
        upload.headers.contentLength = 1;
        upload.add([1]);
        final denied = await upload.close();
        expect(denied.statusCode, HttpStatus.forbidden);
        await denied.drain<void>();

        final download = await (await http.getUrl(
          endpoint('/api/download', {'name': 'a.bin'}),
        )).close();
        expect(download.statusCode, HttpStatus.forbidden);
        await download.drain<void>();

        final files = await (await http.getUrl(endpoint('/api/files'))).close();
        expect(files.statusCode, HttpStatus.forbidden);
        await files.drain<void>();
      },
    );

    test('uploads in chunks, reports exact durable offset, and atomically completes', () async {
      const name = 'large sample.bin';
      const uploadId = 'abcdefghijklmnopqrstuvwxyz123456';
      const total = 6;
      final first = await uploadChunk(
        name: name,
        uploadId: uploadId,
        offset: 0,
        total: total,
        bytes: [1, 2, 3],
      );
      expect(first.statusCode, HttpStatus.ok);
      final firstJson = await jsonBody(first);
      expect(firstJson['complete'], isFalse);
      expect(firstJson['uploadedBytes'], 3);
      expect(
        await File('${drop.path}${Platform.pathSeparator}$name.part').length(),
        3,
      );

      final statusRequest = await http.getUrl(
        endpoint('/api/upload/status', {
          'name': name,
          'uploadId': uploadId,
          'total': '$total',
        }),
      );
      authenticate(statusRequest);
      final status = await statusRequest.close();
      expect(status.statusCode, HttpStatus.ok);
      expect((await jsonBody(status))['uploadedBytes'], 3);

      final second = await uploadChunk(
        name: name,
        uploadId: uploadId,
        offset: 3,
        total: total,
        bytes: [4, 5, 6],
      );
      expect(second.statusCode, HttpStatus.created);
      final secondJson = await jsonBody(second);
      expect(secondJson['complete'], isTrue);
      expect(secondJson['uploadedBytes'], total);
      expect(
        await File('${drop.path}${Platform.pathSeparator}$name.part').exists(),
        isFalse,
      );
      expect(
        await File('${drop.path}${Platform.pathSeparator}$name').readAsBytes(),
        [1, 2, 3, 4, 5, 6],
      );

      final completedStatusRequest = await http.getUrl(
        endpoint('/api/upload/status', {
          'name': name,
          'uploadId': uploadId,
          'total': '$total',
        }),
      );
      authenticate(completedStatusRequest);
      final completedStatus = await completedStatusRequest.close();
      final completedJson = await jsonBody(completedStatus);
      expect(completedJson['complete'], isTrue);
      expect(completedJson['uploadedBytes'], total);
    });

    test('has no 50 MiB total-file ceiling', () async {
      const name = 'over-50mib-sparse-progress.bin';
      const uploadId = '0123456789abcdefghijklmnopqrstuv';
      const total = 50 * 1024 * 1024 * 1024;
      final response = await uploadChunk(
        name: name,
        uploadId: uploadId,
        offset: 0,
        total: total,
        bytes: [8, 9],
      );
      expect(response.statusCode, HttpStatus.ok);
      final result = await jsonBody(response);
      expect(result['totalBytes'], total);
      expect(result['uploadedBytes'], 2);
    });

    test('keeps the exact partial file when the client socket drops mid-chunk', () async {
      const name = 'interrupted-upload.bin';
      const uploadId = 'interrupted-upload-id-1234567890';
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        host.port,
      );
      socket.write(
        'POST /api/upload?name=$name&uploadId=$uploadId&offset=0&total=8 HTTP/1.1\r\n'
        'Host: 127.0.0.1:${host.port}\r\n'
        'Authorization: Bearer ${host.token}\r\n'
        'Content-Type: application/octet-stream\r\n'
        'Content-Length: 8\r\n'
        'Connection: close\r\n\r\n',
      );
      socket.add(<int>[11, 12, 13]);
      await socket.flush();
      await socket.close();

      final partial = File('${drop.path}${Platform.pathSeparator}$name.part');
      for (
        var attempt = 0;
        attempt < 40 && !await partial.exists();
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(await partial.exists(), isTrue);
      expect(await partial.length(), 3);

      final statusRequest = await http.getUrl(
        endpoint('/api/upload/status', {
          'name': name,
          'uploadId': uploadId,
          'total': '8',
        }),
      );
      authenticate(statusRequest);
      final status = await statusRequest.close();
      expect(status.statusCode, HttpStatus.ok);
      expect((await jsonBody(status))['uploadedBytes'], 3);
    });

    test(
      'download supports Range and returns 206 with Content-Range',
      () async {
        const name = 'range.bin';
        final file = File('${drop.path}${Platform.pathSeparator}$name');
        await file.writeAsBytes([10, 11, 12, 13, 14, 15], flush: true);
        final request = await http.getUrl(
          endpoint('/api/download', {'name': name}),
        );
        authenticate(request);
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=2-');
        final response = await request.close();
        expect(response.statusCode, HttpStatus.partialContent);
        expect(response.headers.value('Accept-Ranges'), 'bytes');
        expect(
          response.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 2-5/6',
        );
        expect(response.contentLength, 4);
        expect(
          await response.fold<List<int>>(
            <int>[],
            (all, part) => all..addAll(part),
          ),
          [12, 13, 14, 15],
        );
      },
    );

    test('explicit DELETE removes only the partial upload', () async {
      const name = 'cancel-me.bin';
      const uploadId = 'cancel-upload-id-123456789012345';
      final chunk = await uploadChunk(
        name: name,
        uploadId: uploadId,
        offset: 0,
        total: 10,
        bytes: [1, 2, 3],
      );
      expect(chunk.statusCode, HttpStatus.ok);
      await chunk.drain<void>();
      final delete = await http.deleteUrl(
        endpoint('/api/upload', {'name': name, 'uploadId': uploadId}),
      );
      authenticate(delete);
      final response = await delete.close();
      expect(response.statusCode, HttpStatus.ok);
      expect((await jsonBody(response))['cancelled'], isTrue);
      expect(
        await File('${drop.path}${Platform.pathSeparator}$name.part').exists(),
        isFalse,
      );
      expect(
        await File(
          '${drop.path}${Platform.pathSeparator}.$name.hydra-upload.json',
        ).exists(),
        isFalse,
      );
    });

    test(
      'rejects path traversal, mismatched offsets and upload identities',
      () async {
        final traversal = await uploadChunk(
          name: '../outside.bin',
          uploadId: '0123456789abcdefghijklmnopqrstuv',
          offset: 0,
          total: 1,
          bytes: [1],
        );
        expect(traversal.statusCode, HttpStatus.badRequest);
        await traversal.drain<void>();

        const name = 'offset.bin';
        const uploadId = 'offset-upload-id-123456789012345';
        final first = await uploadChunk(
          name: name,
          uploadId: uploadId,
          offset: 0,
          total: 4,
          bytes: [1, 2],
        );
        expect(first.statusCode, HttpStatus.ok);
        await first.drain<void>();
        final wrongOffset = await uploadChunk(
          name: name,
          uploadId: uploadId,
          offset: 0,
          total: 4,
          bytes: [3, 4],
        );
        expect(wrongOffset.statusCode, HttpStatus.conflict);
        final wrongOffsetBody = await jsonBody(wrongOffset);
        expect(wrongOffsetBody['error'], 'offset_mismatch');
      },
    );

    test('file listing hides partial and metadata files', () async {
      await File('${drop.path}${Platform.pathSeparator}.hidden.bin.part')
          .writeAsBytes([1]);
      await File(
        '${drop.path}${Platform.pathSeparator}.hidden.bin.hydra-upload.json',
      ).writeAsString('{}');
      await File('${drop.path}${Platform.pathSeparator}visible.txt')
          .writeAsString('visible');
      final request = await http.getUrl(endpoint('/api/files'));
      authenticate(request);
      final response = await request.close();
      expect(response.statusCode, HttpStatus.ok);
      final result = await jsonBody(response);
      final names = (result['files'] as List)
          .map((item) => (item as Map)['name'])
          .toList();
      expect(names, contains('visible.txt'));
      expect(names, isNot(contains('.hidden.bin.part')));
    });
  });
}
