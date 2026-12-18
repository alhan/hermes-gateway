import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_gateway/core/api/hermes_client.dart';
import 'package:hermes_gateway/core/api/url_utils.dart';

const _tailnet = '100.64.0.' '42';

void main() {
  test('normalizeBaseUrl tailnet dışı şemasız adrese https verir', () {
    expect(normalizeBaseUrl('hermes.test:8642'), 'https://hermes.test:8642');
    expect(normalizeBaseUrl('example.com/api/'), 'https://example.com/api');
  });

  test('normalizeBaseUrl tailnet ve localhost şemasıza http verir', () {
    expect(
      normalizeBaseUrl('$_tailnet:8642'),
      'http://$_tailnet:8642',
    );
    expect(normalizeBaseUrl('127.0.0.1:8642'), 'http://127.0.0.1:8642');
    expect(normalizeBaseUrl('localhost:8642'), 'http://localhost:8642');
  });

  test('açık şema korunur', () {
    expect(normalizeBaseUrl('http://$_tailnet:8642/'), 'http://$_tailnet:8642');
    expect(normalizeBaseUrl('https://h.example/path/'), 'https://h.example/path');
  });

  test('isTailnetHost aralıkları', () {
    expect(isTailnetHost(_tailnet), isTrue);
    expect(isTailnetHost('100.127.255.' '254'), isTrue);
    expect(isTailnetHost('100.128.0.' '1'), isFalse);
    expect(isTailnetHost('192.168.1.' '5'), isFalse);
    expect(isTailnetHost('fd7a:115c:a1e0::1'), isTrue);
  });

  test('isCleartextExternalUrl tailnet dışı http uyarır', () {
    expect(isCleartextExternalUrl('http://$_tailnet:8642'), isFalse);
    expect(isCleartextExternalUrl('http://example.com:8642'), isTrue);
    expect(isCleartextExternalUrl('https://example.com'), isFalse);
  });

  test('isSafeExternalUrl yalnız http/https kabul eder', () {
    expect(isSafeExternalUrl('https://example.com/a'), isTrue);
    expect(isSafeExternalUrl('http://$_tailnet:8642'), isTrue);
    expect(isSafeExternalUrl('javascript:alert(1)'), isFalse);
    expect(isSafeExternalUrl('file:///etc/passwd'), isFalse);
    expect(isSafeExternalUrl('intent://x'), isFalse);
    expect(isSafeExternalUrl('hermesfile:///tmp/a.md'), isFalse);
    expect(externalLinkHost('https://example.com/a'), 'example.com');
  });

  test('hermesHeaders boş anahtarda Authorization eklemez', () {
    final empty = hermesHeaders('');
    expect(empty.containsKey('Authorization'), isFalse);
    expect(empty['X-Client-Type'], 'hermes-gateway');
    final withKey = hermesHeaders('secret');
    expect(withKey['Authorization'], 'Bearer secret');
  });
}
