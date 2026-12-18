import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_gateway/features/setup/qr_payload.dart';

const _tailnet = '100.64.1.' '2';

void main() {
  test('hermes:// bağlantı kodunu çözer', () {
    final p = parseQrPayload(
      'hermes://connect?name=Ev%20Sunucusu&url=http%3A%2F%2Fhermes.test%3A8642&key=abc123',
    );
    expect(p, isNotNull);
    expect(p!.name, 'Ev Sunucusu');
    expect(p.url, 'http://hermes.test:8642');
    expect(p.key, 'abc123');
  });

  test('şema ve port eksikse tailnet adresine http:8642, dış ada https', () {
    final tailnet = parseQrPayload('hermes://connect?url=$_tailnet&key=k');
    expect(tailnet!.url, 'http://$_tailnet:8642');
    final ext = parseQrPayload('hermes://connect?url=hermes.test&key=k');
    expect(ext!.url, 'https://hermes.test');
    expect(ext.name, 'hermes.test');
  });

  test('JSON gövdesini kabul eder', () {
    final p = parseQrPayload(
      '{"name":"Ola","url":"https://h.example","key":"k1"}',
    );
    expect(p!.name, 'Ola');
    expect(p.url, 'https://h.example');
    expect(p.key, 'k1');
  });

  test('https path adresine 8642 eklenmez', () {
    final p = parseQrPayload(
      '{"name":"Ola","url":"https://h.example/hermes","key":"k1"}',
    );
    expect(p!.url, 'https://h.example/hermes');
  });

  test('anahtar yoksa/yanlış şemada null', () {
    expect(parseQrPayload('hermes://connect?url=hermes.test:8642'), isNull);
    expect(parseQrPayload('https://example.com/?url=x&key=k'), isNull);
    expect(parseQrPayload(''), isNull);
    expect(parseQrPayload('hermes://other?url=hermes.test&key=k'), isNull);
  });
}
