import 'dart:convert';
import 'dart:io';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/services/host_server.dart';

class _HydraRealHttpTestBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _HydraRealHttpTestBinding();

  group('HydraHostServer', () {
    late HydraHostServer host;

    setUp(() {
      host = HydraHostServer();
    });

    tearDown(() async {
      await host.stop();
      host.dispose();
    });

    test(
      'rejects HTTP requests without a token and serves the panel with a token',
      () async {
        await host.start(port: 0, allowLan: false);
        final client = HttpClient();
        addTearDown(client.close);

        final deniedRequest = await client.getUrl(
          Uri.parse('http://127.0.0.1:${host.port}/'),
        );
        final denied = await deniedRequest.close();
        expect(denied.statusCode, HttpStatus.forbidden);
        await denied.drain<void>();

        final acceptedUri = Uri.parse(
          'http://127.0.0.1:${host.port}/?token=${host.token}',
        );
        final acceptedRequest = await client.getUrl(acceptedUri);
        final accepted = await acceptedRequest.close();
        expect(accepted.statusCode, HttpStatus.ok);
        expect(accepted.headers.contentType?.mimeType, 'text/html');
        final body = await accepted.transform(utf8.decoder).join();
        expect(body, contains('BLACK HYDRA NODE'));
        expect(host.token, isNotEmpty);
      },
    );

    test(
      'rejects WebSocket handshake without a token and accepts a valid token',
      () async {
        await host.start(port: 0, allowLan: false);
        var handshakeRejected = false;
        try {
          final denied = await WebSocket.connect(
            'ws://127.0.0.1:${host.port}/ws',
          );
          await denied.close();
        } on WebSocketException {
          handshakeRejected = true;
        } on HttpException {
          handshakeRejected = true;
        }
        expect(handshakeRejected, isTrue);

        final accepted = await WebSocket.connect(
          'ws://127.0.0.1:${host.port}/ws?token=${host.token}',
        );
        final firstMessage = await accepted.first.timeout(
          const Duration(seconds: 10),
        );
        expect(firstMessage, isA<String>());
        final telemetry =
            jsonDecode(firstMessage as String) as Map<String, dynamic>;
        expect(telemetry['type'], 'telemetry');
        expect(telemetry.containsKey('cpuPercent'), isTrue);
        expect(telemetry.containsKey('ramUsedGb'), isTrue);
        expect(telemetry.containsKey('ramFreeGb'), isTrue);
        expect(telemetry.containsKey('channelOnline'), isTrue);
        await accepted.close();
      },
    );

    test(
      'remote terminal is disabled by default and rejects a command',
      () async {
        await host.start(port: 0, allowLan: false);
        final socket = await WebSocket.connect(
          'ws://127.0.0.1:${host.port}/ws?token=${host.token}',
        );
        addTearDown(socket.close);
        final completion = socket
            .where(
              (event) =>
                  event is String &&
                  jsonDecode(event)['type'] == 'terminal_complete',
            )
            .cast<String>()
            .first
            .timeout(const Duration(seconds: 3));
        socket.add(
          jsonEncode({
            'type': 'terminal_run',
            'requestId': 'terminal-disabled',
            'command': 'echo should-not-run',
            'masterPassword': 'NeverUsedPassword123!',
          }),
        );
        final response = jsonDecode(await completion) as Map<String, dynamic>;
        expect(response['ok'], isFalse);
        expect(response['replyTo'], 'terminal-disabled');
        expect(response['message'], contains('выключен'));
      },
    );

    test(
      'remote terminal streams output after explicit opt-in and password',
      () async {
        await host.start(port: 0, allowLan: false);
        await host.configureRemoteTerminal(
          enabled: true,
          masterPassword: 'A-long-and-unique-master-password!',
        );
        final socket = await WebSocket.connect(
          'ws://127.0.0.1:${host.port}/ws?token=${host.token}',
        );
        addTearDown(socket.close);
        final events = <Map<String, dynamic>>[];
        final firstOutput = Completer<Map<String, dynamic>>();
        final completed = Completer<Map<String, dynamic>>();
        final subscription = socket.listen((event) {
          if (event is! String) return;
          final decoded = jsonDecode(event);
          if (decoded is! Map) return;
          final message = Map<String, dynamic>.from(decoded);
          if (message['requestId'] != 'terminal-live' &&
              message['replyTo'] != 'terminal-live')
            return;
          events.add(message);
          if (message['type'] == 'terminal_output' &&
              !firstOutput.isCompleted) {
            firstOutput.complete(message);
          }
          if (message['type'] == 'terminal_complete' &&
              !completed.isCompleted) {
            completed.complete(message);
          }
        });
        addTearDown(subscription.cancel);
        final command = Platform.isWindows
            ? "Write-Output 'first'; Start-Sleep -Milliseconds 350; Write-Output 'second'"
            : "printf 'first\n'; sleep 0.35; printf 'second\n'";
        socket.add(
          jsonEncode({
            'type': 'terminal_run',
            'requestId': 'terminal-live',
            'command': command,
            'masterPassword': 'A-long-and-unique-master-password!',
          }),
        );
        final first = await firstOutput.future.timeout(
          const Duration(seconds: 5),
        );
        expect(first['type'], 'terminal_output');
        expect(
          completed.isCompleted,
          isFalse,
          reason: 'output must arrive before process completion',
        );
        final finalMessage = await completed.future.timeout(
          const Duration(seconds: 8),
        );
        expect(finalMessage['ok'], isTrue);
        expect(
          events.where((event) => event['type'] == 'terminal_output').length,
          greaterThanOrEqualTo(2),
        );
      },
      skip: !Platform.isLinux && !Platform.isWindows,
    );
  });
}
