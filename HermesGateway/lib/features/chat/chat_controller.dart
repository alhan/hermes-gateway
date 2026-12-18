import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/background/background_run_monitor.dart';
import '../../core/api/hermes_client.dart';
import '../../core/api/events.dart';
import '../../core/log.dart';
import '../../core/storage/model_catalog.dart';
import '../../core/storage/pending_run_store.dart';
import '../../core/storage/profile_store.dart';
import '../../core/storage/session_store.dart';
import '../../models/capabilities.dart';
import '../../models/chat.dart';
import '../../models/profile.dart';

/// Tek aktif sohbetin durumu: mesaj listesi, akış durumu, hata.
@immutable
class _KeepRunId {
  const _KeepRunId();
}

const _keepRunId = _KeepRunId();

class ChatState {
  final HermesProfile? profile;
  final String? sessionId;
  final List<ChatMessage> messages;
  final bool busy;
  final String? error;
  final HermesCapabilities? caps;

  /// Seçili model kataloğu girişi (id). null = profil varsayılanı.
  final String? modelKey;

  /// Son run'ın prompt token toplamı (ctx göstergesi; provider'ın
  /// raporladığı usage.input_tokens — DeepSeek'te cache okuması DAHİL).
  final int? lastCtxInput;

  /// true = lastCtxInput tahmini: Σ/N_true + prevCtx ekstrapolasyonu (M-007);
  /// çip "~" ile işaretlenir. Toolsuz run'da tek çağrının Σ'ı kesin değerdir.
  final bool lastCtxEstimated;
  final int? lastOutputTokens;

  /// Son run'ı asıl kimin cevap verdiği (runtime.model).
  final String? lastServedModel;

  /// Aktif run'ın sunucu run_id'si (stop için). null = run yok.
  final String? runId;

  /// capabilities alınamadı — sunucuya bağlanılamadı (ağ kesik/yanlış adres).
  final bool connectFailed;

  const ChatState({
    this.profile,
    this.sessionId,
    this.messages = const [],
    this.busy = false,
    this.error,
    this.caps,
    this.modelKey,
    this.lastCtxInput,
    this.lastCtxEstimated = false,
    this.lastOutputTokens,
    this.lastServedModel,
    this.runId,
    this.connectFailed = false,
  });

  ChatMessage? get lastAssistant => messages.isEmpty ? null : messages.last;

  /// 0.3.19 (async run) — son assistant mesajı sunucuda işleniyorsa
  /// (pending) true: UI "Arka planda işleniyor" bandını gösterir.
  bool get pending =>
      messages.isNotEmpty && messages.last.status == MessageStatus.pending;

  ChatState copyWith({
    HermesProfile? profile,
    String? sessionId,
    List<ChatMessage>? messages,
    bool? busy,
    String? error,
    HermesCapabilities? caps,
    String? modelKey,
    int? lastCtxInput,
    bool? lastCtxEstimated,
    int? lastOutputTokens,
    String? lastServedModel,
    Object? runId = _keepRunId,
    bool? connectFailed,
  }) {
    return ChatState(
      profile: profile ?? this.profile,
      sessionId: sessionId ?? this.sessionId,
      messages: messages ?? this.messages,
      busy: busy ?? this.busy,
      error: error,
      caps: caps ?? this.caps,
      modelKey: modelKey ?? this.modelKey,
      lastCtxInput: lastCtxInput ?? this.lastCtxInput,
      lastCtxEstimated: lastCtxEstimated ?? this.lastCtxEstimated,
      lastOutputTokens: lastOutputTokens ?? this.lastOutputTokens,
      lastServedModel: lastServedModel ?? this.lastServedModel,
      // 21.10 (0.4.0) — runId sentinel: copyWith'ta GEÇİLMEYEN runId eski
      // değerini korur (önceki `runId: runId` her state güncellemesinde
      // runId'yi NULL'a sıfırlıyordu → onay/stop POST'ları "run kimliği
      // yok" hatasıyla ölüyordu). Açık `runId: null` hâlâ temizler.
      runId: identical(runId, _keepRunId) ? this.runId : runId as String?,
      connectFailed: connectFailed ?? this.connectFailed,
    );
  }

  ChatState clear() => const ChatState();
}

class ChatController extends Notifier<ChatState> {
  HermesClient? _client;
  bool _stopRequested = false;

  /// Tur, SSE yerel olarak kesilerek (ekrandan çıkış / app arka planda)
  /// sunucuda devam eden bir async run'a dönüştürüldü (0.3.19).
  bool _detachedRun = false;

  /// Son run.completed/failed'in ham usage.input_tokens'i (Σ tam prompt) —
  /// stream sonrası transcript refinansı için (_sendViaRun, M-007).
  int? _lastRunInputTokens;

  /// Aktif istemci (attach sonrası dolu). UI, fetchFile gibi tek seferlik
  /// istekler için kullanır; null ise henüz bağlanılmamış.
  HermesClient? get client => _client;

  /// 0.8.0 — şu an bağlı session kimliği: yeni oturumda widget.sessionId
  /// null kalır, gerçek id (conv-*) ilk gönderimde doğar; oda/focus kancası
  /// (sendMonitorFocus) bunu kullanır.
  String? get currentSessionId => state.sessionId;

  @override
  ChatState build() => const ChatState();

  /// Profile bağlanır. capabilities alınamazsa (ağ kesik/yanlış adres)
  /// `connectFailed` state'e yazılır ve `false` döner; UI "Yeniden dene"
  /// gösterir (1.4). capabilities'ta 1 otomatik retry (geçici kopma).
  Future<bool> attach(
    HermesProfile profile,
    String apiKey,
    String? sessionId, {
    String fileServerKey = '',
  }) async {
    final client = HermesClient(
      baseUrl: profile.baseUrl,
      apiKey: apiKey,
      model: profile.model,
      fileServerUrl: profile.fileServerUrl,
      fileServerKey: fileServerKey,
    );
    _client = client;
    state = state.clear().copyWith(profile: profile, sessionId: sessionId);
    HermesCapabilities? caps;
    for (var attempt = 0; attempt < 2 && caps == null; attempt++) {
      try {
        caps = await client.capabilities();
      } catch (_) {
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 700));
        }
      }
    }
    if (caps == null) {
      state = state.copyWith(
        connectFailed: true,
        error: 'Sunucuya bağlanılamadı. Adres/Tailscale kontrol edin.',
      );
      return false;
    }
    state = state.copyWith(caps: caps, connectFailed: false);
    return true;
  }

  /// 21.10 (0.4.0) — manuel bağlantı yenile (Tailscale drop/reconnect):
  /// yeniden attach (taze capabilities) + session'ı yeniden restore et.
  /// UI sonuçla snackbar gösterir; busy iken çağrılmaz (UI engeller).
  Future<bool> reconnect() async {
    final profile = state.profile;
    if (profile == null || state.busy) return false;
    final key = await ref.read(profileStoreProvider).apiKeyFor(profile.id);
    if (key == null) return false;
    final fileKey =
        await ref.read(profileStoreProvider).fileKeyFor(profile.id) ?? '';
    final ok = await attach(
      profile,
      key,
      state.sessionId,
      fileServerKey: fileKey,
    );
    if (ok && state.sessionId != null) {
      await restoreSession(state.sessionId!);
      await restoreMessages(state.sessionId!);
    }
    return ok;
  }

  /// Ekrandan çıkış / app arka plana geçiş: SSE yerel olarak kesilir,
  /// run sunucuda DEVAM EDER (0.3.19 — async run; G1: çıkış artık run'ı
  /// durdurmaz). Tur sonundaki cache yazımı `syncedAt=0` ile yapılır →
  /// bir sonraki açılışta sunucu transcript'i yeniden alınır.
  void detach() {
    if (state.runId != null) {
      _detachedRun = true;
    }
    _client?.requestStreamCancel();
    _client = null;
    state = state.copyWith(busy: false, error: null, connectFailed: false);
  }

  /// Session'dan devam: mevcut model seçimi ve ctx değerini geri yükle.
  /// 0.3.14 — index kaydı eksik/bozuksa (eski bug'lı cache'lerden) sunucu
  /// session meta'sından backfill yapılır ve index düzeltilir: hem home
  /// satırı hem bu ekrandaki model/ctx chip'leri dolar.
  Future<void> restoreSession(String sessionId) async {
    final profile = state.profile;
    if (profile == null) return;
    final sessStore = ref.read(sessionStoreProvider);
    final sess = await sessStore.forProfile(profile.id);
    final s = sess.where((x) => x.id == sessionId).firstOrNull;
    if (s == null ||
        s.lastCtxInput == null ||
        (s.lastModel == null && s.lastServedModel == null)) {
      final key = await ref.read(profileStoreProvider).apiKeyFor(profile.id);
      if (key != null) {
        final detail = await HermesClient(
          baseUrl: profile.baseUrl,
          apiKey: key,
        ).sessionDetail(sessionId);
        if (detail != null) {
          final ctx = (detail['input_tokens'] as num?)?.toInt();
          final out = (detail['output_tokens'] as num?)?.toInt();
          final served = detail['model'] is String
              ? (detail['model'] as String)
              : null;
          if (s != null && (ctx != null || served != null)) {
            await sessStore.touch(
              profile.id,
              sessionId,
              lastCtxInput: ctx,
              lastCtxEstimated: true,
              lastOutputTokens: out,
              lastServedModel: served,
            );
          }
          if (ctx != null) {
            // Sunucu toplamı: oturumda tool döngüsü olup olmadığı app
            // tarafında bilinemez → '~' ile işaretli (M-005).
            state = state.copyWith(lastCtxInput: ctx, lastCtxEstimated: true);
          }
          if (out != null) {
            state = state.copyWith(lastOutputTokens: out);
          }
          if (served != null) {
            state = state.copyWith(lastServedModel: served);
          }
          return;
        }
      }
    }
    if (s != null) {
      state = state.copyWith(
        modelKey: s.lastModel,
        lastCtxInput: s.lastCtxInput,
        lastCtxEstimated: s.lastCtxEstimated,
        lastOutputTokens: s.lastOutputTokens,
        lastServedModel: s.lastServedModel,
      );
    }
  }

  /// Cihaz cache'inden session mesajlarını geri yükle.
  /// 0.3.19 (async run) — cache DOLU olsa bile: (1) askıda pending run
  /// varsa durumu çöz (tamamlandıysa sunucu transcript'ini çek), (2)
  /// sunucu `last_active` cache'in `syncedAt`'inden yeni ise transcript'i
  /// yeniden al (G3: tamamlanan async yanıt UI'a iner).
  Future<void> restoreMessages(String sessionId) async {
    final profile = state.profile;
    if (profile == null) return;
    final sessStore = ref.read(sessionStoreProvider);
    var items = await sessStore.loadMessages(profile.id, sessionId);
    logDebug('[RST] cache items=${items.length}');
    int syncedAt = 0;
    if (items.isEmpty) {
      items = await _fetchServerMessages(profile, sessionId);
      logDebug('[RST] server items=${items.length}');
      syncedAt = DateTime.now().millisecondsSinceEpoch;
    }
    if (items.isNotEmpty) {
      await sessStore.saveMessages(
        profile.id,
        sessionId,
        items,
        syncedAt: syncedAt,
      );
    }
    if (await _pendingRunFor(sessionId) != null) {
      // Askıda run: tamamlanmadıysa yerel görünüm + pending durumu,
      // tamamlandıysa syncPending sunucu transcript'ini çekip cache'i
      // değiştirir (önceki satırdaki cache yeniden yazımıyla çakışmaz —
      // o, pending varken yalnız `syncedAt=0` ile yapılır).
      await syncPending();
    } else if (items.isNotEmpty) {
      // Yeniden al gerekebilir mi? (askıda run yok, cache var)
      final st = await sessStore.loadSyncedAt(profile.id, sessionId);
      if (st == 0 || (await _serverNewerThan(profile, sessionId, st))) {
        final fresh = await _fetchServerMessages(profile, sessionId);
        if (fresh.isNotEmpty) {
          items = fresh;
          syncedAt = DateTime.now().millisecondsSinceEpoch;
          await sessStore.saveMessages(
            profile.id,
            sessionId,
            items,
            syncedAt: syncedAt,
          );
        }
      }
    }
    if (items.isEmpty) {
      logDebug('[RST] no items — screen stays empty');
      return;
    }
    logDebug('[RST] applying ${items.length} items to state');
    final msgs = _itemsToMessages(items);
    // Askıda run hâlâ bitmediyse son assistant mesajı pending durumda
    // kalsın (spinner + "sunucuda işleniyor" bandı).
    if (await _pendingRunFor(sessionId) != null &&
        msgs.isNotEmpty &&
        !msgs.last.isUser) {
      msgs.last.status = MessageStatus.pending;
    }
    state = state.copyWith(messages: msgs);
    // 21.10 (0.4.0) — app onay BEKLERKEN kapatıldıysa: syncPending'in
    // yukarıdaki geçişi mesajlar state'e oturmadan çalıştı; kartı şimdi
    // kur (tek status poll).
    if (await _pendingRunFor(sessionId) != null) {
      await _refreshWaitingApproval(sessionId);
    }
  }

  /// Cache/sunucu item listesini ChatMessage listesine çevirir (0.3.19 —
  /// restoreMessages ile paylaşılan gövde; state'e UYGULAMAZ).
  List<ChatMessage> _itemsToMessages(List<Map<String, dynamic>> items) => [
    for (final it in items)
      ChatMessage(
        role: it['role'] == 'user' ? MessageRole.user : MessageRole.assistant,
        content: it['content']?.toString() ?? '',
        reasoning: it['reasoning']?.toString(),
        tools: [
          for (final t in (it['tools'] as List? ?? const []))
            ToolStep(
              name: (t as Map)['name']?.toString() ?? '',
              argsPreview: (t['argsPreview'] as String?),
              resultPreview: (t['resultPreview'] as String?),
              durationSec: (t['durationSec'] as num?)?.toDouble(),
              done: (t['done'] as bool?) ?? true,
              error: (t['error'] as bool?) ?? false,
            ),
        ],
        timestamp: (it['timestamp'] as num?)?.toInt(),
        status: MessageStatus.complete,
      ),
  ];

  /// Sunucu transcript'i, cache'ten yeni mi? (`last_active` (s) >
  /// [syncedAt] (ms) + 2 sn skew toleransı — app kapalıyken biten run'ın
  /// son assistant satırı birkaç saniye sonra yazılır). NOT: session
  /// DETAIL endpoint'i `last_active`'u döndürmüyor (null) — LİSTE
  /// endpoint'i dönüyor (canlı doğrulama 10.10).
  Future<bool> _serverNewerThan(
    HermesProfile profile,
    String sessionId,
    int syncedAt,
  ) async {
    try {
      final key = await ref.read(profileStoreProvider).apiKeyFor(profile.id);
      if (key == null) return false;
      final client = HermesClient(baseUrl: profile.baseUrl, apiKey: key);
      final rows = await client.listServerSessions(limit: 50);
      final row = rows.where((r) => r['id'] == sessionId).firstOrNull;
      final la = row?['last_active'];
      if (la is num) {
        final laMs = (la * 1000).round();
        return laMs > syncedAt + 2000;
      }
    } catch (_) {}
    return false;
  }

  /// Bu session için askıda pending run var mı? (null = yok).
  Future<PendingRun?> _pendingRunFor(String sessionId) async {
    final profile = state.profile;
    if (profile == null) return null;
    return await ref
        .read(pendingRunStoreProvider)
        .forSession(profile.id, sessionId);
  }

  void selectModel(String? modelKey) {
    state = state.copyWith(modelKey: modelKey);
  }

  Future<ModelEntry?> _entryFor(String? key) async {
    if (key == null) return null;
    final list = await ref.read(modelCatalogProvider).list();
    return list.where((e) => e.id == key).firstOrNull;
  }

  /// Sunucu transcript'i, cache formatına haritala
  /// (GET /api/sessions/{id}/messages). Tool satırları atlanır; tool adı
  /// chip olarak taşınır. Hata/erişim yoksa boş liste (UI boş kalır,
  /// eskisi gibi).
  /// 21.10 (0.4.0) — detay popup verisi restore'da da dolar: tool satırı
  /// content'ı (ilk 500 kr) `resultPreview`, bir önceki assistant
  /// satırının tool_calls arguments'ü (ilk 300 kr) `argsPreview` olur.
  Future<List<Map<String, dynamic>>> _fetchServerMessages(
    HermesProfile profile,
    String sessionId,
  ) async {
    try {
      final key = await ref.read(profileStoreProvider).apiKeyFor(profile.id);
      if (key == null) return const [];
      final client = HermesClient(baseUrl: profile.baseUrl, apiKey: key);
      final rows = await client.sessionMessages(sessionId);
      final out = <Map<String, dynamic>>[];
      for (final r in rows) {
        final role = r['role']?.toString() ?? '';
        final content = r['content']?.toString() ?? '';
        if (role == 'tool') {
          // Tool adını önceki assistant mesajının tools listesine ekle.
          if (out.isNotEmpty) {
            final prev = out.last;
            final tools = (prev['tools'] as List? ?? const [])
                .map((t) => t as Map<String, dynamic>)
                .toList();
            final name = r['tool_name']?.toString();
            if (name != null && name.isNotEmpty) {
              final argsByName = prev['argsByName'] as Map?;
              tools.add({
                'name': name,
                'done': true,
                'error': false,
                'argsPreview': argsByName?[name],
                'resultPreview': content.length > 500
                    ? content.substring(0, 500)
                    : content,
              });
              prev['tools'] = tools;
            }
          }
          continue;
        }
        // 0.3.12 — BOŞ assistant satırı tool_calls taşıyorsa ATILMAZ:
        // "görünen metni olmayan, düşünce + tool" turu (ör. write_file'dan
        // önceki tur). Atılırsa arkadaki tool chip'i out.last'te USER
        // balonuna bağlanır (01.10 bulgusu) ve o turun reasoning'i kaybolur.
        // 21.10 — argsByName: tool_calls arguments'leri, sonraki tool
        // satırına argsPreview olarak taşınır (ad bazlı, ilk 300 kr).
        final argsByName = _argsByName(r['tool_calls']);
        final reasoning = (r['reasoning_content'] ?? r['reasoning'])
            ?.toString();
        // M-003 — ardışık assistant satırları tek balonda birleştir: tur = tek
        // balon, chip'ler aynı Wrap'te yan yana (canlı akışla aynı şekil).
        // Eskiden her satır ayrı balon oluyordu → yeniden açılışta alt alta.
        if (role == 'assistant' &&
            out.isNotEmpty &&
            out.last['role'] == 'assistant') {
          final prev = out.last;
          final prevContent = prev['content']?.toString() ?? '';
          if (content.isNotEmpty) {
            prev['content'] = prevContent.isEmpty
                ? content
                : '$prevContent\n\n$content';
          }
          if (reasoning != null && reasoning.isNotEmpty) {
            final prevR = prev['reasoning']?.toString();
            prev['reasoning'] = (prevR == null || prevR.isEmpty)
                ? reasoning
                : '$prevR\n\n$reasoning';
          }
          if (argsByName != null) prev['argsByName'] = argsByName;
          continue;
        }
        if (role == 'assistant' && content.isEmpty && r['tool_calls'] == null) {
          continue;
        }
        out.add({
          'role': role == 'user' ? 'user' : 'assistant',
          'content': content,
          'reasoning': reasoning,
          'tools': const <Map<String, dynamic>>[],
          'argsByName': argsByName,
          'timestamp': ((r['timestamp'] as num?) ?? 0) * 1000,
        });
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// M-007 — run'ın transcript segmenti (son user satırından sonraki satırlar):
  /// N_true = gerçek LLM çağrı sayısı (assistant satırları — paralel tool
  /// çağrıları toolCount'un aksine şişirmez) + segment karakter sayısı.
  Future<(int, int)?> _runSegmentStats(
    HermesClient client,
    String sessionId,
  ) async {
    try {
      final rows = await client.sessionMessages(sessionId);
      var start = 0;
      for (var i = rows.length - 1; i >= 0; i--) {
        if (rows[i]['role']?.toString() == 'user') {
          start = i + 1;
          break;
        }
      }
      var n = 0;
      var chars = 0;
      for (var i = start; i < rows.length; i++) {
        if (rows[i]['role']?.toString() == 'assistant') n++;
        final c = rows[i]['content'];
        if (c is String) chars += c.length;
      }
      return (n, chars);
    } catch (_) {
      return null;
    }
  }

  /// M-007 — tool'lu run için inceltılmış ctx (Opus E3; sabit B gerektirmez):
  /// mean = Σ/N_true; lineel büyüme ekstrapolasyonu ctx = max(mean, 2×mean −
  /// prevCtx) — prevCtx ≈ bu run'ın ilk çağrı prompt'u (B + H_0 gömülü).
  /// prevCtx yoksa mean + segment chars/8. Gerçek veride doğrulandı:
  /// gen4 122.4k (−4%), gen2 29.9k (+9%) — eski Σ/28 formülü 24.2k (−80%).
  Future<int?> _refineCtxFromTranscript(
    HermesClient client,
    String sessionId,
    int? inputSum,
    int? prevCtx,
  ) async {
    if (inputSum == null) return null;
    final stats = await _runSegmentStats(client, sessionId);
    if (stats == null) return null;
    final (nRaw, segChars) = stats;
    final mean = inputSum / (nRaw < 1 ? 1 : nRaw);
    if (prevCtx != null) {
      final extrap = 2 * mean - prevCtx;
      return (extrap > mean ? extrap : mean).round();
    }
    return (mean + segChars / 8).round();
  }

  /// tool_calls listesinden ad→argüman-özet haritası (21.10). Hem
  /// `{name, arguments}` hem OpenAI `{function: {name, arguments}}`
  /// biçimini okur; argüman string ya da map olabilir.
  Map<String, String>? _argsByName(dynamic toolCalls) {
    if (toolCalls is! List || toolCalls.isEmpty) return null;
    final m = <String, String>{};
    for (final tc in toolCalls) {
      if (tc is! Map) continue;
      final fn = tc['function'] is Map ? (tc['function'] as Map) : tc;
      final name = fn['name']?.toString();
      if (name == null || name.isEmpty) continue;
      var args = fn['arguments'];
      if (args is Map) {
        try {
          args = jsonEncode(args);
        } catch (_) {
          continue;
        }
      }
      if (args is String && args.isNotEmpty) {
        m.putIfAbsent(
          name,
          () => args.length > 300 ? '${args.substring(0, 300)}…' : args,
        );
      }
    }
    return m.isEmpty ? null : m;
  }

  /// Kullanıcı mesajı gönderir; runs API varsa onu, yoksa chat completions
  /// fallback'ini kullanır. Akış olaylarını mesaja yazar.
  Future<void> send(String text) async {
    final client = _client;
    final profile = state.profile;
    if (client == null || profile == null || state.busy) return;
    // 0.3.19 Q2a — bu session'da henüz bitmemiş sunucu run'ı varsa
    // ikinci mesaj GÖNDERİLMEZ (tur-lease çakışması); dürüst uyarı.
    if (state.sessionId != null &&
        await ref
                .read(pendingRunStoreProvider)
                .forSession(profile.id, state.sessionId!) !=
            null) {
      state = state.copyWith(
        error: 'Önceki mesaj hâlâ sunucuda işleniyor — bitmesini bekleyin.',
      );
      return;
    }
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    final userMsg = ChatMessage(role: MessageRole.user, content: trimmed);
    final assistantMsg = ChatMessage(
      role: MessageRole.assistant,
      content: '',
      status: MessageStatus.sending,
    );
    state = state.copyWith(
      busy: true,
      error: null,
      runId: null,
      messages: [...state.messages, userMsg, assistantMsg],
    );

    // Session başlığını ilk kullanıcı mesajından koy.
    final sessionId = state.sessionId ?? _newSessionId();
    final sessStore = ref.read(sessionStoreProvider);
    final title = trimmed.length > 40
        ? '${trimmed.substring(0, 40)}…'
        : trimmed;
    await sessStore.upsert(
      Session(
        id: sessionId,
        profileId: profile.id,
        title: title,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        lastMessageAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    state = state.copyWith(sessionId: sessionId);

    final entry = await _entryFor(state.modelKey);
    _detachedRun = false;
    await _runTurn(client, assistantMsg, trimmed, sessionId, entry);
  }

  /// Hata sonrası: son kullanıcı mesajını tekrar gönderir (2.3 — retry).
  /// Son assistant mesajı (hata balonu) silinir, aynı session_id ile
  /// yeniden run başlar.
  Future<void> retryLast() async {
    final client = _client;
    final profile = state.profile;
    if (client == null || profile == null || state.busy) return;
    final sid = state.sessionId;
    if (sid == null) return;
    // Q2a — uçuşta sunucu run'ı varken yeniden deneme de kapalı.
    if (await ref.read(pendingRunStoreProvider).forSession(profile.id, sid) !=
        null) {
      return;
    }

    String? userText;
    for (final m in state.messages.reversed) {
      if (m.role == MessageRole.user) {
        userText = m.content;
        break;
      }
    }
    if (userText == null || userText.trim().isEmpty) return;

    final msgs = [...state.messages];
    if (msgs.isNotEmpty && msgs.last.role == MessageRole.assistant) {
      msgs.removeLast();
    }
    final assistantMsg = ChatMessage(
      role: MessageRole.assistant,
      content: '',
      status: MessageStatus.sending,
    );
    state = state.copyWith(
      busy: true,
      error: null,
      runId: null,
      messages: [...msgs, assistantMsg],
    );
    final entry = await _entryFor(state.modelKey);
    _detachedRun = false;
    await _runTurn(client, assistantMsg, userText.trim(), sid, entry);
  }

  /// Tek bir turu çalıştırır (runs veya fallback) + hata/cache kuralı:
  /// error turda yarım assistant içeriği cache'e YAZILMAZ (1.3); yalnız
  /// kullanıcı mesajına kadar olan kısım kalır, hata metni balonda durur.
  Future<void> _runTurn(
    HermesClient client,
    ChatMessage assistantMsg,
    String input,
    String sessionId,
    ModelEntry? entry,
  ) async {
    final profile = state.profile!;
    final sessStore = ref.read(sessionStoreProvider);
    _stopRequested = false;
    _detachedRun = false;
    bool ok = false;
    final startedAt = DateTime.now().millisecondsSinceEpoch;
    try {
      if (state.caps?.supportsRuns ?? false) {
        await _sendViaRun(client, assistantMsg, input, sessionId, entry);
        if (_detachedRun) {
          // SSE yerel kesildi; run sunucuda devam ediyor → mesaj
          // pending'de kalır (_sendViaRun kuyruğunda ayarlandı).
          ok = true;
        } else {
          assistantMsg.status = MessageStatus.complete;
          ok = true;
          if (_stopRequested && assistantMsg.content.isNotEmpty) {
            assistantMsg.content =
                '${assistantMsg.content}\n\n⏹ Durduruldu (run tam bitmedi).';
          }
          // 0.8.0 — run app arka plandayken SSE üzerinden bitti: record bu
          // turun sonunda temizlenir, monitor geçişi GÖREMEZ → burada bildir
          // (kullanıcı o oturumun chat ekranındaysa ve app ön plandaysa
          // bastırılır). run.failed event'i geldiysse 'failed' metniyle.
          // Kullanıcı kendi durdırdıysa bildirim yok.
          final rid = state.runId;
          if (rid != null && !_stopRequested) {
            final err = assistantMsg.errorText;
            notifyRunFinishedLocally(
              profileId: profile.id,
              sessionId: sessionId,
              runId: rid,
              status: (err == null || err.isEmpty) ? 'completed' : 'failed',
            );
          }
        }
      } else {
        await _sendViaChat(client, assistantMsg, input, sessionId);
        assistantMsg.status = MessageStatus.complete;
        ok = true;
      }
    } on HermesApiException catch (e) {
      assistantMsg.status = MessageStatus.error;
      assistantMsg.errorText = e.message;
      state = state.copyWith(
        error: e.isAuth
            ? 'Anahtar geçersiz — profili düzenleyin.'
            : (e.isRateLimit
                  ? 'Hız sınırı aşıldı — biraz sonra tekrar deneyin.'
                  : e.message),
        runId: null,
      );
    } catch (e) {
      // 0.3.19 — ağ/istemci hatası (SSE kopması da buraya düşer).
      // run zaten açıldıysa (runId dolu) sunucuda SÜRER → pending kalır.
      if (state.runId == null) {
        assistantMsg.status = MessageStatus.error;
        assistantMsg.errorText = e.toString();
      } else {
        assistantMsg.status = MessageStatus.pending;
        assistantMsg.errorText = null;
      }
      state = state.copyWith(error: e.toString(), runId: null);
    }
    // 0.3.19 — run açıldıysa ve tur "sunucuda devam ediyor" olarak
    // sonuçlandıysa (yerel akış kesildi / hata) pending kaydını KORU:
    // runId dolu + akış bitmemiş = server-side run aktif.
    final inFlight = state.runId != null && (!ok || _detachedRun);
    if (inFlight) {
      final store = ref.read(pendingRunStoreProvider);
      await store.upsert(
        PendingRun(
          profileId: profile.id,
          sessionId: sessionId,
          runId: state.runId!,
          model: state.modelKey ?? profile.model,
          createdAt: startedAt,
        ),
      );
      assistantMsg.status = MessageStatus.pending;
    } else {
      await ref
          .read(pendingRunStoreProvider)
          .removeForSession(profile.id, sessionId);
    }
    state = state.copyWith(
      busy: false,
      runId: null,
      messages: [...state.messages],
    );

    // Cache yazımı: error turda son assistant mesajı içeriği VARSA korunur
    // (2026-09-29: yarım yanıt kaybolmasın; sunucu transcript'i sonraki
    // açılışta tam sürümü verirken cache en azından görüleni tutar).
    // 0.3.19 — run sunucuda devam ediyorsa syncedAt=0: cache'e güvenme,
    // bir sonraki açılışta transcript'i yeniden al.
    final lastMsg = state.messages.isNotEmpty ? state.messages.last : null;
    final toCache =
        ok ||
            (lastMsg != null &&
                lastMsg.role == MessageRole.assistant &&
                lastMsg.content.isNotEmpty)
        ? state.messages
        : state.messages.sublist(0, state.messages.length - 1);
    logDebug(
      '[CACHE] ok=$ok last=${lastMsg?.role} lastContentLen=${lastMsg?.content.length} msgs=${state.messages.length} toCache=${toCache.length} inFlight=$inFlight',
    );
    await sessStore.saveMessages(
      profile.id,
      sessionId,
      _messagesForCache(toCache),
      syncedAt: inFlight ? 0 : DateTime.now().millisecondsSinceEpoch,
    );
    await sessStore.touch(
      profile.id,
      sessionId,
      lastModel: state.modelKey,
      lastCtxInput: state.lastCtxInput,
      lastCtxEstimated: state.lastCtxEstimated,
      lastOutputTokens: state.lastOutputTokens,
      lastServedModel: state.lastServedModel,
    );
  }

  List<Map<String, dynamic>> _messagesForCache(List<ChatMessage> msgs) => [
    for (final m in msgs)
      <String, dynamic>{
        'role': m.role == MessageRole.user ? 'user' : 'assistant',
        'content': m.content,
        'reasoning': m.reasoning,
        'tools': [
          for (final t in m.tools)
            {
              'name': t.name,
              'done': t.done,
              'error': t.error,
              'argsPreview': t.argsPreview,
              'resultPreview': t.resultPreview,
              'durationSec': t.durationSec,
            },
        ],
        'timestamp': m.timestamp,
      },
  ];

  Future<void> _sendViaRun(
    HermesClient client,
    ChatMessage m,
    String input,
    String sessionId,
    ModelEntry? entry,
  ) async {
    // M-007 — prevCtx: önceki run'ın ctx'i ≈ bu run'ın ilk çağrı prompt'u
    // (lineel büyüme ekstrapolasyonunun çapası; B + H_0 içinde gömülü).
    final prevCtx = state.lastCtxInput;
    _lastRunInputTokens = null;
    final runId = await client.createRun(
      input: input,
      conversation: sessionId,
      sessionId: sessionId,
      idempotencyKey: _uuid(),
      model: entry?.model,
      provider: entry?.provider,
    );
    state = state.copyWith(runId: runId);
    // 0.8.0 — danışmanlık E: record 202'de yazılır (detach'te değil):
    // monitor başlangıçtan itibaren izler; process kill'de record hayatta
    // kalır → app kapalıyken tamamlanan run için bildirim çalışır. Normal
    // tamamlanmada tur sonu removeForSession temizler; detach/hata yolunda
    // aynı runId üzerine (idempotent) yazılır.
    await ref
        .read(pendingRunStoreProvider)
        .upsert(
          PendingRun(
            profileId: state.profile!.id,
            sessionId: sessionId,
            runId: runId,
            model: state.modelKey ?? state.profile!.model,
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
    // Ön plandan çağrılmalı (Android 12+ FGS arka plandan başlatmayı
    // yasaklar); fire-and-forget — akışı bloklamaz, hatalar içeride yakalanır.
    ensureRunMonitor(focusSessionId: sessionId);
    m.status = MessageStatus.streaming;
    await client.streamRunEvents(runId, onEvent: (e) => _applyRunEvent(m, e));
    // M-007 — tool'lu run: ctx'i stream sonrası transcript'ten incelt
    // (N_true = gerçek LLM çağrı sayısı + prevCtx ekstrapolasyonu; tek HTTP).
    // Detach/başarısızlıkta geçici Σ/(toolCount+1) değeri kalır.
    if (!_detachedRun && m.tools.isNotEmpty) {
      final refined = await _refineCtxFromTranscript(
        client,
        sessionId,
        _lastRunInputTokens,
        prevCtx,
      );
      if (refined != null) {
        state = state.copyWith(lastCtxInput: refined, lastCtxEstimated: true);
      }
    }
    // 0.3.19 — akış yerel olarak KESİLDİYSE (detach: ekrandan çıkış / app
    // arka planda) sunucuda run SÜRER: tur "tamam" sayılır (SSE clean
    // döndüğü için ok=true olurdu), pending kaydı YAZILIR ve son mesaj
    // "sunucuda işleniyor" durumuna geçer.
    if (_detachedRun) {
      m.status = MessageStatus.pending;
      if (m.content.isNotEmpty) {
        m.content = '${m.content}\n\n⏳ Run sunucuda devam ediyor…';
      }
      state = state.copyWith(runId: runId);
    }
  }

  void _applyRunEvent(ChatMessage m, RunEvent e) {
    logDebug(
      '[EVT] type=${e.type} text=${e.text == null ? "null" : "len=${e.text!.length} head=${e.text!.substring(0, e.text!.length > 40 ? 40 : e.text!.length)}"} tool=${e.tool}',
    );
    if (e.text != null && e.text!.isNotEmpty) {
      switch (e.type) {
        case 'message.delta':
          m.content += e.text!;
          break;
        case 'message.interim':
          // 0.3.12 — interim = tur ortası GÖRÜNEN commentary (düşünce DEĞİL);
          // düşünce bloğuna karışması eski "çıktının aynısı" bulgusuydu.
          // already_streamed ise delta'lardan zaten geldi → ekleme; yoksa
          // gövdeye ekle.
          if (e.raw['already_streamed'] != true) {
            m.content = m.content.isEmpty
                ? e.text!
                : '${m.content}\n\n${e.text}';
          }
          break;
        case 'reasoning.available':
        case 'reasoning.delta':
          m.reasoning = (m.reasoning ?? '') + e.text!;
          break;
        case 'run.completed':
          // output, delta'ların toplamıyla aynıysa ezme; yoksa ayarla.
          if (e.text!.isNotEmpty && m.content.isEmpty) {
            m.content = e.text!;
          }
          break;
        case 'run.failed':
          // Hata metnini balonda tut (delta toplamı varsa onu koru).
          m.errorText = e.text!;
          break;
        case 'run.cancelled':
        case 'run.interrupted':
          // Stop sonrası sunucu tarafından bitirildi; içerik korunur.
          break;
        default:
          break;
      }
    } else if (e.type == 'run.failed') {
      m.errorText = 'run failed';
    }
    if (e.type == 'run.completed' || e.type == 'run.failed') {
      _applyUsage(e.raw, m.tools.length);
    }
    if (e.tool != null) {
      final existing = m.tools.indexWhere((t) => t.name == e.tool && !t.done);
      if (e.type == 'tool.started') {
        m.tools.add(
          ToolStep(name: e.tool!, argsPreview: e.raw['preview']?.toString()),
        );
      } else {
        // tool.completed — 21.10: sonuç özeti (≤500 kr) + süre (saniye).
        final resPreview = e.raw['preview']?.toString();
        final dur = (e.raw['duration'] as num?)?.toDouble();
        if (existing >= 0) {
          m.tools[existing] = m.tools[existing].copyWith(
            done: true,
            error: e.error ?? false,
            resultPreview: resPreview,
            durationSec: dur,
          );
        } else {
          m.tools.add(
            ToolStep(
              name: e.tool!,
              done: true,
              error: e.error ?? false,
              resultPreview: resPreview,
              durationSec: dur,
            ),
          );
        }
      }
    }
    // 21.10 (0.4.0) — run onayı: kart bu turun assistant mesajına oturur.
    if (e.type == 'approval.request' && e.raw['approval'] is Map) {
      m.approval = (e.raw['approval'] as Map).cast<String, dynamic>();
    } else if (e.type == 'approval.responded' &&
        e.raw['choice'] is String &&
        m.approval != null) {
      m.approvalChoice = e.raw['choice'] as String;
    }
    state = state.copyWith(messages: [...state.messages]);
  }

  /// run.completed/failed'ın `usage` + `runtime` alanlarını state'e yazar.
  /// ctx (M-007): toolsuz run'da kesin (tek çağrının Σ'ı); tool'lu run'da
  /// geçici Σ/(toolCount+1) — stream sonrası _refineCtxFromTranscript
  /// inceltir. cache_read_tokens wire'da YOK (usage 3 alanlı).
  void _applyUsage(Map<String, dynamic> raw, int toolCount) {
    final usage = raw['usage'];
    int? ctxIn;
    int? outTok;
    if (usage is Map) {
      final t = usage['input_tokens'];
      if (t is num) ctxIn = t.toInt();
      final o = usage['output_tokens'];
      if (o is num) outTok = o.toInt();
    }
    if (ctxIn != null) _lastRunInputTokens = ctxIn;
    if (ctxIn != null || outTok != null) {
      int? ctxVal;
      bool? est;
      if (ctxIn != null) {
        if (toolCount > 0) {
          ctxVal = (ctxIn / (toolCount + 1)).round();
          est = true;
        } else {
          ctxVal = ctxIn;
          est = false;
        }
      }
      state = state.copyWith(
        lastCtxInput: ctxVal ?? state.lastCtxInput,
        lastCtxEstimated: est ?? state.lastCtxEstimated,
        lastOutputTokens: outTok ?? state.lastOutputTokens,
      );
    }
    String? served;
    final runtime = raw['runtime'];
    if (runtime is Map && runtime['model'] is String) {
      served = runtime['model'] as String;
    }
    if (served != null) {
      state = state.copyWith(lastServedModel: served);
    }
  }

  Future<void> _sendViaChat(
    HermesClient client,
    ChatMessage m,
    String input,
    String sessionId,
  ) async {
    m.status = MessageStatus.streaming;
    // state.messages zaten yeni user mesajını ve boş assistant placeholder'ı
    // içerir; history'yi onlardan kur, son boş assistant'ı at.
    final history = <Map<String, String>>[
      for (final pm in state.messages)
        if ((pm.role == MessageRole.user && pm.content.isNotEmpty) ||
            (pm.role == MessageRole.assistant && pm.content.isNotEmpty))
          {
            'role': pm.role == MessageRole.user ? 'user' : 'assistant',
            'content': pm.content,
          },
    ];
    // Arka arkaya aynı role tekrarları OpenAI'yi kırar; güvenli sıra:
    // kullanıcı mesajı son olmalı.
    if (history.isEmpty || history.last['role'] != 'user') {
      history.add({'role': 'user', 'content': input});
    }

    await client.chatStream(
      history,
      sessionId: sessionId,
      onChunk: (c) => m.content += c,
      onReasoning: (r) => m.reasoning = (m.reasoning ?? '') + r,
    );
  }

  /// Uygulama resume'unda / açıkken periyodik: askındaki pending run'ları
  /// sunucudan senkronla (0.3.19 — async run planı F3).
  /// - terminal (completed) → sunucu transcript'ini çek, cache'i DEĞİŞTİR,
  ///   index'i (model/ctx/out) güncelle, pending kaydı sil, UI'a uygula.
  /// - terminal (failed/interrupted/cancelled) → hata balonu + pending sil.
  /// - running → durum güncelle (UI poll rozetini göstermeye devam eder).
  /// Yalnız akşın açık olduğu session'ın state'ine dokunur; diğer
  /// session'lar diskte senkronlanır (bir sonraki açılışta görünür).
  Future<void> syncPending() async {
    final profile = state.profile;
    if (profile == null) return;
    final pstore = ref.read(pendingRunStoreProvider);
    final sessStore = ref.read(sessionStoreProvider);
    final runs = await pstore.list();
    if (runs.isEmpty) return;
    String? key;
    try {
      key = await ref.read(profileStoreProvider).apiKeyFor(profile.id);
    } catch (_) {
      return;
    }
    if (key == null) return;
    final client = HermesClient(baseUrl: profile.baseUrl, apiKey: key);
    for (final run in runs) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      // Sunucu status'u 1 saat in-memory + 24 sa SQLite; çok eski kayıt
      // 404'e düşer → transcript-fallback (askıda son user satırı).
      final stale = nowMs - run.createdAt > 25 * 3600 * 1000;
      Map<String, dynamic>? st;
      if (!stale) {
        try {
          st = await client.runStatus(run.runId);
        } on HermesApiException catch (e) {
          if (e.statusCode != 404) continue; // ağ/401/429: bu turda atla
        }
      }
      final status =
          (st?['status'] as String?) ??
          run.lastStatus ??
          (stale ? 'unknown' : 'unknown');
      if (status == 'completed') {
        final items = await _fetchServerMessages(profile, run.sessionId);
        await pstore.remove(run.runId);
        if (items.isEmpty) continue;
        await sessStore.saveMessages(
          profile.id,
          run.sessionId,
          items,
          syncedAt: DateTime.now().millisecondsSinceEpoch,
        );
        _applyPendingMeta(client, run, st, sessStore, items);
        if (run.sessionId == state.sessionId) {
          state = state.copyWith(
            messages: _itemsToMessages(items),
            error: null,
            runId: null,
          );
        }
      } else if (status == 'failed' ||
          status == 'interrupted' ||
          status == 'cancelled') {
        await pstore.remove(run.runId);
        if (run.sessionId == state.sessionId) {
          _markLastPendingFailed(status);
        }
      } else if (status == 'waiting_for_approval') {
        // 21.10 (0.4.0) — run kullanıcı onayı bekliyor; KAYIT SİLİNMEZ
        // (run hâlâ uçuşta). Ekran açıksa onay kartını (yeniden) kur.
        if (run.sessionId == state.sessionId && state.messages.isNotEmpty) {
          final last = state.messages.last;
          if (last.role == MessageRole.assistant &&
              last.approval == null &&
              st != null) {
            final ap = _approvalFromStatus(st);
            if (ap != null) {
              last.approval = ap;
              last.status = MessageStatus.pending;
              state = state.copyWith(messages: [...state.messages]);
            }
          }
        }
      } else if (stale || status == 'unknown') {
        // Status penceresi aşıldı (404) veya bilinmiyor → kayıt silinir;
        // transcript tespiti (restoreMessages, syncedAt=0) bir sonraki
        // açılışta sunucudan alacak.
        await pstore.remove(run.runId);
      } else {
        // running/queued — durumu not et; UI "işleniyor" gösterir.
        if (status != run.lastStatus) {
          await pstore.setStatus(run.runId, status);
        }
      }
    }
  }

  /// Tamamlanan pending run'ın usage/runtime meta'sını index'e yaz.
  /// M-007 — ctx: tool'lu run transcript'ten inceltilir (N_true + prevCtx
  /// ekstrapolasyonu); çekim başarısızsa ESKİ değer korunur (Σ yazılmaz);
  /// toolsuz run'da Σ kesin değerdir.
  Future<void> _applyPendingMeta(
    HermesClient client,
    PendingRun run,
    Map<String, dynamic>? st,
    SessionStore sessStore,
    List<Map<String, dynamic>> items,
  ) async {
    int? ctxIn;
    int? outTok;
    String? served;
    final usage = st?['usage'];
    if (usage is Map) {
      final t = usage['input_tokens'];
      if (t is num) ctxIn = t.toInt();
      final o = usage['output_tokens'];
      if (o is num) outTok = o.toInt();
    }
    // Tool sayısı: assistant balonlarına yapışan tool sonuç satırları (Σ).
    var toolCount = 0;
    for (final r in items) {
      final tl = r['tools'];
      if (tl is List) toolCount += tl.length;
    }
    int? ctxOut;
    bool? estimated;
    if (ctxIn != null && toolCount > 0) {
      int? prevCtx;
      if (run.sessionId == state.sessionId) {
        prevCtx = state.lastCtxInput;
      } else {
        prevCtx = (await sessStore.forProfile(
          run.profileId,
        )).where((x) => x.id == run.sessionId).firstOrNull?.lastCtxInput;
      }
      final refined = await _refineCtxFromTranscript(
        client,
        run.sessionId,
        ctxIn,
        prevCtx,
      );
      if (refined != null) {
        ctxOut = refined;
        estimated = true;
      }
    } else if (ctxIn != null) {
      ctxOut = ctxIn;
      estimated = false;
    }
    final runtime = st?['runtime'];
    if (runtime is Map && runtime['model'] is String) {
      served = runtime['model'] as String;
    }
    if (run.sessionId == state.sessionId) {
      if (ctxOut != null && estimated != null) {
        state = state.copyWith(
          lastCtxInput: ctxOut,
          lastCtxEstimated: estimated,
        );
      }
      if (outTok != null) {
        state = state.copyWith(lastOutputTokens: outTok);
      }
      if (served != null) {
        state = state.copyWith(lastServedModel: served);
      }
    }
    if (ctxOut != null || outTok != null || served != null) {
      await sessStore.touch(
        run.profileId,
        run.sessionId,
        lastCtxInput: ctxOut,
        lastCtxEstimated: estimated,
        lastOutputTokens: outTok,
        lastServedModel: served,
      );
    }
  }

  /// Son assistant mesajı hâlâ `pending` ise hata balonuna çevir.
  void _markLastPendingFailed(String status) {
    final msgs = state.messages;
    if (msgs.isEmpty || msgs.last.status != MessageStatus.pending) return;
    final last = msgs.last;
    last.status = MessageStatus.failed;
    last.errorText = status == 'cancelled'
        ? 'Run durduruldu (sunucuda iptal edildi).'
        : 'Run sunucuda tamamlanamadı ($status) — yeniden gönderin.';
    state = state.copyWith(
      messages: [...msgs],
      error: null,
      runId: null,
      busy: false,
    );
  }

  /// GET /v1/runs/{id} status'undaki bekleyen onayı kart formatına çevirir
  /// (21.10). 11.12 — authority sunucu onayı `pending_controls`'a taşıdı
  /// (kind=approval, prompt_id, execution_generation); eski `approval`
  /// alanı yedek (eski sunucu). Status yalnız waiting_for_approval iken dolu.
  Map<String, dynamic>? _approvalFromStatus(Map st) {
    final controls = st['pending_controls'];
    if (controls is List) {
      for (final c in controls) {
        if (c is Map && c['kind'] == 'approval') {
          return {
            'command': c['command']?.toString() ?? '',
            'description': c['description']?.toString(),
            'request_id': c['prompt_id']?.toString() ?? '',
            'execution_generation': c['execution_generation'],
            'choices': (c['choices'] as List? ?? const [])
                .map((e) => e.toString())
                .toList(),
          };
        }
      }
    }
    final ap = st['approval'];
    if (ap is Map) {
      return {
        'command': ap['command']?.toString() ?? '',
        'description': ap['description']?.toString(),
        'request_id': ap['request_id']?.toString() ?? '',
        'execution_generation': st['execution_generation'],
        'choices': (ap['choices'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
      };
    }
    return null;
  }

  /// 21.10 (0.4.0) — restoreMessages sonunda: son assistant mesajında
  /// onay kartı yoksa ve sunucu run'ın onay beklediğini söylüyorsa
  /// kartı kur (app onay beklerken kapatıldı/yeniden açıldı).
  Future<void> _refreshWaitingApproval(String sessionId) async {
    final profile = state.profile;
    if (profile == null) return;
    final run = await ref
        .read(pendingRunStoreProvider)
        .forSession(profile.id, sessionId);
    if (run == null) return;
    final key = await ref.read(profileStoreProvider).apiKeyFor(profile.id);
    if (key == null) return;
    try {
      final client = HermesClient(baseUrl: profile.baseUrl, apiKey: key);
      final st = await client.runStatus(run.runId);
      if ((st['status'] as String?) == 'waiting_for_approval') {
        final ap = _approvalFromStatus(st);
        if (ap != null) {
          final msgs = state.messages;
          if (msgs.isNotEmpty &&
              msgs.last.role == MessageRole.assistant &&
              msgs.last.approval == null) {
            msgs.last.approval = ap;
            if (msgs.last.status == MessageStatus.complete) {
              msgs.last.status = MessageStatus.pending;
            }
            state = state.copyWith(messages: [...msgs]);
          }
        }
      }
    } catch (_) {}
  }

  /// 21.10 (0.4.0) — bekleyen onaya kullanıcı kararını ilet
  /// (POST /v1/runs/{id}/approval) ve kartı kapat. runId: uçuşta turda
  /// state'ten; restore edilmiş (app kapanmış) durumda pending store'dan.
  Future<void> respondApproval(String choice) async {
    logDebug('[APR] respondApproval enter choice=$choice');
    final client = _client;
    final profile = state.profile;
    ChatMessage? target;
    for (final m in state.messages.reversed) {
      if (m.approval != null && m.approvalChoice == null) {
        target = m;
        break;
      }
    }
    if (client == null || target == null) {
      logDebug(
        '[APR] ABORT client=${client != null} target=${target != null}',
      );
      return;
    }
    var runId = state.runId;
    logDebug(
      '[APR] state.runId=$runId sessionId=${state.sessionId?.isEmpty ?? "null"}',
    );
    if (runId == null && profile != null && state.sessionId != null) {
      final pending = await ref
          .read(pendingRunStoreProvider)
          .forSession(profile.id, state.sessionId!);
      logDebug('[APR] pending store: ${pending?.runId ?? "yok"}');
      runId = pending?.runId;
    }
    // 21.10 — sessiz return YASAK: kullanıcı butona bastıysa sonucu
    // görmeli (emülatör E2E'de sessiz return butonun "ölü" görünmesine
    // neden oldu).
    if (runId == null) {
      state = state.copyWith(error: 'Onay iletilemedi: run kimliği yok.');
      return;
    }
    final requestId = target.approval!['request_id']?.toString() ?? '';
    // 11.12 — authority sunucu gövdede execution_generation ister (eksikse
    // 400 invalid_params). SSE olayında alan yok → run status'tan çek
    // (pending_controls'tan kurulan kartta hazır gelir).
    var generation = target.approval!['execution_generation'];
    if (generation is! int) {
      try {
        final g = (await client.runStatus(runId))['execution_generation'];
        if (g is int) generation = g;
      } catch (_) {}
    }
    logDebug(
      '[APR] choice=$choice runId=$runId reqid=${requestId.isEmpty ? "YOK" : "var"} gen=$generation',
    );
    try {
      await client.respondApproval(
        runId,
        choice,
        requestId,
        generation: generation is int ? generation : null,
      );
      target.approvalChoice = choice;
      state = state.copyWith(messages: [...state.messages], error: null);
    } catch (e) {
      state = state.copyWith(error: 'Karar iletilemedi: $e');
    }
  }

  /// Devam eden run'ı durdur (1.1 — canlı doğrulandı 2026-09-28).
  /// Sunucuya `POST /v1/runs/{id}/stop` (işbirlikçi: tam token kesintisi
  /// GARANTİSİ YOK — agent bir sonraki adımda durur) + yerel SSE akışı
  /// hemen kesilir. Mesaja "⏹ Durduruldu" notu düşer.
  /// 0.3.19 — pending kayıt da silinir (run bilinçli iptal); async detach
  /// sonrası (busy=false ama sunucuda uçuşta run) DURDUR butonu da
  /// çalışır: pending run doğrudan sunucuya stop edilir + hata balonu.
  Future<void> stop() async {
    final client = _client;
    if (client == null) return;
    final profile = state.profile;
    final sid = state.sessionId;
    // (a) Aktif tur: busy=true — mevcut davranış.
    if (state.busy) {
      final runId = state.runId;
      if (runId != null) {
        try {
          await client.stopRun(runId);
        } catch (e) {
          state = state.copyWith(error: 'Durdurma iletilemedi: $e');
          return;
        }
        _stopRequested = true;
        if (profile != null) {
          await ref
              .read(pendingRunStoreProvider)
              .removeForSession(profile.id, sid ?? '');
        }
        client.requestStreamCancel();
        return;
      }
      _stopRequested = true;
      client.requestStreamCancel();
      return;
    }
    // (b) Detach sonrası uçuşta run (busy=false, pending kayıt var).
    if (profile == null || sid == null) return;
    final pending = await ref
        .read(pendingRunStoreProvider)
        .forSession(profile.id, sid);
    if (pending == null) return;
    try {
      await client.stopRun(pending.runId);
    } catch (e) {
      state = state.copyWith(error: 'Durdurma iletilemedi: $e');
      return;
    }
    await ref.read(pendingRunStoreProvider).remove(pending.runId);
    _markLastPendingFailed('cancelled');
  }

  static String _newSessionId() {
    const c = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final r = math.Random.secure();
    final buf = StringBuffer('conv-');
    for (var i = 0; i < 12; i++) {
      buf.write(c[r.nextInt(c.length)]);
    }
    return buf.toString();
  }

  static String _uuid() {
    const c = '0123456789abcdef';
    final r = math.Random.secure();
    return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replaceAllMapped(
      RegExp('[xy]'),
      (m) {
        final n = r.nextInt(16);
        final v = m.group(0) == 'x' ? n : (n & 0x3) | 0x8;
        return c[v];
      },
    );
  }
}

final sessionStoreProvider = Provider<SessionStore>((ref) => SessionStore());

final pendingRunStoreProvider = Provider<PendingRunStore>(
  (ref) => PendingRunStore(),
);

final chatControllerProvider = NotifierProvider<ChatController, ChatState>(
  ChatController.new,
);
