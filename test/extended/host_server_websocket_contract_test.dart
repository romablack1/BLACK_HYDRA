import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/services/host_server.dart';

class _HydraRealWebSocketBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _HydraRealWebSocketBinding();

  group('HydraHostServer WebSocket protocol and command validation', () {
    late Directory drop;
    late HydraHostServer host;

    setUp(() async {
      drop = await Directory.systemTemp.createTemp('black-hydra-ws-contract-');
      host = HydraHostServer(dropDirectory: drop);
      await host.start(port: 0, allowLan: false);
    });

    tearDown(() async {
      await host.stop();
      host.dispose();
      if (await drop.exists()) {
        await drop.delete(recursive: true);
      }
    });

    Future<WebSocket> connect() {
      return WebSocket.connect(
        'ws://127.0.0.1:${host.port}/ws?token=${host.token}',
      );
    }

    Future<Map<String, dynamic>> sendAndWait(
      WebSocket socket,
      Map<String, Object?> payload,
    ) async {
      final requestId = payload['requestId'];
      final response = socket
          .cast<String>()
          .map((raw) => jsonDecode(raw) as Map<String, dynamic>)
          .firstWhere((message) => message['replyTo'] == requestId)
          .timeout(const Duration(seconds: 4));
      socket.add(jsonEncode(payload));
      return response;
    }

    test('ping receives a correlated pong reply', () async {
      final socket = await connect();
      addTearDown(socket.close);
      final reply = await sendAndWait(socket, {
        'type': 'ping',
        'requestId': 'ping-contract-1',
      });
      expect(reply['type'], 'pong');
      expect(reply['ok'], isTrue);
      expect(reply['replyTo'], 'ping-contract-1');
      expect(reply['at'], isA<String>());
    });

    test(
      'unknown protocol command is rejected with a correlated error',
      () async {
        final socket = await connect();
        addTearDown(socket.close);
        final reply = await sendAndWait(socket, {
          'type': 'not-a-real-command',
          'requestId': 'unknown-command-1',
        });
        expect(reply['type'], 'error');
        expect(reply['ok'], isFalse);
        expect(reply['replyTo'], 'unknown-command-1');
        expect(reply['message'], contains('не поддерживается'));
      },
    );

    test('keyboard input whitelist rejects an arbitrary key name', () async {
      final socket = await connect();
      addTearDown(socket.close);
      final reply = await sendAndWait(socket, {
        'type': 'key',
        'key': 'THIS_IS_NOT_A_VALID_KEY',
        'down': true,
        'requestId': 'invalid-key-1',
      });
      expect(reply['type'], 'error');
      expect(reply['ok'], isFalse);
      expect(reply['replyTo'], 'invalid-key-1');
      expect(reply['message'], contains('белом списке'));
    });

    test('mouse command rejects an unsupported button', () async {
      final socket = await connect();
      addTearDown(socket.close);
      final reply = await sendAndWait(socket, {
        'type': 'mouse_click',
        'button': 'sideways',
        'requestId': 'invalid-mouse-button-1',
      });
      expect(reply['type'], 'error');
      expect(reply['ok'], isFalse);
      expect(reply['replyTo'], 'invalid-mouse-button-1');
      expect(reply['message'], contains('кнопка мыши'));
    });

    test('global action allow-list rejects arbitrary system actions', () async {
      final socket = await connect();
      addTearDown(socket.close);
      final reply = await sendAndWait(socket, {
        'type': 'global',
        'action': 'shutdown_everything',
        'requestId': 'invalid-global-1',
      });
      expect(reply['type'], 'error');
      expect(reply['ok'], isFalse);
      expect(reply['replyTo'], 'invalid-global-1');
      expect(reply['message'], contains('not allowed'));
    });

    test('desktop host explicitly refuses Android touch injection', () async {
      if (Platform.isAndroid || Platform.isIOS) return;

      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
      });

      final socket = await connect();
      addTearDown(socket.close);

      final response = socket
          .cast<String>()
          .map((raw) => jsonDecode(raw) as Map<String, dynamic>)
          .firstWhere(
            (message) =>
                message['type'] == 'ack' && message['event'] == 'gesture',
          )
          .timeout(const Duration(seconds: 4));

      socket.add(
        jsonEncode({'type': 'gesture', 'action': 'tap', 'x': 0.5, 'y': 0.5}),
      );

      final reply = await response;
      expect(reply['accepted'], isFalse);
      expect(reply['note'], contains('Android Accessibility'));
    });
  });
}
