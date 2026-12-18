import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_gateway/core/storage/app_lock_settings.dart';
import 'package:hermes_gateway/features/chat/chat_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
  });

  test('AppLockSettings varsayılan açık, kapatılabilir', () async {
    final s = AppLockSettings();
    expect(await s.enabled(), isTrue);
    await s.setEnabled(false);
    expect(await s.enabled(), isFalse);
    await s.setEnabled(true);
    expect(await s.enabled(), isTrue);
  });

  test('approvalNeedsConfirm yalnız session/always için teyit ister', () {
    expect(approvalNeedsConfirm('session'), isTrue);
    expect(approvalNeedsConfirm('always'), isTrue);
    expect(approvalNeedsConfirm('once'), isFalse);
    expect(approvalNeedsConfirm('deny'), isFalse);
  });
}
