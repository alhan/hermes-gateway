import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Tek bir SSE çerçevesi.
@immutable
class SseFrame {
  /// SSE event tipi; boşsa "message" varsayılır (OpenAI chat completions
  /// data: satırları event'siz gelir).
  final String event;
  /// data alanı ham (JSON parse edilmeden). Boşsa frame yok demektir.
  final String data;

  const SseFrame({this.event = 'message', required this.data});

  Map<String, dynamic>? get json {
    final d = data.trim();
    if (d.isEmpty) return null;
    try {
      return (jsonDecode(d) as dynamic);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> get jsonMap {
    final v = json;
    return v is Map<String, dynamic> ? v : const {};
  }
}

/// Akışçı SSE satır ayrıştırıcısı. Dio'nun byte akışından gelen her parça
/// [push] ile verilir; tamamlanan satırlardan kurulan çerçeveler sırayla
/// döner. Bölünen chunk'lar (parça sınırına denk gelen satır) buffer'da
/// tutulur. `:` ile başlayan satırlar (keepalive yorum) ve `event:` alanı
/// ele alınır.
class SseLineParser {
  final StringBuffer _buffer = StringBuffer();
  String? _pendingEvent;

  /// Ham metni (genellikle UTF-8 decode edilmiş) yem. Biten SseFrame'leri döndürür.
  List<SseFrame> push(String chunk) {
    _buffer.write(chunk);
    final out = <SseFrame>[];
    final text = _buffer.toString();
    final lines = text.split('\n');
    // Son eleman tamamlanmamış olabilir: buffer'da bırak.
    _buffer
      ..clear()
      ..write(lines.removeLast());

    for (final raw in lines) {
      final line = _stripCrlf(raw);
      if (line.isEmpty) {
        // Sadece `event:` set edilmiş ama data yoksa at (OpenAI'de
        // keepalive/boş frame).
        _pendingEvent = null;
        continue;
      }
      if (line.startsWith(':')) continue; // keepalive comment
      if (line.startsWith('event:')) {
        _pendingEvent = line.substring(6).trim();
        continue;
      }
      if (line.startsWith('data:')) {
        final data = line.substring(5).trimLeft();
        final event = _pendingEvent ?? 'message';
        _pendingEvent = null;
        // "data: [DONE]" özel durumu: data alanı '[DONE]' -> frame üret,
        // üst katman bitiş sayar.
        out.add(SseFrame(event: event, data: data));
        continue;
      }
      // Bilinmeyen alan (id:, retry: vb) yok say.
    }
    return out;
  }

  String get isDoneMarker => '[DONE]';
  bool isDone(SseFrame f) => f.data.trim() == '[DONE]';

  static String _stripCrlf(String s) => s.endsWith('\r') ? s.substring(0, s.length - 1) : s;
}
