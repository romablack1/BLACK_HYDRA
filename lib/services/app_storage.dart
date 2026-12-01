import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/connection_profile.dart';

class AppStorage extends ChangeNotifier {
  AppStorage({Directory? baseDirectory}) : _providedDirectory = baseDirectory;

  static const _platform = MethodChannel('black_hydra/platform');
  static const _vaultSentinel = 'BLACK_HYDRA_VAULT_V1';
  static const _pbkdf2Iterations = 120000;

  final Directory? _providedDirectory;
  final List<ConnectionProfile> _profiles = [];
  final Map<String, dynamic> _settings = {};
  Map<String, dynamic> _vault = {};
  SecretKey? _masterKey;
  Directory? _directory;

  List<ConnectionProfile> get profiles => List.unmodifiable(_profiles);
  bool get isUnlocked => _masterKey != null;
  bool get hasPin => _vault['salt'] is String && _vault['check'] is Map;
  String get dataDirectory => _directory?.path ?? 'ещё не создан';
  String get deviceRole => (_settings['deviceRole'] as String?) ?? 'client';
  String get serverBundlePath => (_settings['serverBundlePath'] as String?) ?? '';

  Future<void> initialize() async {
    _directory = _providedDirectory ?? await _resolveDataDirectory();
    await _directory!.create(recursive: true);

    final profilesFile = File('${_directory!.path}${Platform.pathSeparator}profiles.json');
    if (await profilesFile.exists()) {
      final decoded = jsonDecode(await profilesFile.readAsString());
      if (decoded is List) {
        _profiles
          ..clear()
          ..addAll(decoded.map((item) => ConnectionProfile.fromJson(
                Map<String, dynamic>.from(item as Map),
              )));
      }
    }

    final vaultFile = _vaultFile;
    if (await vaultFile.exists()) {
      final decoded = jsonDecode(await vaultFile.readAsString());
      _vault = Map<String, dynamic>.from(decoded as Map);
    }

    final settingsFile = _settingsFile;
    if (await settingsFile.exists()) {
      final decoded = jsonDecode(await settingsFile.readAsString());
      _settings.addAll(Map<String, dynamic>.from(decoded as Map));
    }
  }

  File get _profilesFile => File('${_directory!.path}${Platform.pathSeparator}profiles.json');
  File get _vaultFile => File('${_directory!.path}${Platform.pathSeparator}vault.json');
  File get _settingsFile => File('${_directory!.path}${Platform.pathSeparator}settings.json');

  Future<Directory> _resolveDataDirectory() async {
    if (Platform.isAndroid) {
      try {
        final path = await _platform.invokeMethod<String>('appDataDirectory');
        if (path != null && path.isNotEmpty) return Directory(path);
      } on PlatformException {
        // Fall through to the app-private HOME directory.
      } on MissingPluginException {
        // Fall through to the app-private HOME directory.
      }
    }

    if (Platform.isWindows) {
      final root = Platform.environment['APPDATA'] ??
          Platform.environment['LOCALAPPDATA'] ??
          Platform.environment['USERPROFILE'] ??
          Directory.current.path;
      return Directory('$root${Platform.pathSeparator}BLACK_HYDRA');
    }

    final home = Platform.environment['HOME'] ?? Directory.current.path;
    final config = Platform.environment['XDG_CONFIG_HOME'];
    final root = config != null && config.isNotEmpty
        ? config
        : '$home${Platform.pathSeparator}.config';
    return Directory('$root${Platform.pathSeparator}black_hydra');
  }

  Future<SecretKey> _deriveKey(String pin, List<int> salt) async {
    final kdf = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _pbkdf2Iterations,
      bits: 256,
    );
    return kdf.deriveKey(secretKey: SecretKey(utf8.encode(pin)), nonce: salt);
  }

  Future<Map<String, String>> _encrypt(String text, SecretKey key, String aad) async {
    final algorithm = AesGcm.with256bits();
    final box = await algorithm.encrypt(
      utf8.encode(text),
      secretKey: key,
      aad: utf8.encode(aad),
    );
    return {
      'nonce': base64Encode(box.nonce),
      'cipherText': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    };
  }

  Future<String> _decrypt(Map<String, dynamic> json, SecretKey key, String aad) async {
    final box = SecretBox(
      base64Decode(json['cipherText'] as String),
      nonce: base64Decode(json['nonce'] as String),
      mac: Mac(base64Decode(json['mac'] as String)),
    );
    final clear = await AesGcm.with256bits().decrypt(
      box,
      secretKey: key,
      aad: utf8.encode(aad),
    );
    return utf8.decode(clear);
  }

  Future<void> createPin(String pin) async {
    if (pin.trim().length < 6) {
      throw ArgumentError('PIN/мастер-пароль должен содержать минимум 6 символов.');
    }
    final random = Random.secure();
    final salt = List<int>.generate(16, (_) => random.nextInt(256));
    final key = await _deriveKey(pin, salt);
    final check = await _encrypt(_vaultSentinel, key, 'vault-check');
    _vault = {
      'version': 1,
      'kdf': 'PBKDF2-HMAC-SHA256-120000',
      'cipher': 'AES-256-GCM',
      'salt': base64Encode(salt),
      'check': check,
      'secrets': <String, dynamic>{},
    };
    _masterKey = key;
    await _saveVault();
    notifyListeners();
  }

  Future<bool> unlock(String pin) async {
    if (!hasPin) return false;
    try {
      final salt = base64Decode(_vault['salt'] as String);
      final key = await _deriveKey(pin, salt);
      final check = await _decrypt(
        Map<String, dynamic>.from(_vault['check'] as Map),
        key,
        'vault-check',
      );
      if (check != _vaultSentinel) return false;
      _masterKey = key;
      notifyListeners();
      return true;
    } on Object {
      _masterKey = null;
      return false;
    }
  }

  void lock() {
    _masterKey = null;
    notifyListeners();
  }

  Future<void> saveProfile(ConnectionProfile profile) async {
    final index = _profiles.indexWhere((item) => item.id == profile.id);
    if (index < 0) {
      _profiles.add(profile);
    } else {
      _profiles[index] = profile;
    }
    await _profilesFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(_profiles.map((p) => p.toJson()).toList()),
      flush: true,
    );
    notifyListeners();
  }

  Future<void> deleteProfile(String id) async {
    _profiles.removeWhere((item) => item.id == id);
    final secrets = Map<String, dynamic>.from(_vault['secrets'] as Map? ?? {});
    secrets.remove(id);
    _vault['secrets'] = secrets;
    await _profilesFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(_profiles.map((p) => p.toJson()).toList()),
      flush: true,
    );
    if (_masterKey != null) await _saveVault();
    notifyListeners();
  }

  Future<void> saveProfileToken(String profileId, String token) async {
    final key = _masterKey;
    if (key == null) throw StateError('Сначала разблокируй хранилище.');
    final secrets = Map<String, dynamic>.from(_vault['secrets'] as Map? ?? {});
    if (token.trim().isEmpty) {
      secrets.remove(profileId);
    } else {
      secrets[profileId] = await _encrypt(token.trim(), key, 'token:$profileId');
    }
    _vault['secrets'] = secrets;
    await _saveVault();
  }

  Future<String?> readProfileToken(String profileId) async {
    final key = _masterKey;
    if (key == null) throw StateError('Сначала разблокируй хранилище.');
    final secrets = Map<String, dynamic>.from(_vault['secrets'] as Map? ?? {});
    final secret = secrets[profileId];
    if (secret == null) return null;
    return _decrypt(Map<String, dynamic>.from(secret as Map), key, 'token:$profileId');
  }

  Future<void> updateSettings({String? deviceRole, String? serverBundlePath}) async {
    if (deviceRole != null) _settings['deviceRole'] = deviceRole;
    if (serverBundlePath != null) _settings['serverBundlePath'] = serverBundlePath;
    await _settingsFile.writeAsString(const JsonEncoder.withIndent('  ').convert(_settings), flush: true);
    notifyListeners();
  }

  Future<void> _saveVault() async {
    await _vaultFile.writeAsString(const JsonEncoder.withIndent('  ').convert(_vault), flush: true);
  }
}
