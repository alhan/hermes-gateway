import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/hermes_client.dart';
import '../../core/api/url_utils.dart';
import '../../core/storage/profile_store.dart';
import '../../models/profile.dart';
import 'qr_payload.dart';
import 'qr_scan_screen.dart';

class SetupScreen extends ConsumerStatefulWidget {
  const SetupScreen({super.key, this.profile});

  final HermesProfile? profile;

  @override
  ConsumerState<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends ConsumerState<SetupScreen> {
  final _nameCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _fsUrlCtrl = TextEditingController();
  final _fsKeyCtrl = TextEditingController();
  final _keyCtrl = TextEditingController();
  final _modelCtrl = TextEditingController(text: 'hermes-agent');

  HermesProfile? _testing;
  String? _testResult;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final p = widget.profile;
    if (p != null) {
      _nameCtrl.text = p.name;
      _urlCtrl.text = p.baseUrl;
      _fsUrlCtrl.text = p.fileServerUrl;
      _modelCtrl.text = p.model;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _fsUrlCtrl.dispose();
    _fsKeyCtrl.dispose();
    _keyCtrl.dispose();
    _modelCtrl.dispose();
    super.dispose();
  }

  String _uuid() {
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

  Future<void> _addProfile() async {
    final name = _nameCtrl.text.trim();
    final url = _urlCtrl.text.trim();
    final key = _keyCtrl.text.trim();
    final editing = widget.profile;
    if (name.isEmpty || url.isEmpty || (key.isEmpty && editing == null)) {
      _showSnack(
        editing == null
            ? 'Ad, adres ve API anahtarı zorunlu.'
            : 'Ad ve adres zorunlu.',
      );
      return;
    }
    if (!await _confirmCleartext(url)) return;
    setState(() => _busy = true);
    try {
      final store = ref.read(profileStoreProvider);
      final now = DateTime.now().millisecondsSinceEpoch;
      final profile = HermesProfile(
        id: editing?.id ?? _uuid(),
        name: name,
        baseUrl: url,
        fileServerUrl: _fsUrlCtrl.text.trim(),
        model: _modelCtrl.text.trim().isEmpty
            ? 'hermes-agent'
            : _modelCtrl.text.trim(),
        createdAt: editing?.createdAt ?? now,
        lastUsed: now,
      );
      await store.saveProfile(profile);
      if (key.isNotEmpty) {
        await store.setApiKey(profile.id, key);
      }
      final fileKey = _fsKeyCtrl.text.trim();
      if (fileKey.isNotEmpty) {
        await store.setFileKey(profile.id, fileKey);
      }
      setState(() {
        _nameCtrl.clear();
        _keyCtrl.clear();
        _fsKeyCtrl.clear();
        _busy = false;
      });
      _showSnack(
        editing == null ? 'Profil eklendi: $name' : 'Profil güncellendi: $name',
      );
    } catch (e) {
      setState(() => _busy = false);
      _showSnack('Profil kaydedilemedi: $e');
    }
  }

  Future<void> _scanQr() async {
    final scanned = await Navigator.push<QrProfile>(
      context,
      MaterialPageRoute(builder: (_) => const QrScanScreen()),
    );
    if (scanned == null || !mounted) return;
    setState(() {
      _nameCtrl.text = scanned.name;
      _urlCtrl.text = scanned.url;
      _keyCtrl.text = scanned.key;
    });
    _showSnack('QR okundu: ${scanned.name} — Kaydet ile profili ekleyin.');
  }

  Future<void> _testProfile(HermesProfile p) async {
    final store = ref.read(profileStoreProvider);
    final key = await store.apiKeyFor(p.id);
    if (key == null) {
      _showSnack('Bu profil için anahtar bulunamadı.');
      return;
    }
    setState(() {
      _testing = p;
      _testResult = 'Bağlanıyor…';
    });
    final client = HermesClient(
      baseUrl: p.baseUrl,
      apiKey: key,
      model: p.model,
    );
    try {
      final up = await client.health();
      if (!up) {
        _finishTest('Hata: sunucuya ulaşılamadı (health 404/erişilemez).');
        return;
      }
      final caps = await client.capabilities();
      _finishTest(
        'Bağlı ✓ runs=${caps.supportsRuns} '
        'stream=${caps.supportsStreamingChat} '
        'reasoning=${caps.reasoningStreaming}',
      );
    } on HermesApiException catch (e) {
      _finishTest(
        e.isAuth
            ? 'Hata: anahtar geçersiz (401/403).'
            : 'Hata: ${e.statusCode} ${e.message}',
      );
    } catch (e) {
      _finishTest('Hata: $e');
    }
  }

  Future<void> _editProfile(HermesProfile p) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => SetupScreen(profile: p)),
    );
    if (mounted) setState(() {});
  }

  void _finishTest(String msg) {
    if (!mounted) return;
    setState(() {
      _testResult = msg;
      _testing = null;
    });
  }

  Future<void> _delete(HermesProfile p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Sil: ${p.name}'),
        content: const Text('Profil ve anahtarı kalıcı olarak silinecek.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Vazgeç'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sil'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(profileStoreProvider).deleteProfile(p.id);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Hermes Gateway')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _buildProfileList(),
          const SizedBox(height: 24),
          Text(
            widget.profile == null ? 'Yeni Profil' : 'Profili Düzenle',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          if (widget.profile == null) ...[
            OutlinedButton.icon(
              onPressed: _busy ? null : _scanQr,
              icon: const Icon(Icons.qr_code_scanner, size: 18),
              label: const Text('QR kodu ile ekle'),
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: 'Ad (örn: Ev Sunucusu)',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _urlCtrl,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Adres (Tailscale IP + port)',
              hintText: 'http://100.x.y.z:8642',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _keyCtrl,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'API Server Anahtarı (API_SERVER_KEY)',
              hintText: 'boş = mevcut anahtar korunur',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _fsUrlCtrl,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Dosya sunucusu adresi (opsiyonel)',
              hintText: 'boş = adresin 8642→8643 portu',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _fsKeyCtrl,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Dosya sunucusu anahtarı (opsiyonel)',
              hintText: 'boş = API anahtarı / mevcut korunur',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _modelCtrl,
            decoration: const InputDecoration(
              labelText: 'Model',
              hintText: 'hermes-agent',
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _busy ? null : _addProfile,
            icon: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save),
            label: Text(widget.profile == null ? 'Profili Kaydet' : 'Güncelle'),
          ),
          if (_testResult != null) ...[
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_testResult!),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProfileList() {
    return Consumer(
      builder: (context, ref, _) {
        final store = ref.read(profileStoreProvider);
        return FutureBuilder<List<HermesProfile>>(
          future: store.listProfiles(),
          builder: (context, snap) {
            final profiles = snap.data ?? const <HermesProfile>[];
            if (profiles.isEmpty) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  'Henüz profil yok. Aşağıdan ekleyin.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              );
            }
            return Column(
              children: [
                for (final p in profiles)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.dns),
                      title: Text(p.name),
                      subtitle: Text(p.normalizedBaseUrl),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.network_check),
                            tooltip: 'Bağlantıyı Test Et',
                            onPressed: _testing == p
                                ? null
                                : () => _testProfile(p),
                          ),
                          IconButton(
                            icon: const Icon(Icons.edit_outlined),
                            tooltip: 'Düzenle',
                            onPressed: () => _editProfile(p),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline),
                            tooltip: 'Sil',
                            onPressed: () => _delete(p),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Future<bool> _confirmCleartext(String url) async {
    if (!isCleartextExternalUrl(url)) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Şifresiz bağlantı'),
        content: Text(
          '$url Tailnet dışı bir hedefe http:// ile gidiyor; anahtar şifresiz taşınır.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Devam'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }
}
