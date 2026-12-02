import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/services/host_server.dart';

class _HydraRealIoBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _HydraRealIoBinding();

  group('HydraHostServer lifecycle and HTTP authorization', () {
    late Directory drop;
    late HydraHostServer host;
    late HttpClient http;

    setUp(() async {
      drop = await Directory.systemTemp.createTemp(
        'black-hydra-host-lifecycle-',
      );
      host = HydraHostServer(dropDirectory: drop);
      http = HttpClient();
    });

    tearDown(() async {
      http.close(force: true);
      await host.stop();
      host.dispose();
      if (await drop.exists()) {
        await drop.delete(recursive: true);
      }
    });

    Future<HttpClientResponse> get(
      String path, {
      String? bearer,
      String? customToken,
      String? queryToken,
    }) async {
      final uri = Uri(
        scheme: 'http',
        host: InternetAddress.loopbackIPv4.address,
        port: host.port,
        path: path,
        queryParameters: queryToken == null ? null : {'token': queryToken},
      );
      final request = await http.getUrl(uri);
      request.persistentConnection = true;
      if (bearer != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      }
      if (customToken != null) {
        request.headers.set('X-Black-Hydra-Token', customToken);
      }
      return request.close();
    }

    test(
      'port zero binds a loopback endpoint and generates a 256-bit hex token',
      () async {
        await host.start(port: 0, allowLan: false);
        expect(host.isRunning, isTrue);
        expect(host.port, greaterThan(0));
        expect(host.token, matches(RegExp(r'^[0-9a-f]{64}$')));
        expect(host.localLoopbackUrl, contains('127.0.0.1'));
        expect(await host.localAccessUrls(), [host.localLoopbackUrl]);
      },
    );

    test('rejects invalid ports and leaves the server stopped', () async {
      await expectLater(
        host.start(port: -1, allowLan: false),
        throwsArgumentError,
      );
      await expectLater(
        host.start(port: 65536, allowLan: false),
        throwsArgumentError,
      );
      expect(host.isRunning, isFalse);
      expect(host.port, 0);
      expect(host.token, isNull);
    });

    test('rejects a second start while already running', () async {
      await host.start(port: 0, allowLan: false);
      final originalPort = host.port;
      final originalToken = host.token;

      await expectLater(host.start(port: 0, allowLan: false), throwsStateError);

      expect(host.isRunning, isTrue);
      expect(host.port, originalPort);
      expect(host.token, originalToken);
    });

    test('accepts Bearer, custom header and query token; rejects an incorrect token', () async {
      await host.start(port: 0, allowLan: false);
      final token = host.token!;

      final bearer = await get('/', bearer: token);
      expect(bearer.statusCode, HttpStatus.ok);
      await bearer.drain<void>();

      final custom = await get('/', customToken: token);
      expect(custom.statusCode, HttpStatus.ok);
      await custom.drain<void>();

      final query = await get('/', queryToken: token);
      expect(query.statusCode, HttpStatus.ok);
      await query.drain<void>();

      final denied = await get('/', bearer: '0' * 64);
      expect(denied.statusCode, HttpStatus.forbidden);
      expect(denied.headers.value(HttpHeaders.cacheControlHeader), 'no-store');
      await denied.drain<void>();
    });

    test('serves consecutive authenticated keep-alive requests', () async {
      await host.start(port: 0, allowLan: false);
      final token = host.token!;

      for (var index = 0; index < 4; index++) {
        final response = await get('/', bearer: token);
        expect(response.statusCode, HttpStatus.ok);
        expect(response.headers.contentType?.mimeType, 'text/html');
        final body = await response.transform(utf8.decoder).join();
        expect(body, contains('BLACK HYDRA NODE'));
      }

      expect(host.isRunning, isTrue);
    });

    test(
      'telemetry endpoint returns host identity and session fields',
      () async {
        await host.start(port: 0, allowLan: false);
        final response = await get('/api/telemetry', bearer: host.token);

        expect(response.statusCode, HttpStatus.ok);
        expect(
          response.headers.value(HttpHeaders.cacheControlHeader),
          'no-store',
        );

        final body = jsonDecode(
          await response.transform(utf8.decoder).join(),
        ) as Map<String, dynamic>;
        expect(body['hostName'], isA<String>());
        expect(body['os'], isA<String>());
        expect(body['uptimeSeconds'], isA<int>());
        expect(body['activeSessions'], 0);
        expect(body['remoteTerminalEnabled'], isFalse);
      },
    );

    test('authenticated unknown route returns 404', () async {
      await host.start(port: 0, allowLan: false);
      final response = await get(
        '/route-that-does-not-exist',
        bearer: host.token,
      );
      expect(response.statusCode, HttpStatus.notFound);
      await response.drain<void>();
    });

    test(
      'stop revokes token and a later start creates a different token',
      () async {
        await host.start(port: 0, allowLan: false);
        final oldToken = host.token;
        expect(oldToken, isNotNull);

        await host.stop();
        expect(host.isRunning, isFalse);
        expect(host.port, 0);
        expect(host.token, isNull);
        expect(host.remoteTerminalEnabled, isFalse);

        await host.stop();
        await host.start(port: 0, allowLan: false);
        expect(host.isRunning, isTrue);
        expect(host.token, isNot(oldToken));
      },
    );

    test(
      'remote terminal enforces the 14-character minimum and can be disabled',
      () async {
        if (Platform.isAndroid || Platform.isIOS) return;
        await host.start(port: 0, allowLan: false);

        await expectLater(
          host.configureRemoteTerminal(
            enabled: true,
            masterPassword: List.filled(13, 'x').join(),
          ),
          throwsArgumentError,
        );
        expect(host.remoteTerminalEnabled, isFalse);

        await host.configureRemoteTerminal(
          enabled: true,
          masterPassword: List.filled(14, 'x').join(),
        );
        expect(host.remoteTerminalEnabled, isTrue);

        await host.configureRemoteTerminal(enabled: false);
        expect(host.remoteTerminalEnabled, isFalse);
      },
    );
  });
}
