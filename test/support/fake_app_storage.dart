import 'package:black_hydra/services/app_storage.dart';

/// Быстрое хранилище только для widget-тестов.
/// Настоящая криптография проверяется отдельными тестами AppStorage.
class FakeAppStorageForWidgetTests extends AppStorage {
  bool _hasPin = false;
  bool _unlocked = false;
  String? _masterPassword;

  @override
  bool get hasPin => _hasPin;

  @override
  bool get isUnlocked => _unlocked;

  @override
  Future<void> createPin(String pin) async {
    if (pin.trim().length < 6) {
      throw ArgumentError(
        'PIN/мастер-пароль должен содержать минимум 6 символов.',
      );
    }

    _masterPassword = pin;
    _hasPin = true;
    _unlocked = true;
    notifyListeners();
  }

  @override
  Future<bool> unlock(String pin) async {
    if (!_hasPin || _masterPassword == null || pin != _masterPassword) {
      _unlocked = false;
      return false;
    }

    _unlocked = true;
    notifyListeners();
    return true;
  }

  @override
  void lock() {
    _unlocked = false;
    notifyListeners();
  }
}
