import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/models/connection_profile.dart';
import 'package:black_hydra/services/app_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDirectory;
  late AppStorage storage;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('black-hydra-test-');
    storage = AppStorage(baseDirectory: tempDirectory);
    await storage.initialize();
  });

  tearDown(() async {
    storage.dispose();
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('saves and restores a connection profile', () async {
    const profile = ConnectionProfile(
      id: 'test-home',
      name: 'Test host',
      serverUrl: 'localhost',
      port: 443,
    );

    await storage.saveProfile(profile);
    final reloaded = AppStorage(baseDirectory: tempDirectory);
    await reloaded.initialize();
    expect(reloaded.profiles, hasLength(1));
    expect(reloaded.profiles.single.id, 'test-home');
    reloaded.dispose();
  });

  test('encrypts profile token and requires the master password', () async {
    await storage.createPin('test-master-123');
    await storage.saveProfileToken('test-home', 'private-portal-token');
    expect(await storage.readProfileToken('test-home'), 'private-portal-token');

    storage.lock();
    expect(storage.isUnlocked, isFalse);

    final reloaded = AppStorage(baseDirectory: tempDirectory);
    await reloaded.initialize();
    expect(reloaded.hasPin, isTrue);
    expect(await reloaded.unlock('incorrect-password'), isFalse);
    expect(await reloaded.unlock('test-master-123'), isTrue);
    expect(await reloaded.readProfileToken('test-home'), 'private-portal-token');
    reloaded.dispose();
  });

  test('rejects a master password shorter than six characters', () async {
    expect(storage.createPin('12345'), throwsArgumentError);
  });
}
