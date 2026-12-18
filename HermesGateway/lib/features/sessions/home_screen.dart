import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/hermes_client.dart';
import '../../core/background/background_run_monitor.dart';
import '../../core/storage/model_catalog.dart';
import '../../core/storage/profile_store.dart';
import '../../core/storage/session_store.dart';
import '../../models/profile.dart';
import '../chat/chat_controller.dart';
import '../chat/chat_screen.dart';
import '../settings/settings_screen.dart';
import '../setup/setup_screen.dart';

/// Ana ekran: profiller + session listesi.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with WidgetsBindingObserver {
  int _gen = 0; // yapısal: profil listesi değişti
  int _localTok = 0; // yalnız disk tazeleme (ağ isteği yok)
  int _fullTok = 0; // tam tazeleme: health + sunucu merge
  String? _selectedProfileId;

  void _reloadLocal() {
    if (mounted) setState(() => _localTok++);
  }

  void _refreshAll() {
    if (!mounted) return;
    setState(() {
      _localTok++;
      _fullTok++;
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 0.3.19 — app ön plana dönerse listeyi diskten tazele (pending
  /// rozetleri). Sunucuya yalnız ilk yükleme ve elle refresh'te gidilir.
  /// 0.8.0 — pending varsa + monitor servisi çalışmıyorsa yeniden başlat
  /// (danışmanlık v1 resume kancası; koşullar ensureRunMonitor içinde).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      _reloadLocal();
      ensureRunMonitor();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Hermes Gateway'),
        actions: [
          // Elle tazeleme: health + sunucu session merge (Tailscale/gateway
          // değiştiğinde). Sayfa geçişlerinde ağ isteği YAPILMAZ.
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Yenile (sunucu)',
            onPressed: _refreshAll,
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Ayarlar',
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SettingsScreen()),
              );
              _reloadLocal();
            },
          ),
          IconButton(
            icon: const Icon(Icons.add_circle_outline),
            tooltip: 'Profil Ekle',
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SetupScreen()),
              );
              if (mounted) setState(() => _gen++);
            },
          ),
        ],
      ),
      body: Consumer(
        key: ValueKey(_gen),
        builder: (context, ref, _) {
          final store = ref.read(profileStoreProvider);
          final sessStore = ref.read(sessionStoreProvider);
          return FutureBuilder<List<HermesProfile>>(
            future: store.listProfiles(),
            builder: (context, snap) {
              final profiles = snap.data ?? const <HermesProfile>[];
              if (profiles.isEmpty) {
                return const Center(
                  child: Text(
                    'Profil yok.\nSağ üstten profil ekleyin.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.grey),
                  ),
                );
              }
              final selected =
                  _selectedProfileId != null &&
                      profiles.any((p) => p.id == _selectedProfileId)
                  ? profiles.firstWhere((p) => p.id == _selectedProfileId)
                  : profiles.first;
              _selectedProfileId = selected.id;
              void open(HermesProfile p, String? sessionId) async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        SessionChat(profile: p, sessionId: sessionId),
                  ),
                );
                _reloadLocal();
              }

              // 2.1 — session silme (2026-09-29 karar değişikliği):
              // cihaz indexi + mesaj cache'i + SUNUCU transcript'i silinir.
              Future<void> deleteSession(HermesProfile p, Session s) async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text('Sohbeti Sil: ${s.title}'),
                    content: const Text(
                      'Cihazdaki sohbet kaydı, mesaj önbelleği ve sunucudaki konuşma geçmişi (transcript) SİLİNECEK.\n\nBu işlem geri alınamaz.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Vazgeç'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Sil'),
                      ),
                    ],
                  ),
                );
                if (ok == true) {
                  await sessStore.delete(s.id);
                  // Sunucu tarafı da silinir; hata olursa bildir (cihaz
                  // kaydı zaten gitti, sunucuda kalırsa satır geri gelir).
                  final key = await store.apiKeyFor(p.id);
                  if (key != null) {
                    try {
                      final client = HermesClient(
                        baseUrl: p.baseUrl,
                        apiKey: key,
                      );
                      await client.deleteServerSession(s.id);
                    } catch (_) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Sunucudaki kayıt silinemedi — satır listede kalabilir.',
                            ),
                          ),
                        );
                      }
                    }
                  }
                  _refreshAll();
                }
              }

              /// Uzun basım → başlık düzenle + sil dialog'u (0.3.16).
              Future<void> editSession(HermesProfile p, Session s) async {
                await showDialog<void>(
                  context: context,
                  builder: (ctx) => _SessionActionsDialog(
                    session: s,
                    onSave: (title) async {
                      await sessStore.rename(p.id, s.id, title);
                      // Sunucu transcript başlığı; hata olursa yerel kalır.
                      final key = await store.apiKeyFor(p.id);
                      if (key != null) {
                        try {
                          final client = HermesClient(
                            baseUrl: p.baseUrl,
                            apiKey: key,
                          );
                          await client.renameServerSession(s.id, title);
                        } catch (_) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Sunucudaki başlık güncellenemedi — listede eski başlık görünebilir.',
                                ),
                              ),
                            );
                          }
                        }
                      }
                    },
                    onDelete: () {
                      Navigator.pop(ctx);
                      deleteSession(p, s);
                    },
                  ),
                );
                _reloadLocal();
              }

              if (profiles.length == 1) {
                return _ProfileSessionList(
                  profile: selected,
                  keyProvider: () => store.apiKeyFor(selected.id),
                  onOpen: (sid) => open(selected, sid),
                  onDelete: (s) => editSession(selected, s),
                  store: sessStore,
                  localToken: _localTok,
                  fullToken: _fullTok,
                  onRefresh: _refreshAll,
                );
              }
              if (profiles.length <= 3) {
                return DefaultTabController(
                  length: profiles.length,
                  initialIndex: profiles.indexOf(selected),
                  child: Column(
                    children: [
                      TabBar(
                        tabs: [for (final p in profiles) Tab(text: p.name)],
                      ),
                      Expanded(
                        child: TabBarView(
                          children: [
                            for (final p in profiles)
                              _ProfileSessionList(
                                profile: p,
                                keyProvider: () => store.apiKeyFor(p.id),
                                onOpen: (sid) => open(p, sid),
                                onDelete: (s) => editSession(p, s),
                                store: sessStore,
                                localToken: _localTok,
                                fullToken: _fullTok,
                                onRefresh: _refreshAll,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                    child: DropdownButtonFormField<String>(
                      initialValue: selected.id,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Profil'),
                      items: [
                        for (final p in profiles)
                          DropdownMenuItem(value: p.id, child: Text(p.name)),
                      ],
                      onChanged: (id) {
                        if (id != null) setState(() => _selectedProfileId = id);
                      },
                    ),
                  ),
                  Expanded(
                    child: _ProfileSessionList(
                      profile: selected,
                      keyProvider: () => store.apiKeyFor(selected.id),
                      onOpen: (sid) => open(selected, sid),
                      onDelete: (s) => editSession(selected, s),
                      store: sessStore,
                      localToken: _localTok,
                      fullToken: _fullTok,
                      onRefresh: _refreshAll,
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _SessionRow extends StatelessWidget {
  final Session session;
  final String? modelLabel;
  final int? ctx;
  final bool ctxEstimated;
  final bool pending;
  final VoidCallback onTap;
  final Future<void> Function() onLongPress;

  const _SessionRow({
    required this.session,
    required this.modelLabel,
    required this.ctx,
    this.ctxEstimated = false,
    this.pending = false,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final parts = <String>[_ProfileSessionList._fmtTime(session.lastMessageAt)];
    if (modelLabel != null) parts.add(modelLabel!);
    if (ctx != null) {
      parts.add(
        'ctx ${ctxEstimated ? "~" : ""}${_ProfileSessionList._fmtCtx(ctx!)}',
      );
    }
    if (pending) parts.add('⟳ sunucuda işleniyor');
    return ListTile(
      dense: true,
      leading: Icon(
        pending ? Icons.autorenew : Icons.chat_bubble_outline,
        size: 18,
        color: pending ? Colors.amber : null,
      ),
      title: Text(
        session.title,
        style: const TextStyle(fontSize: 13),
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        parts.join('  ·  '),
        style: TextStyle(fontSize: 11, color: pending ? Colors.amber : null),
      ),
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

class _ProfileSessionList extends ConsumerStatefulWidget {
  final HermesProfile profile;
  final Future<String?> Function() keyProvider;
  final void Function(String? sessionId) onOpen;
  final Future<void> Function(Session s) onDelete;
  final SessionStore store;

  /// Disk tazeleme tetiği (sohbetten dönüş, app resume, başlık düzenleme).
  final int localToken;

  /// Ağ tazeleme tetiği (üst bar refresh, pull-to-refresh, silme).
  final int fullToken;

  /// Pull-to-refresh: üst bileşenden tam tazeleme ister.
  final VoidCallback onRefresh;

  const _ProfileSessionList({
    required this.profile,
    required this.keyProvider,
    required this.onOpen,
    required this.onDelete,
    required this.store,
    required this.localToken,
    required this.fullToken,
    required this.onRefresh,
  });

  static String _fmtCtx(int tokens) {
    if (tokens >= 1000) {
      return '${(tokens / 1000).toStringAsFixed(1)}k';
    }
    return '$tokens';
  }

  static String _fmtTime(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)} ${two(d.hour)}:${two(d.minute)}';
  }

  @override
  ConsumerState<_ProfileSessionList> createState() =>
      _ProfileSessionListState();
}

class _ProfileSessionListState extends ConsumerState<_ProfileSessionList> {
  List<Session> _local = const [];
  List<Session> _extra = const [];
  List<ModelEntry> _catalog = const [];
  Set<String> _pendingIds = {};
  bool _loaded = false;
  int _reqGen = 0;
  bool _up = false;
  bool _healthKnown = false;
  final Set<String> _backfilled = {};

  @override
  void initState() {
    super.initState();
    _loadLocal();
    _refreshServer();
  }

  /// Sayfa geçişlerinde yalnız disk okunur; ağ isteği yapılmaz.
  @override
  void didUpdateWidget(covariant _ProfileSessionList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile.id != widget.profile.id) {
      // Aynı konumda başka profil: eski satırları gösterme.
      _local = const [];
      _extra = const [];
      _pendingIds = {};
      _backfilled.clear();
      _loaded = false;
      _healthKnown = false;
      _loadLocal();
      _refreshServer();
      return;
    }
    if (oldWidget.fullToken != widget.fullToken) {
      _loadLocal();
      _refreshServer();
    } else if (oldWidget.localToken != widget.localToken) {
      _loadLocal();
    }
  }

  /// Disk: oturum indeksi + pending rozetleri + model kataloğu.
  Future<void> _loadLocal() async {
    final local = await widget.store.forProfile(widget.profile.id);
    final pending = await _loadPendingIds();
    final catalog = await ref.read(modelCatalogProvider).list();
    if (!mounted) return;
    setState(() {
      _local = local;
      _pendingIds = pending;
      _catalog = catalog;
      _loaded = true;
    });
  }

  Future<Set<String>> _loadPendingIds() async {
    try {
      final pstore = ref.read(pendingRunStoreProvider);
      final runs = await pstore.forProfile(widget.profile.id);
      return runs.map((r) => r.sessionId).toSet();
    } catch (_) {
      return {};
    }
  }

  Future<bool> _health() async {
    try {
      // health auth gerektirmez; anahtar boş (client bunu header'a yazmaz).
      final client = HermesClient(
        baseUrl: widget.profile.baseUrl,
        apiKey: '',
        dio: Dio(BaseOptions(connectTimeout: const Duration(seconds: 5))),
      );
      return await client.health();
    } catch (_) {
      return false;
    }
  }

  /// Ağ: health + sunucu session merge. Yalnız ilk yükleme ve elle
  /// refresh'te çağrılır; hata olursa mevcut ek liste korunur.
  Future<void> _refreshServer() async {
    final gen = ++_reqGen;
    final up = await _health();
    String? key;
    try {
      key = await widget.keyProvider();
    } catch (_) {
      key = null;
    }
    var extra = _extra;
    if (key != null) {
      try {
        final client = HermesClient(
          baseUrl: widget.profile.baseUrl,
          apiKey: key,
          dio: Dio(BaseOptions(connectTimeout: const Duration(seconds: 5))),
        );
        final server = await client.listServerSessions(limit: 50);
        final fetched = <Session>[];
        for (final s in server) {
          final id = s['id']?.toString() ?? '';
          if (!id.startsWith('conv-')) continue;
          final lastActive = (s['last_active'] as num?)?.toInt() ?? 0;
          fetched.add(
            Session(
              id: id,
              profileId: widget.profile.id,
              title: (s['title']?.toString().isNotEmpty == true)
                  ? s['title'].toString()
                  : id,
              createdAt: lastActive * 1000,
              lastMessageAt: lastActive * 1000,
            ),
          );
        }
        extra = fetched;
      } catch (_) {
        // Sunucuya ulaşılamadı → eldeki ek liste korunur.
      }
    }
    if (!mounted || gen != _reqGen) return;
    setState(() {
      _up = up;
      _healthKnown = true;
      _extra = extra;
    });
    await _backfill();
  }

  /// Model/ctx eksik satırlar (en çok 5) sunucu detayından tamamlanır.
  Future<void> _backfill() async {
    final missing = _merged
        .where(
          (s) =>
              s.lastCtxInput == null ||
              (s.lastModel == null && s.lastServedModel == null),
        )
        .where((s) => !_backfilled.contains(s.id))
        .take(5)
        .toList();
    if (missing.isEmpty) return;
    String? key;
    try {
      key = await widget.keyProvider();
    } catch (_) {
      return;
    }
    if (key == null) return;
    final client = HermesClient(
      baseUrl: widget.profile.baseUrl,
      apiKey: key,
      dio: Dio(BaseOptions(connectTimeout: const Duration(seconds: 5))),
    );
    final touched = <String>[];
    for (final s in missing) {
      _backfilled.add(s.id);
      final d = await client.sessionDetail(s.id);
      if (d == null) continue;
      final ctx = (d['input_tokens'] as num?)?.toInt();
      final out = (d['output_tokens'] as num?)?.toInt();
      final served = d['model'] is String ? (d['model'] as String) : null;
      if (ctx == null && out == null && served == null) continue;
      if (ctx != null && s.lastCtxInput == null) {
        s.lastCtxInput = ctx;
        // Sunucu toplamı: tool döngüsü bilinemez → '~' (M-005).
        s.lastCtxEstimated = true;
        touched.add(s.id);
      }
      if (out != null && s.lastOutputTokens == null) {
        s.lastOutputTokens = out;
      }
      if (served != null &&
          (s.lastModel == null && s.lastServedModel == null)) {
        s.lastServedModel = served;
        touched.add(s.id);
      }
    }
    // M-005 — backfill değerleri gerçekten kalıcı olmalı: touch değerleri
    // taşımıyordu → _loadLocal store'dan yeniden okuyup mutasyonları
    // siliyordu (backfill yalnız server-only satırlarda görünüyordu).
    for (final s in missing) {
      if (!touched.contains(s.id)) continue;
      await widget.store.touch(
        widget.profile.id,
        s.id,
        lastCtxInput: s.lastCtxInput,
        lastCtxEstimated: s.lastCtxEstimated,
        lastOutputTokens: s.lastOutputTokens,
        lastServedModel: s.lastServedModel,
      );
    }
    if (touched.isNotEmpty && mounted) await _loadLocal();
  }

  List<Session> get _merged {
    final ids = _local.map((s) => s.id).toSet();
    final merged = <Session>[
      ..._local,
      ..._extra.where((s) => !ids.contains(s.id)),
    ];
    merged.sort((a, b) => b.lastMessageAt.compareTo(a.lastMessageAt));
    return merged;
  }

  String? _modelLabel(Session s) {
    // 0.3.14 — katalog seçimi yoksa fiili model (runtime.model) gösterilir.
    if (s.lastModel != null) {
      final e = _catalog.where((x) => x.id == s.lastModel).firstOrNull;
      if (e != null) return e.label;
    }
    return s.lastServedModel;
  }

  /// Pull-to-refresh: üst bileşenden tam (ağ) tazeleme ister.
  Future<void> _pullRefresh() async {
    widget.onRefresh();
  }

  @override
  Widget build(BuildContext context) {
    final sessions = _merged;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: !_healthKnown
                          ? Colors.grey
                          : (_up ? Colors.green : Colors.red),
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Icon(Icons.dns, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.profile.name,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              Text(
                widget.profile.normalizedBaseUrl,
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _pullRefresh,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      ListTile(
                        dense: true,
                        leading: const Icon(
                          Icons.add_comment,
                          size: 18,
                          color: Colors.teal,
                        ),
                        title: const Text('Yeni sohbet'),
                        onTap: () => widget.onOpen(null),
                      ),
                      if (!_loaded)
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 8),
                          child: Text(
                            'Yükleniyor…',
                            style: TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                        )
                      else if (sessions.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 8),
                          child: Text(
                            'Kayıtlı sohbet yok.',
                            style: TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                        )
                      else
                        for (final s in sessions)
                          _SessionRow(
                            session: s,
                            modelLabel: _modelLabel(s),
                            ctx: s.lastCtxInput,
                            ctxEstimated: s.lastCtxEstimated,
                            pending: _pendingIds.contains(s.id),
                            onTap: () => widget.onOpen(s.id),
                            onLongPress: () => widget.onDelete(s),
                          ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SessionActionsDialog extends StatefulWidget {
  final Session session;
  final Future<void> Function(String title) onSave;
  final VoidCallback onDelete;
  const _SessionActionsDialog({
    required this.session,
    required this.onSave,
    required this.onDelete,
  });

  @override
  State<_SessionActionsDialog> createState() => _SessionActionsDialogState();
}

class _SessionActionsDialogState extends State<_SessionActionsDialog> {
  late final TextEditingController _titleCtrl = TextEditingController(
    text: widget.session.title,
  );
  bool _busy = false;

  @override
  void dispose() {
    _titleCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final t = _titleCtrl.text.trim();
    if (t.isEmpty) return;
    setState(() => _busy = true);
    await widget.onSave(t);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Sohbet'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _titleCtrl,
            enabled: !_busy,
            decoration: const InputDecoration(labelText: 'Başlık'),
          ),
          if (_busy) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgeç'),
        ),
        TextButton(
          onPressed: widget.onDelete,
          child: const Text('Sil', style: TextStyle(color: Colors.red)),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: const Text('Kaydet'),
        ),
      ],
    );
  }
}
