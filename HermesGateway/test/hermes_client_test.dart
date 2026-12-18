import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_gateway/core/api/hermes_client.dart';

void main() {
  test('fetchFile ayrı fileServerKey kullanır, boşsa apiKey', () async {
    final seen = <String, String?>{};
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      seen[req.uri.path] = req.headers.value('authorization');
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/api/files') {
        req.response.write('dosya');
      } else {
        req.response.write('{}');
      }
      await req.response.close();
    });
    final base = 'http://127.0.0.1:${server.port}';
    final withFileKey = HermesClient(
      baseUrl: base,
      apiKey: 'k1',
      fileServerUrl: base,
      fileServerKey: 'fk1',
    );
    await withFileKey.runStatus('r1');
    await withFileKey.fetchFile('/tmp/x.md');
    expect(seen['/v1/runs/r1'], 'Bearer k1');
    expect(seen['/api/files'], 'Bearer fk1');

    final fallback = HermesClient(
      baseUrl: base,
      apiKey: 'k1',
      fileServerUrl: base,
    );
    await fallback.fetchFile('/tmp/x.md');
    expect(seen['/api/files'], 'Bearer k1');

    final noKey = HermesClient(
      baseUrl: base,
      apiKey: '',
      fileServerUrl: base,
    );
    await noKey.fetchFile('/tmp/x.md');
    expect(seen['/api/files'], isNull);
    await server.close(force: true);
  });

  test('SSE çok baytlı karakter parça sınırında bozulmaz', () async {
    final line = 'data: {"event":"message.delta","delta":"İçerik şöyle"}\n\n';
    final bytes = utf8.encode(line);
    final cut = bytes.indexOf(0xC4) + 1;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      req.response.headers.set('content-type', 'text/event-stream');
      req.response.add(bytes.sublist(0, cut));
      await req.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      req.response.add(bytes.sublist(cut));
      await req.response.close();
    });
    final client = HermesClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
    );
    final texts = <String>[];
    await client.streamRunEvents(
      'r1',
      onEvent: (e) {
        if (e.text != null) texts.add(e.text!);
      },
    );
    expect(texts, ['İçerik şöyle']);
    await server.close(force: true);
  });

  test('requestStreamCancel sessiz akışı hemen keser', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      req.response.headers.set('content-type', 'text/event-stream');
      req.response.write(': keepalive\n\n');
      await req.response.flush();
      await Future<void>.delayed(const Duration(seconds: 5));
      await req.response.close();
    });
    final client = HermesClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
    );
    final sw = Stopwatch()..start();
    final fut = client.streamRunEvents('r1', onEvent: (_) {});
    await Future<void>.delayed(const Duration(milliseconds: 200));
    client.requestStreamCancel();
    await fut.timeout(const Duration(seconds: 2));
    expect(sw.elapsedMilliseconds, lessThan(2500));
    await server.close(force: true);
  });
}
