import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/models/connection_profile.dart';

void main() {
  group('ConnectionProfile', () {
    test('builds HTTPS Guacamole URL with custom port and path', () {
      const profile = ConnectionProfile(
        id: 'home',
        name: 'Домашний ПК',
        serverUrl: 'remote.example.test',
        port: 8443,
        guacPath: '/guacamole/',
      );

      final uri = profile.guacamoleUri();
      expect(uri.scheme, 'https');
      expect(uri.host, 'remote.example.test');
      expect(uri.port, 8443);
      expect(uri.path, '/guacamole/');
      expect(uri.query, isEmpty);
    });

    test('forwards an explicitly supplied portal token as query value', () {
      const profile = ConnectionProfile(
        id: 'home',
        name: 'Домашний ПК',
        serverUrl: 'https://remote.example.test',
        port: 443,
      );

      final enabledProfile = profile.copyWith(forwardTokenAsQuery: true);
      final uri = enabledProfile.guacamoleUri(token: 'portal-token');
      expect(uri.queryParameters['token'], 'portal-token');
    });

    test('rejects user information embedded into a server URL', () {
      const profile = ConnectionProfile(
        id: 'bad',
        name: 'Bad',
        serverUrl: 'https://admin:secret@example.test',
        port: 443,
      );

      expect(() => profile.guacamoleUri(), throwsFormatException);
    });

    test('serializes and restores profile fields', () {
      const profile = ConnectionProfile(
        id: 'home',
        name: 'Домашний ПК',
        serverUrl: '10.0.0.10',
        port: 443,
        guacPath: '/guacamole/',
        useHttps: true,
      );

      final restored = ConnectionProfile.fromJson(profile.toJson());
      expect(restored.id, profile.id);
      expect(restored.name, profile.name);
      expect(restored.serverUrl, profile.serverUrl);
      expect(restored.port, profile.port);
      expect(restored.guacPath, profile.guacPath);
      expect(restored.useHttps, profile.useHttps);
    });
  });
}
