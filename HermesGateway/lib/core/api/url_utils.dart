String _hostOf(String authority) {
  var a = authority;
  if (a.contains('@')) a = a.substring(a.lastIndexOf('@') + 1);
  if (a.startsWith('[')) {
    final i = a.indexOf(']');
    return i > 0 ? a.substring(1, i) : a;
  }
  final c = a.indexOf(':');
  return c >= 0 ? a.substring(0, c) : a;
}

bool isTailnetHost(String host) {
  var h = host.trim().toLowerCase();
  if (h.startsWith('[') && h.endsWith(']')) h = h.substring(1, h.length - 1);
  if (h == 'localhost' || h == '::1' || h.startsWith('127.')) return true;
  if (h.startsWith('fd7a:115c:a1e0')) return true;
  final parts = h.split('.');
  if (parts.length != 4) return false;
  final o = [for (final p in parts) int.tryParse(p)];
  if (o.any((x) => x == null || x < 0 || x > 255)) return false;
  return o[0] == 100 && o[1]! >= 64 && o[1]! <= 127;
}

String normalizeBaseUrl(String url) {
  var u = url.trim();
  if (!u.startsWith('http://') && !u.startsWith('https://')) {
    final slash = u.indexOf('/');
    final authority = slash >= 0 ? u.substring(0, slash) : u;
    final scheme = isTailnetHost(_hostOf(authority)) ? 'http' : 'https';
    u = '$scheme://$u';
  }
  while (u.endsWith('/')) {
    u = u.substring(0, u.length - 1);
  }
  return u;
}

bool isCleartextExternalUrl(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null || u.scheme != 'http') return false;
  return !isTailnetHost(u.host);
}

bool isSafeExternalUrl(String raw) {
  final u = Uri.tryParse(raw.trim());
  if (u == null) return false;
  return (u.scheme == 'http' || u.scheme == 'https') && u.host.isNotEmpty;
}

String externalLinkHost(String raw) => Uri.tryParse(raw.trim())?.host ?? '';
