/// Result of turning a markdown answer into plain text for speech.
class TtsText {
  final String text;
  final bool truncated;
  const TtsText(this.text, this.truncated);
}

/// Character cap per TTS request (keeps provider requests bounded).
const int ttsMaxChars = 2000;

/// Strips markdown syntax and clamps the result to [maxChars].
TtsText cleanTtsText(String md, {int maxChars = ttsMaxChars}) {
  var t = md.replaceAll(RegExp(r'```[\s\S]*?```'), ' ');
  t = t.replaceAllMapped(RegExp(r'`([^`]*)`'), (m) => m[1] ?? '');
  t = t.replaceAllMapped(RegExp(r'!\[([^\]]*)\]\([^)]*\)'), (m) => m[1] ?? '');
  t = t.replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m[1] ?? '');
  t = t.replaceAll(
    RegExp(r'^\s{0,3}(#{1,6}|>|[-*+]|\d+\.)\s+', multiLine: true),
    '',
  );
  t = t.replaceAll(RegExp(r'[|*_~#>]'), ' ');
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  var truncated = false;
  if (t.length > maxChars) {
    t = t.substring(0, maxChars);
    truncated = true;
  }
  return TtsText(t, truncated);
}
