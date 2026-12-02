import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/models/connection_profile.dart';

void main() {
  group('ConnectionProfile contract and regression tests', () {
    test('trims whitespace around a plain host name', () {
      const profile = ConnectionProfile(
        id: 'trim',
        name: 'Trim',
        serverUrl: '  remote.example.test  ',
        port: 8443,
      );
      expect(profile.baseUri.scheme, 'https');
      expect(profile.baseUri.host, 'remote.example.test');
      expect(profile.baseUri.port, 8443);
    });

    test('explicit URL scheme takes precedence over useHttps', () {
      const profile = ConnectionProfile(
        id: 'explicit-http',
        name: 'Explicit HTTP',
        serverUrl: 'http://192.0.2.10',
        port: 8088,
        useHttps: true,
      );
      expect(profile.baseUri.scheme, 'http');
      expect(profile.baseUri.host, '192.0.2.10');
      expect(profile.baseUri.port, 8088);
    });

    test('adds a scheme when the user enters only a host', () {
      const httpsProfile = ConnectionProfile(
        id: 'https',
        name: 'HTTPS',
        serverUrl: 'example.test',
        port: 443,
      );
      const httpProfile = ConnectionProfile(
        id: 'http',
        name: 'HTTP',
        serverUrl: '127.0.0.1',
        port: 8088,
        useHttps: false,
      );
      expect(httpsProfile.baseUri.scheme, 'https');
      expect(httpsProfile.baseUri.host, 'example.test');
      expect(httpProfile.baseUri.scheme, 'http');
      expect(httpProfile.baseUri.port, 8088);
    });

    test('normalizes Guacamole path with and without slashes', () {
      const withoutSlashes = ConnectionProfile(
        id: 'path-a',
        name: 'Path A',
        serverUrl: 'example.test',
        port: 443,
        guacPath: 'guacamole',
      );
      const withLeadingSlash = ConnectionProfile(
        id: 'path-b',
        name: 'Path B',
        serverUrl: 'example.test',
        port: 443,
        guacPath: '/custom/portal',
      );
      expect(withoutSlashes.guacamoleUri().path, '/guacamole/');
      expect(withLeadingSlash.guacamoleUri().path, '/custom/portal/');
    });

    test('does not forward a token unless explicitly enabled', () {
      const profile = ConnectionProfile(
        id: 'no-forward',
        name: 'No forward',
        serverUrl: 'example.test',
        port: 443,
      );
      expect(profile.guacamoleUri(token: 'secret').queryParameters, isEmpty);
    });

    test('forwards a trimmed token only when enabled', () {
      const profile = ConnectionProfile(
        id: 'forward',
        name: 'Forward',
        serverUrl: 'example.test',
        port: 443,
        forwardTokenAsQuery: true,
      );
      expect(profile.guacamoleUri(token: '  portal-secret  ').queryParameters, {
        'token': 'portal-secret',
      });
      expect(profile.guacamoleUri(token: '   ').queryParameters, isEmpty);
      expect(profile.guacamoleUri().queryParameters, isEmpty);
    });

    test('rejects user information embedded in the server URL', () {
      const profile = ConnectionProfile(
        id: 'userinfo',
        name: 'Invalid',
        serverUrl: 'https://admin:secret@example.test',
        port: 443,
      );
      expect(() => profile.baseUri, throwsFormatException);
      expect(() => profile.guacamoleUri(), throwsFormatException);
    });

    test('rejects a URL that has no valid authority', () {
      const profile = ConnectionProfile(
        id: 'bad-host',
        name: 'Invalid',
        serverUrl: 'https://',
        port: 443,
      );
      expect(() => profile.baseUri, throwsFormatException);
    });

    test('fills legacy JSON defaults without losing supplied fields', () {
      final profile = ConnectionProfile.fromJson({
        'id': 'legacy',
        'serverUrl': 'legacy.example.test',
      });
      expect(profile.id, 'legacy');
      expect(profile.name, 'Домашний ПК');
      expect(profile.port, 443);
      expect(profile.guacPath, '/guacamole/');
      expect(profile.useHttps, isTrue);
      expect(profile.forwardTokenAsQuery, isFalse);
    });

    test('copyWith preserves id and unchanged values', () {
      const original = ConnectionProfile(
        id: 'stable-id',
        name: 'Original',
        serverUrl: 'host.example.test',
        port: 443,
        guacPath: '/guacamole/',
      );
      final changed = original.copyWith(name: 'Renamed', port: 8443);
      expect(changed.id, 'stable-id');
      expect(changed.name, 'Renamed');
      expect(changed.serverUrl, original.serverUrl);
      expect(changed.port, 8443);
      expect(changed.guacPath, original.guacPath);
      expect(changed.useHttps, original.useHttps);
    });
  });
}
