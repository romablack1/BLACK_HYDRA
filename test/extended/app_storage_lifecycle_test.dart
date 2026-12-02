import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/models/connection_profile.dart';
import 'package:black_hydra/services/app_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppStorage lifecycle, persistence and vault regressions', () {
    late Directory directory;
    late AppStorage storage;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp(
        'black-hydra-storage-contract-',
      );
      storage = AppStorage(baseDirectory: directory);
      await storage.initialize();
    });

    tearDown(() async {
      storage.dispose();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    const firstProfile = ConnectionProfile(
      id: 'desktop-1',
      name: 'Desktop',
      serverUrl: '192.0.2.20',
      port: 443,
    );

    test(
      'updating an existing profile replaces it instead of duplicating it',
      () async {
        await storage.saveProfile(firstProfile);
        await storage.saveProfile(
          firstProfile.copyWith(name: 'Updated desktop'),
        );
        expect(storage.profiles, hasLength(1));
        expect(storage.profiles.single.id, 'desktop-1');
        expect(storage.profiles.single.name, 'Updated desktop');
      },
    );

    test('profiles getter is an immutable view', () async {
      await storage.saveProfile(firstProfile);
      expect(() => storage.profiles.add(firstProfile), throwsUnsupportedError);
    });

    test('profile token is encrypted and never written as plaintext', () async {
      await storage.createPin('master-password-123');
      await storage.saveProfileToken('desktop-1', 'do-not-store-in-plain-text');

      final vaultFile = File(
        '${directory.path}${Platform.pathSeparator}vault.json',
      );
      final raw = await vaultFile.readAsString();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final secrets = decoded['secrets'] as Map<String, dynamic>;
      final encrypted = secrets['desktop-1'] as Map<String, dynamic>;

      expect(raw, isNot(contains('do-not-store-in-plain-text')));
      expect(decoded['cipher'], 'AES-256-GCM');
      expect(decoded['kdf'], 'PBKDF2-HMAC-SHA256-120000');
      expect(encrypted.keys, containsAll(['nonce', 'cipherText', 'mac']));
      expect(
        await storage.readProfileToken('desktop-1'),
        'do-not-store-in-plain-text',
      );
    });

    test(
      'trims saved token and empty token removes the encrypted secret',
      () async {
        await storage.createPin('master-password-123');
        await storage.saveProfileToken('desktop-1', '  secret-value  ');
        expect(await storage.readProfileToken('desktop-1'), 'secret-value');

        await storage.saveProfileToken('desktop-1', '  \n ');
        expect(await storage.readProfileToken('desktop-1'), isNull);
      },
    );

    test(
      'token read and write are forbidden while the vault is locked',
      () async {
        await storage.createPin('master-password-123');
        await storage.saveProfileToken('desktop-1', 'secret-value');
        storage.lock();

        expect(storage.isUnlocked, isFalse);
        await expectLater(
          storage.saveProfileToken('desktop-1', 'another-secret'),
          throwsStateError,
        );
        await expectLater(
          storage.readProfileToken('desktop-1'),
          throwsStateError,
        );
      },
    );

    test('deleting a profile also removes its saved token', () async {
      await storage.createPin('master-password-123');
      await storage.saveProfile(firstProfile);
      await storage.saveProfileToken('desktop-1', 'delete-with-profile');

      await storage.deleteProfile('desktop-1');
      expect(storage.profiles, isEmpty);
      expect(await storage.readProfileToken('desktop-1'), isNull);

      final reloaded = AppStorage(baseDirectory: directory);
      await reloaded.initialize();
      expect(reloaded.profiles, isEmpty);
      expect(await reloaded.unlock('master-password-123'), isTrue);
      expect(await reloaded.readProfileToken('desktop-1'), isNull);
      reloaded.dispose();
    });

    test('settings survive a new AppStorage instance', () async {
      await storage.updateSettings(
        deviceRole: 'host',
        serverBundlePath: '/opt/black-hydra/server',
      );
      final reloaded = AppStorage(baseDirectory: directory);
      await reloaded.initialize();
      expect(reloaded.deviceRole, 'host');
      expect(reloaded.serverBundlePath, '/opt/black-hydra/server');
      reloaded.dispose();
    });

    test(
      'ChangeNotifier announces profile, settings and vault state changes',
      () async {
        var notifications = 0;
        storage.addListener(() => notifications++);
        await storage.saveProfile(firstProfile);
        await storage.updateSettings(deviceRole: 'host');
        await storage.createPin('master-password-123');
        expect(notifications, greaterThanOrEqualTo(3));
      },
    );

    test('wrong password never unlocks the vault', () async {
      await storage.createPin('master-password-123');
      storage.lock();
      expect(await storage.unlock('wrong-password-123'), isFalse);
      expect(storage.isUnlocked, isFalse);
      expect(await storage.unlock('master-password-123'), isTrue);
      expect(storage.isUnlocked, isTrue);
    });
  });
}
