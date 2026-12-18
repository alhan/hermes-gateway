import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class AppLockSettings {
  AppLockSettings({FlutterSecureStorage? secureStorage})
    : _secure = secureStorage ?? const FlutterSecureStorage();

  static const _key = 'app_lock';
  final FlutterSecureStorage _secure;

  Future<bool> enabled() async => (await _secure.read(key: _key) ?? '1') == '1';

  Future<void> setEnabled(bool value) =>
      _secure.write(key: _key, value: value ? '1' : '0');
}
