import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../log.dart';
import 'pending_run_store.dart';

/// Profil başına istemci tarafı sohbet (conversation) indeksi.
/// Sunucu tarafı geçmişi Hermes'te kalır; burada yalnızca liste + ad eşleşmesi tutulur.
class Session {
  final String id; // aynı zamanda sunucudaki `conversation` adı
  final String profileId;
  String title;
  final int createdAt;
  int lastMessageAt;
  String? lastModel; // seçili model (katalog id) veya null = profil varsayılanı
  int? lastCtxInput; // son run'ın prompt token toplamı (usage.input_tokens)
  bool lastCtxEstimated; // true = lastCtxInput tahmin/backfill (~ ile gösterilir)
  int? lastOutputTokens; // son run'ın output token'ları (usage.output_tokens)
  String? lastServedModel; // fiili model (runtime.model) — 0.3.14

  Session({
    required this.id,
    required this.profileId,
    required this.title,
    required this.createdAt,
    required this.lastMessageAt,
    this.lastModel,
    this.lastCtxInput,
    this.lastCtxEstimated = false,
    this.lastOutputTokens,
    this.lastServedModel,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'profileId': profileId,
        'title': title,
        'createdAt': createdAt,
        'lastMessageAt': lastMessageAt,
        'lastModel': lastModel,
        'lastCtxInput': lastCtxInput,
        'lastCtxEstimated': lastCtxEstimated,
        'lastOutputTokens': lastOutputTokens,
        'lastServedModel': lastServedModel,
      };

  factory Session.fromJson(Map<String, dynamic> j) => Session(
        id: j['id'] as String,
        profileId: j['profileId'] as String,
        title: j['title'] as String,
        createdAt: (j['createdAt'] as num).toInt(),
        lastMessageAt: (j['lastMessageAt'] as num).toInt(),
        lastModel: j['lastModel'] as String?,
        lastCtxInput: (j['lastCtxInput'] as num?)?.toInt(),
        lastCtxEstimated: j['lastCtxEstimated'] as bool? ?? false,
        lastOutputTokens: (j['lastOutputTokens'] as num?)?.toInt(),
        lastServedModel: j['lastServedModel'] as String?,
      );
}

/// Cihaz tarafı mesaj cache satırı (session başına tek JSON belge).
class SessionMessages {
  final String sessionId;
  final List<Map<String, dynamic>> items; // role/content/reasoning/tools
  /// 0.3.19 (async run) — cache'in sunucudan senkronlandığı an (ms).
  /// Sunucu `last_active` bundan yeni ise transcript yeniden çekilir
  /// (cache-first restore'ın "tamamlanan async yanıt görünmüyor" boşluğu).
  /// Alan eski belgelerde YOK olabilir → toleranslı parse (0).
  final int syncedAt;

  SessionMessages({
    required this.sessionId,
    required this.items,
    this.syncedAt = 0,
  });

  Map<String, dynamic> toJson() =>
      {'sessionId': sessionId, 'items': items, 'syncedAt': syncedAt};

  factory SessionMessages.fromJson(Map<String, dynamic> j) => SessionMessages(
        sessionId: j['sessionId'] as String,
        items: (j['items'] as List? ?? const [])
            .map((e) => (e as Map).cast<String, dynamic>())
            .toList(),
        syncedAt: (j['syncedAt'] as num?)?.toInt() ?? 0,
      );
}

class SessionStore {
  SessionStore({FlutterSecureStorage? secureStorage})
      : _secure = secureStorage ?? const FlutterSecureStorage();

  static const _key = 'sessions';
  // 0.3.13 — msgs → msgs2: eski cache'ler restore mapping bug'ıyla
  // (write_file chip'i user balonunda) yazılmış; anahtar değişince tüm
  // session'lar bir kez sunucu transcript'inden yeniden üretilir
  // (sunucu source of truth; cache yalnız UI katmanı).
  // 21.10 (0.4.0) — msgs2 → msgs3: ToolStep alanları değişti
  // (argsPreview/resultPreview/durationSec) — eski cache'lerin tool
  // verisi eksik, sunucudan yeniden üretilecek.
  static String _msgKey(String profileId, String sessionId) =>
      'msgs3_{$profileId}_$sessionId';
  final FlutterSecureStorage _secure;

  Future<List<Session>> forProfile(String profileId) async {
    final all = await _all();
    return all
        .where((s) => s.profileId == profileId)
        .toList()
      ..sort((a, b) => b.lastMessageAt.compareTo(a.lastMessageAt));
  }

  Future<List<Session>> _all() async {
    final raw = await _secure.read(key: _key);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = (jsonDecode(raw) as List).cast<dynamic>();
      return list.map((e) => Session.fromJson((e as Map).cast<String, dynamic>())).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _write(List<Session> all) async {
    await _secure.write(key: _key, value: jsonEncode(all.map((s) => s.toJson()).toList()));
  }

  Future<void> upsert(Session s) async {
    final all = await _all();
    final i = all.indexWhere((x) => x.id == s.id);
    if (i >= 0) {
      all[i] = s;
    } else {
      all.add(s);
    }
    await _write(all);
  }

  Future<void> touch(String profileId, String id,
      {String? title,
      String? lastModel,
      int? lastCtxInput,
      bool? lastCtxEstimated,
      int? lastOutputTokens,
      String? lastServedModel}) async {
    final all = await _all();
    final i = all.indexWhere((s) => s.id == id && s.profileId == profileId);
    if (i < 0) return;
    all[i] = Session(
      id: all[i].id,
      profileId: all[i].profileId,
      title: title ?? all[i].title,
      createdAt: all[i].createdAt,
      lastMessageAt: DateTime.now().millisecondsSinceEpoch,
      lastModel: lastModel ?? all[i].lastModel,
      lastCtxInput: lastCtxInput ?? all[i].lastCtxInput,
      lastCtxEstimated: lastCtxEstimated ?? all[i].lastCtxEstimated,
      lastOutputTokens: lastOutputTokens ?? all[i].lastOutputTokens,
      lastServedModel: lastServedModel ?? all[i].lastServedModel,
    );
    await _write(all);
  }

  /// Yalnız başlığı değiştirir (lastMessageAt'e dokunmaz — sıralama bozulmaz).
  /// Cihazda olmayan (server-merge) satırlarda sessiz no-op.
  Future<void> rename(String profileId, String id, String title) async {
    final all = await _all();
    final i = all.indexWhere((s) => s.id == id && s.profileId == profileId);
    if (i < 0) return;
    all[i].title = title;
    await _write(all);
  }

  Future<void> delete(String id) async {
    final all = await _all();
    final profiles = all
        .where((s) => s.id == id)
        .map((s) => s.profileId)
        .toSet();
    final snap = await _secure.readAll();
    final msgKeys = snap.keys
        .where((k) => k.startsWith('msgs3_') && k.endsWith('_$id'))
        .toSet();
    all.removeWhere((s) => s.id == id);
    await _write(all);
    for (final p in profiles) {
      msgKeys.add(_msgKey(p, id));
    }
    for (final k in msgKeys) {
      await _secure.delete(key: k);
    }
    await PendingRunStore(secureStorage: _secure).removeForSessionId(id);
  }

  /// Session mesaj cache'ini yaz (son 200 mesajdan fazlası atılır).
  /// [syncedAt]: cache'in sunucudan eşitlendiği an (ms). null = "şimdi"
  /// (normal tur bitişi / sunucudan çekim — sunucuyla eşdeğer). 0 =
  /// "güvenme, bir sonraki açılışta sunucudan yeniden al" (hata/partial
  /// yol; async run sunucuda devam edebilir).
  Future<void> saveMessages(
    String profileId,
    String sessionId,
    List<Map<String, dynamic>> items, {
    int? syncedAt,
  }) async {
    final capped = items.length > 200 ? items.sublist(items.length - 200) : items;
    final doc = SessionMessages(
      sessionId: sessionId,
      items: capped,
      syncedAt: syncedAt ?? DateTime.now().millisecondsSinceEpoch,
    ).toJson();
    await _secure.write(key: _msgKey(profileId, sessionId), value: jsonEncode(doc));
    logDebug('[STORE] save key=${_msgKey(profileId, sessionId)} items=${capped.length} bytes=${doc['items'].length} syncedAt=${doc['syncedAt']}');
  }

  /// Cache'in sunucudan eşitlendiği an (ms); belge yoksa/alan eksikse 0.
  Future<int> loadSyncedAt(String profileId, String sessionId) async {
    final raw = await _secure.read(key: _msgKey(profileId, sessionId));
    if (raw == null || raw.isEmpty) return 0;
    try {
      return SessionMessages.fromJson(
              (jsonDecode(raw) as Map).cast<String, dynamic>())
          .syncedAt;
    } catch (_) {
      return 0;
    }
  }

  Future<List<Map<String, dynamic>>> loadMessages(
      String profileId, String sessionId) async {
    final raw = await _secure.read(key: _msgKey(profileId, sessionId));
    logDebug('[STORE] load key=${_msgKey(profileId, sessionId)} raw=${raw == null ? "null" : "len=${raw.length}"}');
    if (raw == null || raw.isEmpty) return [];
    try {
      return SessionMessages.fromJson(
              (jsonDecode(raw) as Map).cast<String, dynamic>())
          .items;
    } catch (_) {
      return [];
    }
  }
}
