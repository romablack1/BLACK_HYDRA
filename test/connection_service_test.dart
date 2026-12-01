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
}
