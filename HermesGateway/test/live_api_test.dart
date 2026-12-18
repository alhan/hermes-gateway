// ignore_for_file: avoid_print

@Tags(['live'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_gateway/core/api/hermes_client.dart';

/// Canlı API server'a gerçek bağlanma testi. Sunucu kapalıysa atlanır.
void main() {
  final env = _readEnv();
  final base = Platform.environment['HERMES_BASE_URL'] ?? '';

  test(
    'health + capabilities + createRun uçtan uca (canlı)',
    () async {
      if (env == null || base.isEmpty) {
        print('SKIP: HERMES_API_KEY / HERMES_BASE_URL yok');
        return;
      }
      final client = HermesClient(baseUrl: base, apiKey: env);

      final up = await client.health();
      expect(up, isTrue, reason: 'health yanıt vermeli');

      final caps = await client.capabilities();
      print(
        'runs=${caps.supportsRuns} stream=${caps.supportsStreamingChat} '
        'reasoning=${caps.reasoningStreaming}',
      );
      expect(caps.supportsRuns, isTrue);

      // Gerçek bir run oluşturup olayları akıt:
      final runId = await client.createRun(
        input: 'Sadece "OK" yaz, başka hiçbir şey yapma.',
        idempotencyKey: 'smoke-${DateTime.now().microsecondsSinceEpoch}',
      );
      print('runId=$runId');

      final events = <String>[];
      String? finalText;
      await client.streamRunEvents(
        runId,
        onEvent: (e) {
          events.add(e.type);
          if (e.type == 'message.delta' && e.text != null) {
            finalText = (finalText ?? '') + e.text!;
          }
        },
      );
      print('eventler: ${events.toSet().toList()}');
      print('finalText: $finalText');
      expect(events, isNotEmpty);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );
}

String? _readEnv() =>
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
