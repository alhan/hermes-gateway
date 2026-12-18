import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// Üretilen ses dosyalarının cihaz içi önbelleği; 30 gün kullanılmayan
/// dosyalar temizlenir.
class TtsCache {
  static const retention = Duration(days: 30);

  Future<Directory> _dir() async {
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}/tts_cache');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static String keyFor(String voice, String text) =>
      sha1.convert(utf8.encode('$voice\n$text')).toString();

  Future<File?> get(String voice, String text) async {
    final d = await _dir();
    final f = File('${d.path}/${keyFor(voice, text)}.wav');
    if (!await f.exists()) return null;
    await f.setLastModified(DateTime.now());
    return f;
  }

  Future<File> put(String voice, String text, List<int> bytes) async {
    final d = await _dir();
    final f = File('${d.path}/${keyFor(voice, text)}.wav');
    await f.writeAsBytes(fixWavSizes(bytes), flush: true);
    return f;
  }

  /// DeepSeek TTS WAV'ı 0xFFFFFFFF akış-uzunluğu başlığıyla döner; Android
  /// MediaPlayer reddeder (MEDIA_ERROR_SYSTEM). Gerçek boyutları yaz.
  static List<int> fixWavSizes(List<int> bytes) {
    if (bytes.length < 44) return bytes;
    if (bytes[0] != 0x52 ||
        bytes[1] != 0x49 ||
        bytes[2] != 0x46 ||
        bytes[3] != 0x46) {
      return bytes;
    }
    final d = Uint8List.fromList(bytes);
    final bd = ByteData.sublistView(d);
    if (bd.getUint32(4, Endian.little) == 0xFFFFFFFF) {
      bd.setUint32(4, d.length - 8, Endian.little);
    }
    var off = 12;
    while (off + 8 <= d.length) {
      final id = String.fromCharCodes(d.sublist(off, off + 4));
      final sz = bd.getUint32(off + 4, Endian.little);
      if (id == 'data') {
        final rest = d.length - off - 8;
        if (sz == 0xFFFFFFFF || sz > rest) {
          bd.setUint32(off + 4, rest, Endian.little);
        }
        break;
      }
      off += 8 + sz + (sz & 1);
    }
    return d;
  }

  Future<void> sweep() async {
    final d = await _dir();
    final cutoff = DateTime.now().subtract(retention);
    await for (final e in d.list()) {
      if (e is! File) continue;
      try {
        final st = await e.stat();
        if (st.modified.isBefore(cutoff)) await e.delete();
      } catch (_) {}
    }
  }
}

final ttsCacheProvider = Provider<TtsCache>((ref) => TtsCache());
