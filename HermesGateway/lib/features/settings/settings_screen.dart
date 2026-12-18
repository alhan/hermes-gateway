import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../core/storage/app_lock_settings.dart';
import '../../core/storage/model_catalog.dart';
import '../../core/storage/stt_settings.dart';
import '../../core/storage/tts_settings.dart';

/// Ayarlar: global model kataloğu. Bir kez eklenen modeller tüm
/// hermes gateway profillerinde kullanılabilir.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  List<ModelEntry> _entries = [];
  bool _loading = true;
  String _version = '';
  final _ttsUrlCtrl = TextEditingController();
  String _ttsVoice = '';
  List<String> _ttsVoices = [];
  bool _loadingVoices = false;
  bool _ttsAutoPlay = false;
  String _ttsProvider = TtsSettings.providerCustom;
  final _sttUrlCtrl = TextEditingController();
  String _sttProvider = 'local';
  final _dsKeyCtrl = TextEditingController();
  bool _appLock = true;

  @override
  void initState() {
    super.initState();
    _load();
    _loadVersion();
    _loadTts();
    _loadStt();
    _loadAppLock();
  }

  Future<void> _loadAppLock() async {
    final v = await AppLockSettings().enabled();
    if (!mounted) return;
    setState(() => _appLock = v);
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _loadStt() async {
    final s = await ref.read(sttSettingsProvider).load();
    if (!mounted) return;
    setState(() {
      _sttUrlCtrl.text = s.baseUrl;
      _sttProvider = s.provider;
      _dsKeyCtrl.text = s.apiKey;
    });
  }

  Future<void> _saveStt() async {
    await ref
        .read(sttSettingsProvider)
        .save(
          SttSettings(
            baseUrl: _sttUrlCtrl.text.trim(),
            provider: _sttProvider,
            apiKey: _dsKeyCtrl.text.trim(),
          ),
        );
    _snack('STT ayarı kaydedildi.');
  }

  Future<void> _loadTts() async {
    final s = await ref.read(ttsSettingsProvider).load();
    if (!mounted) return;
    setState(() {
      _ttsUrlCtrl.text = s.baseUrl;
      _ttsVoice = s.voice;
      _ttsAutoPlay = s.autoPlay;
      _ttsProvider = s.provider;
      if (s.provider == TtsSettings.providerDeepSeek &&
          !TtsSettings.deepSeekVoices.contains(s.voice)) {
        _ttsVoice = 'stella';
      }
      _dsKeyCtrl.text = s.apiKey;
    });
    if (_ttsProvider == TtsSettings.providerCustom &&
        _ttsUrlCtrl.text.trim().isNotEmpty) {
      await _fetchVoices();
    }
  }

  Future<void> _saveTts() async {
    await ref
        .read(ttsSettingsProvider)
        .save(
          TtsSettings(
            baseUrl: _ttsUrlCtrl.text.trim(),
            voice: _ttsVoice,
            autoPlay: _ttsAutoPlay,
            provider: _ttsProvider,
            apiKey: _dsKeyCtrl.text.trim(),
          ),
        );
    _snack('Ses ayarları kaydedildi.');
  }

  /// Custom TTS sunucusunun /health cevabından ses listesini çeker.
  Future<void> _fetchVoices({bool showMessage = false}) async {
    final url = _ttsUrlCtrl.text.trim();
    if (url.isEmpty) {
      if (showMessage) _snack('Önce TTS sunucu adresini girin.');
      return;
    }
    setState(() => _loadingVoices = true);
    try {
      final vs = await fetchTtsVoices(url);
      if (!mounted) return;
      setState(() {
        _ttsVoices = vs;
        _loadingVoices = false;
      });
      if (showMessage) {
        _snack(
          vs.isEmpty
              ? 'Sunucudan ses listesi alınamadı.'
              : 'Sunucudan ${vs.length} ses alındı.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingVoices = false);
      if (showMessage) _snack('Sunucuya ulaşılamadı.');
    }
  }

  List<String> _voiceOptions() {
    final out = <String>[''];
    for (final v in _ttsVoices) {
      if (!out.contains(v)) out.add(v);
    }
    if (_ttsVoice.isNotEmpty && !out.contains(_ttsVoice)) {
      out.add(_ttsVoice);
    }
    return out;
  }

  void _onTtsProviderChanged(String v) {
    var needFetch = false;
    setState(() {
      _ttsProvider = v;
      if (v == TtsSettings.providerDeepSeek) {
        if (!TtsSettings.deepSeekVoices.contains(_ttsVoice)) {
          _ttsVoice = 'stella';
        }
      } else {
        if (TtsSettings.deepSeekVoices.contains(_ttsVoice)) {
          _ttsVoice = '';
        }
        needFetch = _ttsVoices.isEmpty;
      }
    });
    if (needFetch) _fetchVoices();
  }

  @override
  void dispose() {
    _ttsUrlCtrl.dispose();
    _sttUrlCtrl.dispose();
    _dsKeyCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() => _version = 'v${info.version}+${info.buildNumber}');
    } catch (_) {}
  }

  Future<void> _load() async {
    final list = await ref.read(modelCatalogProvider).list();
    if (!mounted) return;
    setState(() {
      _entries = list;
      _loading = false;
    });
  }

  Future<void> _saveDialog(ModelEntry? e) async {
    final labelCtrl = TextEditingController(text: e?.label ?? '');
    final modelCtrl = TextEditingController(text: e?.model ?? '');
    final providerCtrl = TextEditingController(text: e?.provider ?? '');
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: Text(e == null ? 'Model Ekle' : 'Modeli Düzenle'),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: labelCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Etiket (app\'te görünen ad)',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: modelCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Model (sunucu model id)',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: providerCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Provider (boş = Hermes default)',
                    hintText: 'örn: deepseek, Local Aphrodite, llama.cpp',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (e != null)
              TextButton.icon(
                onPressed: () async {
                  await ref.read(modelCatalogProvider).remove(e.id);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Sil'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Vazgeç'),
            ),
            FilledButton(
              onPressed: () {
                final label = labelCtrl.text.trim();
                final model = modelCtrl.text.trim();
                if (label.isEmpty || model.isEmpty) return;
                final provider = providerCtrl.text.trim();
                ref
                    .read(modelCatalogProvider)
                    .upsert(
                      ModelEntry(
                        id: e?.id ?? ModelEntry.newId(),
                        label: label,
                        model: model,
                        provider: provider.isEmpty ? null : provider,
                      ),
                    );
                Navigator.pop(ctx);
              },
              child: Text(e == null ? 'Ekle' : 'Kaydet'),
            ),
          ],
        ),
      ),
    );
    await _load();
  }

  Widget _providerField(String value, ValueChanged<String> onChanged) {
    return InputDecorator(
      decoration: const InputDecoration(labelText: 'Sağlayıcı'),
      child: DropdownButton<String>(
        value: value,
        isExpanded: true,
        underline: const SizedBox(),
        items: const [
          DropdownMenuItem(
            value: TtsSettings.providerCustom,
            child: Text('Özel API (kendi sunucum)'),
          ),
          DropdownMenuItem(
            value: TtsSettings.providerDeepSeek,
            child: Text('DeepSeek (bulut)'),
          ),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    );
  }

  Widget _deepSeekKeyField() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      TextField(
        controller: _dsKeyCtrl,
        obscureText: true,
        decoration: const InputDecoration(
          labelText: 'DeepSeek API anahtarı (TTS + STT ortak)',
          hintText: 'sk-...',
        ),
      ),
      const SizedBox(height: 4),
      const Text(
        'api.deepseek.com — anahtar cihazda şifreli alanda saklanır.',
        style: TextStyle(color: Colors.grey, fontSize: 12),
      ),
      const SizedBox(height: 12),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final dsVisible =
        _ttsProvider == TtsSettings.providerDeepSeek ||
        _sttProvider == TtsSettings.providerDeepSeek;
    return Scaffold(
      appBar: AppBar(title: const Text('Ayarlar')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Model Kataloğu',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: () => _saveDialog(null),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Ekle'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text(
                  'Buraya eklediğin modeller tüm profillerde '
                  'sohbet ekranının üst barından seçilir.',
                  style: TextStyle(color: Colors.grey, fontSize: 12),
                ),
                const SizedBox(height: 12),
                if (_entries.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text(
                      'Katalog boş.',
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                else
                  for (final e in _entries)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.memory),
                        title: Text(e.label),
                        subtitle: Text(
                          '${e.model}'
                          '${e.provider != null ? '  ·  ${e.provider}' : ''}',
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.edit_outlined, size: 20),
                          tooltip: 'Düzenle',
                          onPressed: () => _saveDialog(e),
                        ),
                      ),
                    ),
                const SizedBox(height: 24),
                const Divider(),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Uygulama kilidi (biyometrik)'),
                  subtitle: const Text(
                    'Açılışta ve "Bu oturum için"/"Her zaman" onaylarında kimlik doğrulama ister.',
                  ),
                  value: _appLock,
                  onChanged: (v) async {
                    setState(() => _appLock = v);
                    await AppLockSettings().setEnabled(v);
                  },
                ),
                const SizedBox(height: 24),
                const Divider(),
                const SizedBox(height: 8),
                const Text(
                  'Sesli Okuma (TTS)',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(
                  _ttsProvider == TtsSettings.providerDeepSeek
                      ? 'Metinler api.deepseek.com\'a gider (ücretli). '
                            'Türkçe ses desteği yok; ilk 2000 karakter okunur.'
                      : 'Kendi TTS API\'n: POST {adres}/tts {text, voice} → WAV; '
                            'ses listesi GET {adres}/health ("voices"). '
                            'Boş adres = özellik kapalı.',
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                ),
                const SizedBox(height: 12),
                _providerField(_ttsProvider, _onTtsProviderChanged),
                const SizedBox(height: 12),
                if (_ttsProvider == TtsSettings.providerCustom) ...[
                  TextField(
                    controller: _ttsUrlCtrl,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: 'TTS sunucu adresi',
                      hintText: 'http://100.x.y.z:8732',
                    ),
                  ),
                  const SizedBox(height: 12),
                  InputDecorator(
                    decoration: const InputDecoration(labelText: 'Okuma sesi'),
                    child: DropdownButton<String>(
                      value: _ttsVoice,
                      isExpanded: true,
                      underline: const SizedBox(),
                      items: [
                        for (final v in _voiceOptions())
                          DropdownMenuItem(
                            value: v,
                            child: Text(v.isEmpty ? 'Sunucu varsayılanı' : v),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _ttsVoice = v);
                      },
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _loadingVoices
                          ? null
                          : () => _fetchVoices(showMessage: true),
                      icon: _loadingVoices
                          ? const SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh, size: 16),
                      label: const Text('Sesleri sunucudan al'),
                    ),
                  ),
                ] else ...[
                  InputDecorator(
                    decoration: const InputDecoration(labelText: 'Okuma sesi'),
                    child: DropdownButton<String>(
                      value: TtsSettings.deepSeekVoices.contains(_ttsVoice)
                          ? _ttsVoice
                          : 'stella',
                      isExpanded: true,
                      underline: const SizedBox(),
                      items: const [
                        DropdownMenuItem(
                          value: 'stella',
                          child: Text('Stella (kadın)'),
                        ),
                        DropdownMenuItem(
                          value: 'tide',
                          child: Text('Tide (erkek)'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _ttsVoice = v);
                      },
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                if (_ttsProvider == TtsSettings.providerDeepSeek) ...[
                  _deepSeekKeyField(),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Yanıt gelince otomatik oku'),
                  value: _ttsAutoPlay,
                  onChanged: (v) => setState(() => _ttsAutoPlay = v),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: _saveTts,
                    child: const Text('Kaydet'),
                  ),
                ),
                const SizedBox(height: 24),
                const Divider(),
                const SizedBox(height: 8),
                const Text(
                  'Sesli Giriş (STT)',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(
                  _sttProvider == TtsSettings.providerDeepSeek
                      ? 'Kayıtlar api.deepseek.com\'a gider (ücretli; en çok '
                            '120 sn / 8 MiB, dil otomatik algılanır).'
                      : 'Kendi STT API\'n: POST {adres}/stt (multipart "file") '
                            '→ {"text"}. Boş adres = özellik kapalı.',
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                ),
                const SizedBox(height: 12),
                _providerField(
                  _sttProvider,
                  (v) => setState(() => _sttProvider = v),
                ),
                const SizedBox(height: 12),
                if (_sttProvider == TtsSettings.providerCustom)
                  TextField(
                    controller: _sttUrlCtrl,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: 'STT sunucu adresi',
                      hintText: 'http://100.x.y.z:8733',
                    ),
                  ),
                if (_sttProvider == TtsSettings.providerDeepSeek &&
                    _ttsProvider != TtsSettings.providerDeepSeek)
                  _deepSeekKeyField(),
                if (_sttProvider == TtsSettings.providerDeepSeek &&
                    _ttsProvider == TtsSettings.providerDeepSeek &&
                    dsVisible)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text(
                      'DeepSeek anahtarı yukarıdaki alanda (TTS ile ortak).',
                      style: TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                  ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: _saveStt,
                    child: const Text('Kaydet'),
                  ),
                ),
                const SizedBox(height: 24),
                const Divider(),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => showLicensePage(
                      context: context,
                      applicationName: 'Hermes Gateway',
                      applicationVersion: _version,
                    ),
                    child: const Text('Açık kaynak lisansları'),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _version.isEmpty
                      ? 'Hermes Gateway'
                      : 'Hermes Gateway  $_version',
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                ),
              ],
            ),
    );
  }
}
