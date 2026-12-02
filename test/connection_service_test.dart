import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/models/connection_profile.dart';
import 'package:black_hydra/services/connection_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reports an open TCP port and elapsed time', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);

    final profile = ConnectionProfile(
      id: 'loopback',
      name: 'Local test',
      serverUrl: '127.0.0.1',
      port: server.port,
    );

    final result = await ConnectionService.checkPort(
      profile,
      timeout: const Duration(seconds: 2),
    );

    expect(result.open, isTrue);
    expect(result.elapsed.inMicroseconds, greaterThanOrEqualTo(0));
  });
  test('reports a refused TCP connection', () async {
    final profile = ConnectionProfile(
      id: 'closed-port',
      name: 'Closed local port',
      serverUrl: '127.0.0.1',
      port: 0,
    );

    final result = await ConnectionService.checkPort(
      profile,
      timeout: const Duration(seconds: 1),
    );

    expect(result.open, isFalse);
    expect(result.error, isNotNull);
    expect(result.error, isNotEmpty);
    expect(result.elapsed.inMicroseconds, greaterThanOrEqualTo(0));
  });

  test('returns a failed port check for an invalid profile authority', () async {
    final profile = ConnectionProfile(
      id: 'invalid-host',
      name: 'Invalid host',
      serverUrl: '',
      port: 443,
    );

    final result = await ConnectionService.checkPort(profile);

    expect(result.open, isFalse);
    expect(result.error, contains('корректный адрес сервера'));
  });

}
