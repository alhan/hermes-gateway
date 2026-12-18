import 'package:local_auth/local_auth.dart';

import '../storage/app_lock_settings.dart';

class BiometricGate {
  static final _auth = LocalAuthentication();

  static Future<bool> canUse() async {
    try {
      if (!await _auth.isDeviceSupported()) return false;
      if (!await _auth.canCheckBiometrics) return false;
      final b = await _auth.getAvailableBiometrics();
      return b.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> authorize(String reason) async {
    if (!await AppLockSettings().enabled()) return true;
    if (!await canUse()) return true;
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        persistAcrossBackgrounding: true,
      );
    } catch (_) {
      return false;
    }
  }
}
