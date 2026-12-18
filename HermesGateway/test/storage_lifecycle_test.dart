import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_gateway/core/storage/pending_run_store.dart';
import 'package:hermes_gateway/core/storage/profile_store.dart';
import 'package:hermes_gateway/core/storage/session_store.dart';
import 'package:hermes_gateway/models/profile.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
  });

  test('SessionStore.delete mesaj cache ve pending kaydını temizler', () async {
    final ss = SessionStore();
    await ss.upsert(
      Session(
        id: 'conv-1',
        profileId: 'p1',
        title: 't',
        createdAt: 1,
        lastMessageAt: 1,
      ),
    );
    await ss.saveMessages('p1', 'conv-1', [
      {'role': 'user', 'content': 'x'},
    ]);
    final ps = PendingRunStore();
    await ps.upsert(
      PendingRun(
        profileId: 'p1',
        sessionId: 'conv-1',
        runId: 'r1',
        model: 'm',
        createdAt: 1,
      ),
    );
    await ss.delete('conv-1');
    expect(await ss.forProfile('p1'), isEmpty);
    expect(await ss.loadMessages('p1', 'conv-1'), isEmpty);
    final all = await const FlutterSecureStorage().readAll();
    expect(all.keys.where((k) => k.startsWith('msgs3_')), isEmpty);
    expect(await ps.forSession('p1', 'conv-1'), isNull);
  });

  test('ProfileStore.deleteProfile oturum, cache, pending ve anahtarları temizler', () async {
    final store = ProfileStore();
    await store.saveProfile(
      HermesProfile(
        id: 'p1',
        name: 'n',
        baseUrl: 'http://100.64.0.' '1:8642',
        createdAt: 1,
        lastUsed: 1,
      ),
    );
    await store.setApiKey('p1', 'k');
    await store.setFileKey('p1', 'fk');
    final ss = SessionStore();
    await ss.upsert(
      Session(
        id: 'conv-1',
        profileId: 'p1',
        title: 't',
        createdAt: 1,
        lastMessageAt: 1,
      ),
    );
    await ss.saveMessages('p1', 'conv-1', [
      {'role': 'user', 'content': 'x'},
    ]);
    final ps = PendingRunStore();
    await ps.upsert(
      PendingRun(
        profileId: 'p1',
        sessionId: 'conv-1',
        runId: 'r1',
        model: 'm',
        createdAt: 1,
      ),
    );
    await store.deleteProfile('p1');
    expect(await store.listProfiles(), isEmpty);
    expect(await store.apiKeyFor('p1'), isNull);
    expect(await store.fileKeyFor('p1'), isNull);
    expect(await ss.forProfile('p1'), isEmpty);
    expect(await ss.loadMessages('p1', 'conv-1'), isEmpty);
    expect(await ps.forProfile('p1'), isEmpty);
    final all = await const FlutterSecureStorage().readAll();
    expect(all.keys.where((k) => k.startsWith('msgs3_p1_')), isEmpty);
  });
}
