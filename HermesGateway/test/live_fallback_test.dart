// ignore_for_file: avoid_print

@Tags(['live'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_gateway/core/api/hermes_client.dart';

/// Fallback yol (chat completions + X-Hermes-Session-Id) canlı doğrulaması.
void main() {
  test(
    'chatStream fallback uçtan uca (canlı)',
    () async {
      final key = _readKey();
      if (key == null) {
        print('SKIP: key yok');
        return;
      }
      final base = Platform.environment['HERMES_BASE_URL'] ?? '';
      if (base.isEmpty) {
        print('SKIP: HERMES_BASE_URL yok');
        return;
      }
      final client = HermesClient(baseUrl: base, apiKey: key);
      var streamed = '';
      var reasoning = 0;
      final full = await client.chatStream(
        [
          {'role': 'user', 'content': 'Sadece FALLOBAK yanıtla.'},
        ],
        sessionId: 'fallback-test-${DateTime.now().millisecondsSinceEpoch}',
        onChunk: (c) => streamed += c,
        onReasoning: (_) => reasoning++,
      );
      print('full="$full" streamed="$streamed" reasoningChunks=$reasoning');
      expect(full.isNotEmpty, isTrue);
      expect(streamed, full);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );
}

String? _readKey() =>
    Platform.environment['HERMES_API_KEY'] ?? _dotEnvValue('API_SERVER_KEY');

/// Opsiyonel kolaylık: $HERMES_HOME/.env (yoksa ~/.hermes/.env).
String? _dotEnvValue(String name) {
  final home =
      Platform.environment['HERMES_HOME'] ??
      '${Platform.environment['HOME'] ?? ''}/.hermes';
  try {
    final txt = File('$home/.env').readAsStringSync();
    final m = RegExp('^$name=(.*)\$', multiLine: true).firstMatch(txt);
    return m?.group(1)?.trim();
  } catch (_) {
    return null;
  }
}
