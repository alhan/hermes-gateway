import 'dart:convert';

import '../../core/api/url_utils.dart';

/// QR ile profil aktarımı (Hermes host'unda üretilen tek kare).
///
/// Beklenen biçim:
///   `hermes://connect?name=<ad>&url=<http://ip:8642>&key=<API_SERVER_KEY>`
/// Alternatif: aynı alanları taşıyan JSON nesnesi
///   `{"name": "...", "url": "...", "key": "..."}`
class QrProfile {
  final String name;
  final String url;
  final String key;

  const QrProfile({required this.name, required this.url, required this.key});
}

/// Geçersiz/eksik içerikte null döner.
QrProfile? parseQrPayload(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;

  if (text.startsWith('{')) {
    try {
      final j = jsonDecode(text);
      if (j is! Map) return null;
      final url = _normalizeUrl(j['url']?.toString() ?? '');
      final key = (j['key']?.toString() ?? '').trim();
      if (url == null || key.isEmpty) return null;
      return QrProfile(
        name: _nameOrHost(j['name']?.toString(), url),
        url: url,
        key: key,
      );
    } catch (_) {
      return null;
    }
  }

  final Uri uri;
  try {
    uri = Uri.parse(text);
  } on FormatException {
    return null;
  }
  if (uri.scheme != 'hermes') return null;
  final isConnect = uri.host == 'connect' || uri.path == '/connect';
  if (!isConnect) return null;

  final q = uri.queryParameters;
  final url = _normalizeUrl(q['url'] ?? '');
  final key = (q['key'] ?? '').trim();
  if (url == null || key.isEmpty) return null;
  return QrProfile(name: _nameOrHost(q['name'], url), url: url, key: key);
}

String _nameOrHost(String? name, String url) {
  final n = (name ?? '').trim();
  if (n.isNotEmpty) return n;
  final h = Uri.tryParse(url)?.host ?? '';
  return h.isEmpty ? 'Hermes' : h;
}

/// Şema yoksa http:// ekler, port yoksa 8642'yi tamamlar,
/// sondaki '/'ı atar. Host yoksa null.
String? _normalizeUrl(String raw) {
  var u = raw.trim();
  if (u.isEmpty) return null;
  u = normalizeBaseUrl(u);
  var p = Uri.tryParse(u);
  if (p == null || p.host.isEmpty) return null;
  if (!p.hasPort && p.scheme == 'http') {
    final path = p.path.isEmpty ? '' : p.path;
    u = '${p.scheme}://${p.host}:8642$path';
    p = Uri.tryParse(u);
    if (p == null || p.host.isEmpty) return null;
  }
  return u;
}
