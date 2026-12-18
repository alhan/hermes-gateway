import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_gateway/core/storage/tts_cache.dart';
import 'package:hermes_gateway/core/storage/tts_settings.dart';
import 'package:hermes_gateway/core/storage/tts_text.dart';
import 'package:hermes_gateway/models/profile.dart';

void main() {
  group('cleanTtsText', () {
    test('strips markdown syntax', () {
      const md =
          '# Baslik\n\n```dart\nvar x = 1;\n```\n'
          'Metin **kalin** ve [baglanti](https://example.com) var.';
      final r = cleanTtsText(md);
      expect(r.text, contains('Baslik'));
      expect(r.text, contains('kalin'));
      expect(r.text, contains('baglanti'));
      expect(r.text, isNot(contains('```')));
      expect(r.text, isNot(contains('https://example.com')));
      expect(r.text, isNot(contains('**')));
      expect(r.truncated, isFalse);
    });

    test('flags truncation beyond max chars', () {
      final r = cleanTtsText('a' * 2500);
      expect(r.text.length, ttsMaxChars);
      expect(r.truncated, isTrue);
    });

    test('empty input stays empty and not truncated', () {
      final r = cleanTtsText('   \n ');
      expect(r.text, isEmpty);
      expect(r.truncated, isFalse);
    });
  });

  group('parseTtsVoices', () {
    test('reads voices list', () {
      expect(
        parseTtsVoices({
          'voices': ['a', 'b', 'a', ''],
        }),
        ['a', 'b'],
      );
    });
    test('reads builtin list', () {
      expect(
        parseTtsVoices({
          'builtin': ['x'],
        }),
        ['x'],
      );
    });
    test('ignores malformed bodies', () {
      expect(parseTtsVoices(null), isEmpty);
      expect(parseTtsVoices('oops'), isEmpty);
      expect(parseTtsVoices({'voices': 'x'}), isEmpty);
    });
  });

  group('TtsCache.fixWavSizes', () {
    List<int> wavWithStreamingSizes() {
      final b = BytesBuilder();
      b.add('RIFF'.codeUnits);
      b.add([0xFF, 0xFF, 0xFF, 0xFF]);
      b.add('WAVE'.codeUnits);
      b.add('data'.codeUnits);
      b.add([0xFF, 0xFF, 0xFF, 0xFF]);
      b.add(List<int>.filled(64, 7));
      return b.toBytes();
    }

    test('rewrites placeholder RIFF and data sizes', () {
      final fixed = TtsCache.fixWavSizes(wavWithStreamingSizes());
      final bd = ByteData.sublistView(Uint8List.fromList(fixed));
      expect(bd.getUint32(4, Endian.little), fixed.length - 8);
      expect(bd.getUint32(16, Endian.little), 64);
    });

    test('leaves non-WAV data untouched', () {
      final data = [1, 2, 3, 4, 5];
      expect(TtsCache.fixWavSizes(data), data);
    });
  });

  group('HermesProfile', () {
    test('fileServerUrl round-trips and defaults empty', () {
      final p = HermesProfile(
        id: 'id1',
        name: 'home',
        baseUrl: 'http://hermes.test:8642',
        fileServerUrl: 'https://example.com/files',
        createdAt: 1,
        lastUsed: 2,
      );
      final back = HermesProfile.fromJson(p.toJson());
      expect(back.fileServerUrl, 'https://example.com/files');

      final legacy = HermesProfile.fromJson({
        'id': 'id2',
        'name': 'old',
        'baseUrl': 'http://hermes.test:8642',
        'createdAt': 1,
        'lastUsed': 2,
      });
      expect(legacy.fileServerUrl, isEmpty);
      expect(legacy.model, 'hermes-agent');
    });
  });
}
