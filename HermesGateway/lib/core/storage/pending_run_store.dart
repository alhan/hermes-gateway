import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Async run için cihaz tarafı "bekleyen run" kayıtları (0.3.19 — async
/// run planı F2). Run'ı açtıktan SONRA, SSE'yi beklemeden/akış kopunca
/// yazılır; uygulama kapanırsa bile kayıt kalır (secure storage), dönüşte
/// `GET /v1/runs/{id}` ile sorgulanır. Sunucu status'u kalıcı olsa da
/// (SQLite, 24 sa) kayıt cihaz-yereldir; kayıt silinirse transcript
/// tespiti yedek sinyaldir (cevapsız son user satırı).
class PendingRun {
  final String profileId;
  final String sessionId;
  final String runId;
  final String model; // gösterim için (katalog model adı)
  final int createdAt;
  String? lastStatus; // son poll'da sunucunun verdiği status

  PendingRun({
    required this.profileId,
    required this.sessionId,
    required this.runId,
    required this.model,
    required this.createdAt,
    this.lastStatus,
  });

  Map<String, dynamic> toJson() => {
        'profileId': profileId,
        'sessionId': sessionId,
        'runId': runId,
        'model': model,
        'createdAt': createdAt,
        'lastStatus': lastStatus,
      };

  factory PendingRun.fromJson(Map<String, dynamic> j) => PendingRun(
        profileId: j['profileId'] as String,
        sessionId: j['sessionId'] as String,
        runId: j['runId'] as String,
        model: (j['model'] as String?) ?? '',
        createdAt: (j['createdAt'] as num).toInt(),
        lastStatus: j['lastStatus'] as String?,
      );
}

class PendingRunStore {
  PendingRunStore({FlutterSecureStorage? secureStorage})
      : _secure = secureStorage ?? const FlutterSecureStorage();

  static const _key = 'pending_runs';
  static const _max = 50;
  final FlutterSecureStorage _secure;

  Future<List<PendingRun>> list() async {
    final raw = await _secure.read(key: _key);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = (jsonDecode(raw) as List).cast<dynamic>();
      return list
          .map((e) => PendingRun.fromJson((e as Map).cast<String, dynamic>()))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<PendingRun>> forProfile(String profileId) async =>
      (await list()).where((p) => p.profileId == profileId).toList();

  Future<PendingRun?> forSession(String profileId, String sessionId) async {
    final all = await list();
    return all
        .where((p) => p.profileId == profileId && p.sessionId == sessionId)
        .firstOrNull;
  }

  /// Aynı session için eski kaydı ezer; üst sınırı aşarsa en eski silinir.
  Future<void> upsert(PendingRun run) async {
    final all = await list();
    all.removeWhere((p) => p.sessionId == run.sessionId);
    all.add(run);
    while (all.length > _max) {
      all.removeAt(all.indexWhere((p) =>
          p.createdAt ==
          all.map((x) => x.createdAt).reduce((a, b) => a < b ? a : b)));
    }
    await _write(all);
  }

  Future<void> setStatus(String runId, String status) async {
    final all = await list();
    final i = all.indexWhere((p) => p.runId == runId);
    if (i < 0) return;
    all[i] = PendingRun(
      profileId: all[i].profileId,
      sessionId: all[i].sessionId,
      runId: all[i].runId,
      model: all[i].model,
      createdAt: all[i].createdAt,
      lastStatus: status,
    );
    await _write(all);
  }

  Future<void> remove(String runId) async {
    final all = await list()..removeWhere((p) => p.runId == runId);
    await _write(all);
  }

  Future<void> removeForSession(String profileId, String sessionId) async {
    final all = await list()
      ..removeWhere((p) => p.profileId == profileId && p.sessionId == sessionId);
    await _write(all);
  }

  Future<void> removeForSessionId(String sessionId) async {
    final all = await list()..removeWhere((p) => p.sessionId == sessionId);
    await _write(all);
  }

  Future<void> removeForProfile(String profileId) async {
    final all = await list()..removeWhere((p) => p.profileId == profileId);
    await _write(all);
  }

  Future<void> clear() => _secure.delete(key: _key);

  Future<void> _write(List<PendingRun> all) => _secure.write(
      key: _key, value: jsonEncode(all.map((p) => p.toJson()).toList()));
}
