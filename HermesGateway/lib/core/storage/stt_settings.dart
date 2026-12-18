import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class SttSettings {
  static const deepSeekBaseUrl = 'https://api.deepseek.com';

  final String baseUrl;
  final String provider;
  final String apiKey;

  const SttSettings(
      {this.baseUrl = '', this.provider = 'local', this.apiKey = ''});

  bool get isDeepSeek => provider == 'deepseek';
  bool get enabled =>
      isDeepSeek ? apiKey.trim().isNotEmpty : baseUrl.trim().isNotEmpty;
}

class SttSettingsStore {
  SttSettingsStore({FlutterSecureStorage? secureStorage})
      : _secure = secureStorage ?? const FlutterSecureStorage();

  static const _urlKey = 'stt_url';
  static const _providerKey = 'stt_provider';
  static const _deepSeekKey = 'deepseek_api_key';
  final FlutterSecureStorage _secure;

  Future<SttSettings> load() async {
    final url = await _secure.read(key: _urlKey) ?? '';
    final provider = await _secure.read(key: _providerKey) ?? 'local';
    final apiKey = await _secure.read(key: _deepSeekKey) ?? '';
    return SttSettings(
        baseUrl: url.trim(), provider: provider, apiKey: apiKey.trim());
  }

  Future<void> save(SttSettings s) async {
    await _secure.write(key: _urlKey, value: s.baseUrl.trim());
    await _secure.write(key: _providerKey, value: s.provider);
    await _secure.write(key: _deepSeekKey, value: s.apiKey.trim());
  }
}

final sttSettingsProvider = Provider<SttSettingsStore>((ref) {
  return SttSettingsStore();
});
