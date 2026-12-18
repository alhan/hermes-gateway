import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class TtsSettings {
  static const deepSeekBaseUrl = 'https://api.deepseek.com';

  /// Stored provider values: 'local' = user-supplied custom API,
  /// 'deepseek' = DeepSeek cloud API.
  static const providerCustom = 'local';
  static const providerDeepSeek = 'deepseek';

  static const deepSeekVoices = ['stella', 'tide'];

  final String baseUrl;
  final String voice;
  final bool autoPlay;
  final String provider;
  final String apiKey;

  const TtsSettings({
    this.baseUrl = '',
    this.voice = '',
    this.autoPlay = false,
    this.provider = providerCustom,
    this.apiKey = '',
  });

  bool get isDeepSeek => provider == providerDeepSeek;
  bool get enabled =>
      isDeepSeek ? apiKey.trim().isNotEmpty : baseUrl.trim().isNotEmpty;
}

/// Parses a TTS server /health body into its voice names.
/// Accepts {"voices": ["a", "b"]} or {"builtin": [...]}.
List<String> parseTtsVoices(Object? body) {
  if (body is! Map) return const [];
  final raw = body['voices'] ?? body['builtin'];
  if (raw is! List) return const [];
  final out = <String>[];
  for (final e in raw) {
    final s = e?.toString().trim() ?? '';
    if (s.isNotEmpty && !out.contains(s)) out.add(s);
  }
  return out;
}

/// Fetches the voice list from a user-supplied TTS server (/health).
Future<List<String>> fetchTtsVoices(String baseUrl) async {
  final url = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (url.isEmpty) return const [];
  final r = await Dio().get(
    '$url/health',
    options: Options(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 5),
    ),
  );
  return parseTtsVoices(r.data);
}

class TtsSettingsStore {
  TtsSettingsStore({FlutterSecureStorage? secureStorage})
    : _secure = secureStorage ?? const FlutterSecureStorage();

  static const _urlKey = 'tts_url';
  static const _voiceKey = 'tts_voice';
  static const _autoPlayKey = 'tts_autoplay';
  static const _providerKey = 'tts_provider';
  static const _deepSeekKey = 'deepseek_api_key';
  final FlutterSecureStorage _secure;

  Future<TtsSettings> load() async {
    final url = await _secure.read(key: _urlKey) ?? '';
    final voice = await _secure.read(key: _voiceKey) ?? '';
    final autoPlay = (await _secure.read(key: _autoPlayKey)) == '1';
    final provider =
        await _secure.read(key: _providerKey) ?? TtsSettings.providerCustom;
    final apiKey = await _secure.read(key: _deepSeekKey) ?? '';
    return TtsSettings(
      baseUrl: url.trim(),
      voice: voice,
      autoPlay: autoPlay,
      provider: provider,
      apiKey: apiKey.trim(),
    );
  }

  Future<void> save(TtsSettings s) async {
    await _secure.write(key: _urlKey, value: s.baseUrl.trim());
    await _secure.write(key: _voiceKey, value: s.voice);
    await _secure.write(key: _autoPlayKey, value: s.autoPlay ? '1' : '0');
    await _secure.write(key: _providerKey, value: s.provider);
    await _secure.write(key: _deepSeekKey, value: s.apiKey.trim());
  }
}

final ttsSettingsProvider = Provider<TtsSettingsStore>((ref) {
  return TtsSettingsStore();
});
