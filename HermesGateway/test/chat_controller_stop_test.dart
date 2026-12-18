import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_gateway/core/storage/pending_run_store.dart';
import 'package:hermes_gateway/features/chat/chat_controller.dart';
import 'package:hermes_gateway/models/profile.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
  });

  test('stop başarısızsa pending kaydı korunur ve hata görünür', () async {
    var failStop = true;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path.endsWith('/stop')) {
        req.response.statusCode = failStop ? 500 : 200;
      }
      req.response.headers.contentType = ContentType.json;
      req.response.write('{}');
      await req.response.close();
    });
    final container = ProviderContainer(
      overrides: [
        pendingRunStoreProvider.overrideWithValue(PendingRunStore()),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(chatControllerProvider.notifier);
    final profile = HermesProfile(
      id: 'p1',
      name: 'n',
      baseUrl: 'http://127.0.0.1:${server.port}',
      createdAt: 1,
      lastUsed: 1,
    );
    expect(await notifier.attach(profile, 'k', 'conv-1'), isTrue);
    final pstore = container.read(pendingRunStoreProvider);
    await pstore.upsert(
      PendingRun(
        profileId: 'p1',
        sessionId: 'conv-1',
        runId: 'run-1',
        model: 'm',
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await notifier.stop();
    expect(await pstore.forSession('p1', 'conv-1'), isNotNull);
    expect(
      container.read(chatControllerProvider).error,
      contains('Durdurma iletilemedi'),
    );
    failStop = false;
    await notifier.stop();
    expect(await pstore.forSession('p1', 'conv-1'), isNull);
    await server.close(force: true);
  });
}
