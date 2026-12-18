import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:markdown_widget/markdown_widget.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api/hermes_client.dart';
import '../../core/api/url_utils.dart';
import '../../core/background/background_run_monitor.dart';
import '../../core/log.dart';
import '../../core/security/biometric_gate.dart';
import '../../core/storage/model_catalog.dart';
import '../../core/storage/profile_store.dart';
import '../../core/storage/stt_settings.dart';
import '../../core/storage/tts_cache.dart';
import '../../core/storage/tts_settings.dart';
import '../../core/storage/tts_text.dart';
import '../../models/chat.dart';
import '../../models/profile.dart';
import 'chat_controller.dart';

/// 21.10 (0.4.0) — const-uyumlu tonlar: `MaterialColor.shadeNNN` const
/// ifade içinde erişilemez (const_eval_property_access).
const Color _textOnDark = Color(0xFFE0E0E0); // == Colors.grey.shade300
const Color _mutedOnDark = Color(0xFFBDBDBD); // == Colors.grey.shade400
const Color _thinkingText = Color(0xFF90A4AE); // == Colors.blueGrey.shade300

/// 21.10 (0.4.0) — ortak KARANLIK tema Markdown config'i. Paket
/// varsayılanları LIGHT temadır (inline code zemini #eff1f3 açık + tema
/// miras beyaz metin, alıntı metni #57606a koyu) → koyu balonda
/// okunamıyordu. darkConfig tabanı + özel kod bloğu + koyu tema link.
MarkdownConfig _mdDarkConfig({
  required Widget Function(String code, String language) codeBuilder,
  ValueCallback<String>? onLinkTap,
}) {
  return MarkdownConfig.darkConfig.copy(
    configs: [
      PreConfig(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.grey.shade900,
          borderRadius: BorderRadius.circular(8),
        ),
        margin: const EdgeInsets.symmetric(vertical: 6),
        textStyle: const TextStyle(
          fontFamily: 'monospace',
          fontSize: 12,
          color: _textOnDark,
        ),
        builder: (code, language) => codeBuilder(code, language),
      ),
      LinkConfig(
        style: const TextStyle(
          color: Color(0xFF4DA3FF),
          decoration: TextDecoration.underline,
        ),
        onTap: onLinkTap,
      ),
      ImgConfig(
        builder: (url, attributes) {
          final label = Text(
            '[resim: $url]',
            style: const TextStyle(
              fontSize: 12,
              color: Color(0xFF4DA3FF),
              decoration: TextDecoration.underline,
            ),
          );
          if (onLinkTap == null) return label;
          return GestureDetector(
            onTap: () => onLinkTap(url),
            child: label,
          );
        },
      ),
    ],
  );
}

/// [profile] ile bağlanılan sohbet ekranı gövdesi. Bağlantı (attach)
/// ekrana giren üst katman tarafından yapılır; bu widget yalnızca UI.
class ChatScreenShell extends ConsumerStatefulWidget {
  final HermesProfile profile;
  const ChatScreenShell({super.key, required this.profile});

  @override
  ConsumerState<ChatScreenShell> createState() => _ChatShellState();
}

class _ChatShellState extends ConsumerState<ChatScreenShell>
    with WidgetsBindingObserver {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  List<ModelEntry> _catalog = [];
  // 0.3.11 — session açılışta restore SONRA geldiği için ListView önce
  // boş çizilir ve başta kalıyordu; 0→N geçişinde tek sefer en alta
  // in (kullanıcı isteği 01.10).
  bool _didInitialScroll = false;
  double _lastMaxExtent = -1;
  // 21.10 (0.4.0) — onay kartı görünüm geçişini izler (mutabl state
  // nedeniyle prev/next karşılaştırması çalışmaz).
  bool _approvalCardShown = false;
  // 0.3.19 (async run) — pending run varken (yalnız ön planda) ~8 sn'de
  // bir sunucudan durum sorgula; bitince senkron transcript'i indirir.
  Timer? _pollTimer;
  bool _foreground = true;
  final _ttsPlayer = AudioPlayer();
  StreamSubscription<void>? _ttsDoneSub;
  TtsSettings _tts = const TtsSettings();
  final _ttsUi = ValueNotifier<_TtsUi>(const _TtsUi());
  int _ttsReqId = 0;
  final Map<int, MessageStatus> _prevStatuses = {};
  final _recorder = AudioRecorder();
  SttSettings _stt = const SttSettings();
  bool _sttRec = false;
  bool _sttBusy = false;
  Timer? _sttTimer;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
    WidgetsBinding.instance.addObserver(this);
    _pollTimer = Timer.periodic(const Duration(seconds: 8), (_) => _pollTick());
    _loadTts();
    _loadStt();
    ref.read(ttsCacheProvider).sweep().catchError((_) {});
    _ttsDoneSub = _ttsPlayer.onPlayerComplete.listen((_) {
      if (mounted) _ttsUi.value = const _TtsUi();
    });
    // Session restore, ekran mount olmadan ÖNCE state'e yazılır (SessionChat
    // _ready bekliyor) → ref.listen 0→N geçişini görmez; ilk frame'de dibe in.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(chatControllerProvider).messages.isNotEmpty) {
        _didInitialScroll = true;
        _scrollToBottomStable();
      }
    });
  }

  /// 0.3.19 — poll: YALNIZ son mesaj hâlâ pending ise sunucuya sor;
  /// boşta istek yağmuru yok.
  void _pollTick() {
    if (!_foreground) return;
    final chat = ref.read(chatControllerProvider);
    if (chat.pending) {
      ref.read(chatControllerProvider.notifier).syncPending();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    _foreground =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (state == AppLifecycleState.resumed) {
      // App ön plana döndü → askındaki run'ları hemen çöz (Q3a).
      ref.read(chatControllerProvider.notifier).syncPending();
    }
  }

  Future<void> _loadCatalog() async {
    final list = await ref.read(modelCatalogProvider).list();
    if (mounted) setState(() => _catalog = list);
  }

  Future<void> _loadTts() async {
    final s = await ref.read(ttsSettingsProvider).load();
    if (mounted) setState(() => _tts = s);
  }

  Future<void> _loadStt() async {
    final s = await ref.read(sttSettingsProvider).load();
    if (mounted) setState(() => _stt = s);
  }

  Future<void> _toggleMic() async {
    if (_sttBusy) return;
    if (_sttRec) {
      await _finishRecording();
      return;
    }
    try {
      if (!await _recorder.hasPermission()) {
        _showSnack('Mikrofon izni verilmedi.');
        return;
      }
      final dir = await getTemporaryDirectory();
      final ds = _stt.isDeepSeek;
      await _recorder.start(
        RecordConfig(
          encoder: ds ? AudioEncoder.wav : AudioEncoder.aacLc,
          sampleRate: 16000,
          numChannels: 1,
        ),
        path: '${dir.path}/stt_in.${ds ? 'wav' : 'm4a'}',
      );
      if (mounted) setState(() => _sttRec = true);
      if (ds) {
        _sttTimer?.cancel();
        _sttTimer = Timer(const Duration(seconds: 115), () {
          if (_sttRec) {
            _showSnack('DeepSeek ASR sınırı 120 sn — kayıt durduruldu.');
            _finishRecording();
          }
        });
      }
    } catch (e) {
      _showSnack('Kayıt başlatılamadı: ${e.toString().split('\n').first}');
    }
  }

  Future<void> _finishRecording() async {
    _sttTimer?.cancel();
    _sttTimer = null;
    setState(() {
      _sttRec = false;
      _sttBusy = true;
    });
    String? path;
    try {
      path = await _recorder.stop();
      if (path == null) {
        _showSnack('Kayıt boş — tekrar deneyin.');
        return;
      }
      String text;
      if (_stt.isDeepSeek) {
        if (await File(path).length() > 8 * 1024 * 1024) {
          _showSnack('Kayıt çok büyük (DeepSeek sınırı 8 MiB).');
          return;
        }
        final secret = _stt.apiKey;
        final form = FormData.fromMap({
          'file': await MultipartFile.fromFile(path, filename: 'stt.wav'),
        });
        final resp = await Dio().post<Map<String, dynamic>>(
          '${SttSettings.deepSeekBaseUrl}/v1/tools/asr',
          data: form,
          options: Options(
            headers: {'Authorization': 'Bearer $secret'},
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(minutes: 2),
          ),
        );
        text = (resp.data?['text'] ?? '').toString().trim();
      } else {
        final url = '${_stt.baseUrl.replaceAll(RegExp(r'/+$'), '')}/stt';
        final form = FormData.fromMap({
          'file': await MultipartFile.fromFile(path, filename: 'stt.m4a'),
        });
        final resp = await Dio().post<Map<String, dynamic>>(
          url,
          data: form,
          options: Options(
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 120),
          ),
        );
        text = (resp.data?['text'] ?? '').toString().trim();
      }
      if (text.isEmpty) {
        _showSnack('Ses anlaşılamadı (boş metin).');
        return;
      }
      final cur = _inputCtrl.text;
      _inputCtrl.text = cur.trim().isEmpty ? text : '$cur $text';
    } catch (e) {
      _showSnack('Ses metne çevrilemedi: ${_errMsg(e)}');
    } finally {
      if (path != null) {
        try {
          final f = File(path);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      if (mounted) setState(() => _sttBusy = false);
    }
  }

  static String _errMsg(Object e) {
    if (e is DioException) {
      var data = e.response?.data;
      if (data is List<int>) {
        try {
          data = jsonDecode(utf8.decode(data));
        } catch (_) {}
      }
      if (data is Map) {
        final err = data['error'];
        if (err is Map && err['message'] != null) {
          return err['message'].toString();
        }
      }
      final st = e.response?.statusCode;
      if (st != null) return 'HTTP $st';
    }
    return e.toString().split('\n').first;
  }

  void _checkAutoPlay(List<ChatMessage> msgs) {
    for (var i = 0; i < msgs.length; i++) {
      final m = msgs[i];
      final prev = _prevStatuses[i];
      _prevStatuses[i] = m.status;
      if (m.isUser || m.status != MessageStatus.complete) continue;
      if (!_tts.autoPlay || !_tts.enabled) continue;
      if (prev == MessageStatus.streaming ||
          prev == MessageStatus.sending ||
          prev == MessageStatus.pending) {
        _speakMessage(i, m.content);
      }
    }
    _prevStatuses.removeWhere((k, _) => k >= msgs.length);
  }

  Future<void> _speakMessage(int index, String content) async {
    final ui = _ttsUi.value;
    if (ui.loading == index || ui.playing == index) {
      _ttsReqId++;
      await _ttsPlayer.stop();
      if (mounted) _ttsUi.value = const _TtsUi();
      return;
    }
    if (!_tts.enabled) {
      _showSnack("TTS ayarı Ayarlar'dan yapılmalı.");
      return;
    }
    final cleaned = cleanTtsText(content);
    final text = cleaned.text;
    if (text.isEmpty) return;
    if (cleaned.truncated) {
      _showSnack('Uzun yanıt: ilk $ttsMaxChars karakter okunuyor.');
    }
    await _ttsPlayer.stop();
    final reqId = ++_ttsReqId;
    final voice = _tts.voice;
    final cacheKey = _tts.isDeepSeek ? 'ds2:$voice' : voice;
    final cache = ref.read(ttsCacheProvider);
    final cached = await cache.get(cacheKey, text);
    if (!mounted || reqId != _ttsReqId) return;
    if (cached != null) {
      _ttsUi.value = _TtsUi(playing: index);
      await _ttsPlayer.play(DeviceFileSource(cached.path));
      return;
    }
    _ttsUi.value = _TtsUi(loading: index);
    try {
      final List<int>? bytes;
      if (_tts.isDeepSeek) {
        final secret = _tts.apiKey;
        final resp = await Dio().post<List<int>>(
          '${TtsSettings.deepSeekBaseUrl}/v1/tools/tts',
          data: {'text': text, 'voice_id': voice, 'format': 'wav'},
          options: Options(
            responseType: ResponseType.bytes,
            headers: {'Authorization': 'Bearer $secret'},
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(minutes: 5),
          ),
        );
        bytes = resp.data;
      } else {
        final url = '${_tts.baseUrl.replaceAll(RegExp(r'/+$'), '')}/tts';
        final resp = await Dio().post<List<int>>(
          url,
          data: {'text': text, if (voice.isNotEmpty) 'voice': voice},
          options: Options(
            responseType: ResponseType.bytes,
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(minutes: 5),
          ),
        );
        bytes = resp.data;
      }
      if (bytes == null || bytes.isEmpty) {
        throw Exception('boş yanıt');
      }
      final f = await cache.put(cacheKey, text, bytes);
      if (!mounted || reqId != _ttsReqId) return;
      _ttsUi.value = _TtsUi(playing: index);
      await _ttsPlayer.play(DeviceFileSource(f.path));
    } catch (e) {
      if (mounted && reqId == _ttsReqId) {
        _ttsUi.value = const _TtsUi();
        _showSnack('Ses üretilemedi: ${_errMsg(e)}');
      }
    }
  }

  Future<void> _pickModel() async {
    // Katalog menü açılışta yeniden okunur (3.4 — Ayarlar'da silinen
    // model bayat menüde kalmaz).
    await _loadCatalog();
    final selected = ref.read(chatControllerProvider).modelKey;
    final picked = await _showModelMenu(selected);
    if (picked != null) {
      ref.read(chatControllerProvider.notifier).selectModel(picked);
    }
  }

  /// 21.10 (0.4.0) — bağlantı yenile (Tailscale drop/reconnect):
  /// yeniden attach + restore; sonuç snackbar.
  Future<void> _reconnect() async {
    final ok = await ref.read(chatControllerProvider.notifier).reconnect();
    _showSnack(
      ok
          ? 'Bağlantı kuruldu.'
          : 'Bağlantı kurulamadı — adres/Tailscale kontrol edin.',
    );
  }

  Future<String?> _showModelMenu(String? selected) async {
    final cs = Theme.of(context).colorScheme;
    return showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Model Seç'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, null),
            child: Row(
              children: [
                const Icon(Icons.swap_horiz, size: 18),
                const SizedBox(width: 8),
                Text(
                  'Profil varsayılanı'
                  '${widget.profile.model != "hermes-agent" ? " (${widget.profile.model})" : ""}',
                ),
              ],
            ),
          ),
          for (final e in _catalog)
            SimpleDialogOption(
              key: ObjectKey(e.id),
              onPressed: () => Navigator.pop(ctx, e.id),
              child: Row(
                children: [
                  Icon(
                    e.id == selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    size: 18,
                    color: e.id == selected ? cs.primary : Colors.grey,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(e.label)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _ttsDoneSub?.cancel();
    _ttsPlayer.dispose();
    _ttsUi.dispose();
    _sttTimer?.cancel();
    _recorder.dispose();
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _scrollToBottom() async {
    if (!mounted) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    // await sonrası ListView dispose olmuş olabilir (ekran değişti) —
    // position null iken maxScrollExtent null-check fırlatır.
    if (!mounted || !_scrollCtrl.hasClients) return;
    _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
  }

  /// İlk açılış: ListView.builder lazy — ilk jumpTo'dan sonra yeni satırlar
  /// kurulunca maxScrollExtent büyür; yükseklik sabitlenene kadar tekrar in.
  Future<void> _scrollToBottomStable() async {
    for (var i = 0; i < 25; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 60));
      if (!mounted || !_scrollCtrl.hasClients) return;
      final max = _scrollCtrl.position.maxScrollExtent;
      if (i > 0 &&
          (max - _lastMaxExtent).abs() < 1 &&
          (_scrollCtrl.position.pixels - max).abs() < 1) {
        return;
      }
      _lastMaxExtent = max;
      _scrollCtrl.jumpTo(max);
    }
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  /// Token sayısı: 1000+ iken 19.1k gibi, altındaysa ham sayı (0.5k olmaz).
  static String _fmtTok(int t) =>
      t >= 1000 ? '${(t / 1000).toStringAsFixed(1)}k' : '$t';

  @override
  Widget build(BuildContext context) {
    final chat = ref.watch(chatControllerProvider);
    // 0.3.11 — session restore'u ilk frame'den sonra gelir; 0→N geçişinde
    // bir kez en alta in (restore edilmiş session başta kalmasın).
    ref.listen<ChatState>(chatControllerProvider, (prev, next) {
      if (next.messages.isNotEmpty &&
          (prev == null || prev.messages.isEmpty) &&
          !_didInitialScroll) {
        _didInitialScroll = true;
        _scrollToBottom();
      }
      // 21.10 (0.4.0) — onay kartı oluştu: lazy liste turun (boş) mesajını
      // ekranda tutmayabilir ve klavye butonları kapatır → alta kaydır +
      // klavyeyi kapat. NOT: ChatMessage mutabl — prev/next aynı nesneyi
      // paylaştığı için geçiş field ile izlenir (prev/next karşılaştırması
      // mutation'ı GÖRMEZ).
      final isPending =
          next.messages.isNotEmpty &&
          next.messages.last.approval != null &&
          next.messages.last.approvalChoice == null;
      if (isPending && !_approvalCardShown) {
        _approvalCardShown = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          FocusScope.of(context).unfocus();
          _scrollToBottom();
        });
      } else if (!isPending) {
        _approvalCardShown = false;
      }
      _checkAutoPlay(next.messages);
    });
    logDebug(
      '[BUILD] msgs=${chat.messages.length} busy=${chat.busy} '
      'lastLen=${chat.messages.isEmpty ? -1 : chat.messages.last.content.length} '
      'size=${MediaQuery.sizeOf(context)}',
    );
    String modelLabel;
    if (chat.modelKey == null) {
      modelLabel = widget.profile.model;
    } else {
      final e = _catalog.where((x) => x.id == chat.modelKey).firstOrNull;
      modelLabel = e?.model ?? chat.modelKey!;
    }
    // 3.3 — asıl cevap veren model (runtime.model) farklıysa gösterilir.
    final served = chat.lastServedModel;
    final servedDiffers = served != null && served != modelLabel;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.profile.name),
        actions: [
          // 21.10 (0.4.0) — bağlantı yenile (Tailscale drop/reconnect).
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Bağlantıyı yenile',
            onPressed: chat.busy ? null : _reconnect,
          ),
        ],
      ),
      body: Column(
        children: [
          // 2. satır: runs/compat + model + ctx bilgisi.
          Container(
            width: double.infinity,
            color: Colors.grey.shade900,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                if (chat.caps != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: chat.caps!.supportsRuns
                          ? Colors.green.shade700
                          : Colors.orange.shade700,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      chat.caps!.supportsRuns ? 'runs' : 'compat',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: InkWell(
                    onTap: chat.busy ? null : _pickModel,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade800,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.memory, size: 12),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              modelLabel,
                              style: const TextStyle(fontSize: 11),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 2),
                          const Icon(Icons.arrow_drop_down, size: 14),
                        ],
                      ),
                    ),
                  ),
                ),
                if (servedDiffers)
                  Tooltip(
                    message: 'Asıl cevap veren model (runtime.model)',
                    child: Container(
                      margin: const EdgeInsets.only(left: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.purple.shade900,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '→ $served',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                  ),
                if (chat.lastCtxInput != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.teal.shade900,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'ctx ${chat.lastCtxEstimated ? "~" : ""}${_fmtTok(chat.lastCtxInput!)}',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                if (chat.lastOutputTokens != null)
                  Container(
                    margin: const EdgeInsets.only(left: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.blue.shade900,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'out ${_fmtTok(chat.lastOutputTokens!)}',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
              ],
            ),
          ),
          if (chat.error != null)
            Container(
              width: double.infinity,
              color: Colors.red.shade900,
              padding: const EdgeInsets.all(8),
              child: Text(
                'Hata: ${chat.error}',
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
          // 0.3.19 (async run) — sunucuda işlenen run için durum bandı:
          // kullanıcı çıkabilir (run durmaz); "Yenile" manual poll,
          // "Durdur" run'ı sunucuda iptal eder (Q1a/Q2a).
          if (chat.pending)
            Container(
              width: double.infinity,
              color: Colors.amber.shade900,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Run sunucuda işleniyor — çıkabilirsin, yanıt hazır olunca burada görünür.',
                      style: TextStyle(fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        ref.read(chatControllerProvider.notifier).syncPending(),
                    child: const Text('Yenile', style: TextStyle(fontSize: 12)),
                  ),
                  TextButton(
                    onPressed: () =>
                        ref.read(chatControllerProvider.notifier).stop(),
                    child: const Text(
                      'Durdur',
                      style: TextStyle(fontSize: 12, color: Colors.redAccent),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: chat.messages.isEmpty
                ? const Center(
                    child: Text(
                      'Merhaba! Tailscale ağındaki bu Hermes\'e mesaj gönder.',
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollCtrl,
                    padding: const EdgeInsets.all(12),
                    itemCount: chat.messages.length,
                    itemBuilder: (context, i) {
                      final m = chat.messages[i];
                      final isLast = i == chat.messages.length - 1;
                      return _MessageBubble(
                        message: m,
                        msgIndex: i,
                        isLast: isLast,
                        busy: chat.busy,
                        onChanged: _scrollToBottom,
                        showTts: _tts.enabled,
                        ttsUi: _ttsUi,
                        onSpeak: () => _speakMessage(i, m.content),
                        onCopy: (t) {
                          Clipboard.setData(ClipboardData(text: t));
                          _showSnack('Kopyalandı.');
                        },
                        onShare: (t) async {
                          await SharePlus.instance.share(ShareParams(text: t));
                        },
                        onRegenerate: () => ref
                            .read(chatControllerProvider.notifier)
                            .retryLast(),
                      );
                    },
                  ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _inputCtrl,
                      enabled: !chat.busy,
                      maxLines: null,
                      minLines: 1,
                      decoration: const InputDecoration(hintText: 'Mesaj…'),
                      onSubmitted: (t) {
                        if (t.trim().isEmpty) return;
                        ref.read(chatControllerProvider.notifier).send(t);
                        _inputCtrl.clear();
                        _scrollToBottom();
                      },
                    ),
                  ),
                  if (_stt.enabled) ...[
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: _sttRec ? 'Kaydı bitir' : 'Sesle yaz',
                      onPressed: chat.busy || _sttBusy ? null : _toggleMic,
                      icon: _sttBusy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(_sttRec ? Icons.stop_circle : Icons.mic_none),
                      color: _sttRec ? Colors.redAccent : null,
                    ),
                  ],
                  const SizedBox(width: 8),
                  chat.busy
                      ? IconButton(
                          icon: const Icon(Icons.stop),
                          onPressed: () =>
                              ref.read(chatControllerProvider.notifier).stop(),
                        )
                      : IconButton(
                          icon: const Icon(Icons.send),
                          onPressed: () {
                            final t = _inputCtrl.text;
                            if (t.trim().isEmpty) return;
                            ref.read(chatControllerProvider.notifier).send(t);
                            _inputCtrl.clear();
                            _scrollToBottom();
                          },
                        ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// 0.3.8 — asistan yazısındaki rapor path'leri tıklanabilir link olur;
// tıklanınca sunucudan GET /api/files ile alınır, tam ekran popup'ta
// markdown olarak açılır. (Plan: docs/2026-10-01-md-rapor-popup-plani.md)
final _filePathRe = RegExp(
  r'(?<![\w)(])(~|\.)?/[\w.\-]+(?:/[\w.\-]+)+\.md?(?:\b|(?=[`\s.,:;!?]))',
);

String _linkFilePaths(String text) => text.replaceAllMapped(
  _filePathRe,
  (m) => '[${m[0]}](hermesfile://${m[0]})',
);

/// Kod parçacıkları (tek backtick) ve fenced bloklardaki path'ler link
/// YAPILMAZ — yoksa kod örneği bozulur; backtick'e göre böl, aradaki
/// parçalarda dönüştür, sonra geri birleştir.
String _linkFilePathsSafe(String text) {
  final parts = text.split('`');
  for (var i = 0; i < parts.length; i += 2) {
    parts[i] = _linkFilePaths(parts[i]);
  }
  return parts.join('`');
}

class _TtsUi {
  final int? loading;
  final int? playing;
  const _TtsUi({this.loading, this.playing});
}

class _MessageBubble extends ConsumerWidget {
  final ChatMessage message;
  final int msgIndex;
  final bool isLast;
  final bool busy;
  final VoidCallback onChanged;
  final bool showTts;
  final ValueListenable<_TtsUi> ttsUi;
  final VoidCallback onSpeak;
  final ValueChanged<String> onCopy;
  final Future<void> Function(String) onShare;
  final VoidCallback onRegenerate;

  const _MessageBubble({
    required this.message,
    required this.msgIndex,
    required this.isLast,
    required this.busy,
    required this.onChanged,
    required this.showTts,
    required this.ttsUi,
    required this.onSpeak,
    required this.onCopy,
    required this.onShare,
    required this.onRegenerate,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isUser = message.isUser;
    final cs = Theme.of(context).colorScheme;
    logDebug(
      '[BUBBLE] role=${message.role} status=${message.status} '
      'content=${message.content.length} tools=${message.tools.length}',
    );

    // Streaming sırasında otomatik kaydırma.
    if (!message.isUser &&
        (message.status == MessageStatus.streaming ||
            message.status == MessageStatus.sending)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => onChanged());
    }

    final content = message.content;
    final isStreaming = message.status == MessageStatus.streaming;

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        // 2.3 — uzun basım menüsü (kopyala / paylaş / yeniden üret).
        onLongPress: () => _showMenu(context),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.8,
          ),
          child: Material(
            color: isUser
                ? cs.primary
                : Color.alphaBlend(Colors.white10, cs.surface),
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (message.reasoning != null &&
                      message.reasoning!.isNotEmpty)
                    _ReasoningBlock(text: message.reasoning!),
                  if (message.approval != null)
                    _ApprovalCard(
                      message: message,
                      onChoose: (choice) => ref
                          .read(chatControllerProvider.notifier)
                          .respondApproval(choice),
                    ),
                  // 21.10 (0.4.0) — tool kutuları yatay sarar (Wrap) ve
                  // dokunma detay popup'ı açar. Wrap sınırsız genişlik
                  // verdiği için chip içi Flexible KULLANILAMAZ
                  // (ConstrainedBox — rapor §4 tuzağı).
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final t in message.tools)
                        _ToolChip(
                          step: t,
                          nth: message.tools
                              .where((x) => x.name == t.name)
                              .toList()
                              .indexOf(t),
                          message: message,
                          sessionId: ref.read(chatControllerProvider).sessionId,
                          client: ref
                              .read(chatControllerProvider.notifier)
                              .client,
                        ),
                    ],
                  ),
                  _buildBody(content, isUser, isStreaming, cs, context, ref),
                  if (showTts &&
                      !isUser &&
                      content.trim().isNotEmpty &&
                      message.status == MessageStatus.complete)
                    ValueListenableBuilder<_TtsUi>(
                      valueListenable: ttsUi,
                      builder: (_, ui, _) {
                        final ttsLoading = ui.loading == msgIndex;
                        final ttsPlaying = ui.playing == msgIndex;
                        return Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: InkWell(
                            onTap: onSpeak,
                            borderRadius: BorderRadius.circular(12),
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (ttsLoading)
                                    const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  else
                                    Icon(
                                      ttsPlaying
                                          ? Icons.stop_circle_outlined
                                          : Icons.volume_up_outlined,
                                      size: 20,
                                      color: ttsPlaying
                                          ? Colors.amber
                                          : Colors.grey.shade400,
                                    ),
                                  if (ttsLoading) ...[
                                    const SizedBox(width: 6),
                                    const Text(
                                      'Ses hazırlanıyor…',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: Colors.grey,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(
    String content,
    bool isUser,
    bool isStreaming,
    ColorScheme cs,
    BuildContext context,
    WidgetRef ref,
  ) {
    if (content.isNotEmpty) {
      // 0.3.8 — asistan yazısındaki rapor path'leri link'e çevrilir;
      // hermesfile:// tıklaması _onLinkTap üzerinden popup'a gider.
      final display = isUser ? content : _linkFilePathsSafe(content);
      final body = isUser
          ? SelectableText(
              content,
              style: TextStyle(color: cs.onPrimary, fontSize: 15),
            )
          : MarkdownWidget(
              data: display,
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              config: _mdDarkConfig(
                codeBuilder: (code, language) => _CodeBlock(
                  code: code,
                  language: language,
                  onCopy: (t) => onCopy(t),
                ),
                onLinkTap: (url) => _onLinkTap(context, url, ref),
              ),
            );
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: body),
          if (isStreaming)
            const Padding(
              padding: EdgeInsets.only(left: 2),
              child: Text('▋', style: TextStyle(color: Colors.amber)),
            ),
        ],
      );
    }
    if (isStreaming || message.status == MessageStatus.sending) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 4),
        child: SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (message.status == MessageStatus.error) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Yanıt alınamadı.',
            style: TextStyle(color: Colors.redAccent),
          ),
          if (message.errorText != null && message.errorText!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: SelectableText(
                message.errorText!,
                style: const TextStyle(fontSize: 12, color: Colors.redAccent),
              ),
            ),
          if (isLast && !busy)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: FilledButton.tonal(
                onPressed: onRegenerate,
                child: const Text('Tekrar dene'),
              ),
            ),
        ],
      );
    }
    // 0.3.19 (async run) — sunucuda işleniyor (canlı akış yok):
    // spinner + dürüst durum; yanıt resume/poll ile iner.
    if (message.status == MessageStatus.pending) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
          const Text(
            'Sunucuda işleniyor… (arka planda)',
            style: TextStyle(fontSize: 12, color: Colors.amber),
          ),
        ],
      );
    }
    // 0.3.19 — run sunucuda başarısız bitti: hata + "Yeniden gönder".
    if (message.status == MessageStatus.failed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Yanıt alınamadı.',
            style: TextStyle(color: Colors.redAccent),
          ),
          if (message.errorText != null && message.errorText!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: SelectableText(
                message.errorText!,
                style: const TextStyle(fontSize: 12, color: Colors.redAccent),
              ),
            ),
          if (isLast && !busy)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: FilledButton.tonal(
                onPressed: onRegenerate,
                child: const Text('Yeniden gönder'),
              ),
            ),
        ],
      );
    }
    return const SizedBox.shrink();
  }

  /// 0.3.8 — markdown link tıklaması: `hermesfile://<path>` sunucudan
  /// çekilip tam ekran popup'ta markdown olarak açılır; normal linkler
  /// sistem tarayıcısına gider.
  void _onLinkTap(BuildContext context, String url, WidgetRef ref) {
    if (url.startsWith('hermesfile://')) {
      final path = url.substring('hermesfile://'.length);
      final client = ref.read(chatControllerProvider.notifier).client;
      if (client == null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Sunucuya bağlı değil.')));
        return;
      }
      final title =
          path.split('/').where((s) => s.isNotEmpty).lastOrNull ?? path;
      showDialog<void>(
        context: context,
        builder: (_) => _FilePopup(path: path, title: title, client: client),
      );
      return;
    }
    _confirmOpenLink(context, url);
  }

  Future<void> _confirmOpenLink(BuildContext context, String url) async {
    if (!isSafeExternalUrl(url)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Desteklenmeyen bağlantı şeması.')),
      );
      return;
    }
    final host = externalLinkHost(url);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Bağlantı açılsın mı?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Hedef: $host',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            SelectableText(
              url,
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Aç'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } on Exception {
      // Bozuk/desteklenmeyen şema — sessiz geç.
    }
  }

  void _showMenu(BuildContext context) {
    final text = message.content.trim();
    final canRegen =
        !message.isUser &&
        isLast &&
        !busy &&
        (text.isNotEmpty || message.status == MessageStatus.failed);
    final canShare = !message.isUser && text.isNotEmpty;
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (text.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.copy),
                title: const Text('Kopyala'),
                onTap: () {
                  Navigator.pop(ctx);
                  onCopy(text);
                },
              ),
            if (canShare)
              ListTile(
                leading: const Icon(Icons.ios_share),
                title: const Text('Paylaş'),
                onTap: () {
                  Navigator.pop(ctx);
                  onShare(text);
                },
              ),
            if (canRegen)
              ListTile(
                leading: const Icon(Icons.refresh),
                title: const Text('Yeniden üret'),
                onTap: () {
                  Navigator.pop(ctx);
                  onRegenerate();
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// Kod bloğu: dil etiketi + kopyala butonu (2.2).
class _CodeBlock extends StatelessWidget {
  final String code;
  final String? language;
  final ValueChanged<String> onCopy;

  const _CodeBlock({required this.code, this.language, required this.onCopy});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: Colors.grey.shade900,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (language != null && language!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    language!,
                    style: const TextStyle(fontSize: 11, color: Colors.teal),
                  ),
                ),
              const Spacer(),
              IconButton(
                tooltip: 'Kodu kopyala',
                iconSize: 16,
                icon: const Icon(Icons.copy, color: Colors.grey),
                onPressed: () => onCopy(code),
              ),
              const SizedBox(width: 4),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: SelectableText(
              code,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: Colors.grey,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 0.3.8 — tam ekran md/txt dosya görüntüleyici. İçeriği sunucudan
/// (GET /api/files) çeker; yüklenirken spinner, hatada mesaj + yeniden dene,
/// başarıda `MarkdownWidget(shrinkWrap: true)` + kaydırma. [client] null
/// olamaz (çağıran taraf bağlanımlı olduğunu doğrular).
class _FilePopup extends StatefulWidget {
  final String path;
  final String title;
  final HermesClient client;
  const _FilePopup({
    required this.path,
    required this.title,
    required this.client,
  });

  @override
  State<_FilePopup> createState() => _FilePopupState();
}

class _FilePopupState extends State<_FilePopup> {
  String? _content;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _content = null;
      _error = null;
    });
    try {
      final text = await widget.client.fetchFile(widget.path);
      if (!mounted) return;
      setState(() => _content = text);
    } on HermesApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = _friendlyError(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Dosya yüklenemedi.');
    }
  }

  String _friendlyError(HermesApiException e) {
    switch (e.statusCode) {
      case 404:
        return 'Dosya bulunamadı (yok ya da izinli kök dışı).';
      case 400:
        if (e.message.contains('absolute')) {
          return 'Geçersiz yol biçimi: ${e.message}';
        }
        return 'Desteklenmeyen dosya türü (yalnız .md/.txt).';
      case 401:
      case 403:
        return 'Erişim reddedildi.';
      case 413:
        return 'Dosya çok büyük (2 MB sınırı).';
      default:
        return e.message.isEmpty ? 'Dosya yüklenemedi.' : e.message;
    }
  }

  @override
  Widget build(BuildContext context) {
    final loading = _content == null && _error == null;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title, overflow: TextOverflow.ellipsis),
            if (widget.path != widget.title)
              Text(
                widget.path,
                style: const TextStyle(fontSize: 10, color: Colors.grey),
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
      ),
      body: loading
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(),
              ),
            )
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      color: Colors.redAccent,
                      size: 40,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.redAccent),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: _load,
                      child: const Text('Tekrar dene'),
                    ),
                  ],
                ),
              ),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: MarkdownWidget(
                data: _content!,
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                config: _mdDarkConfig(
                  codeBuilder: (code, language) => _CodeBlock(
                    code: code,
                    language: language,
                    onCopy: (t) => _copyCode(t, context),
                  ),
                ),
              ),
            ),
    );
  }

  void _copyCode(String t, BuildContext context) {
    Clipboard.setData(ClipboardData(text: t));
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Kopyalandı.')));
  }
}

class _ReasoningBlock extends StatefulWidget {
  final String text;
  const _ReasoningBlock({required this.text});

  @override
  State<_ReasoningBlock> createState() => _ReasoningBlockState();
}

class _ReasoningBlockState extends State<_ReasoningBlock> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: Colors.blueGrey.shade900,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _open ? Icons.expand_more : Icons.expand_less,
                    size: 16,
                    color: Colors.blueAccent,
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.psychology, size: 14),
                  const SizedBox(width: 4),
                  const Text(
                    'Düşünme',
                    style: TextStyle(fontSize: 11, color: Colors.blueAccent),
                  ),
                ],
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Text(
                widget.text,
                style: const TextStyle(
                  fontSize: 12,
                  // 21.10 — eski Colors.blueGrey ~3.4:1 idi (12px italic,
                  // sınırda); shade300 (~#90A4AE) ~5:1.
                  color: _thinkingText,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 21.10 (0.4.0) — tool chip: ad + durum; dokunma detay popup'ı açar.
/// Wrap altında (rapor §4) Flexible YOK → ConstrainedBox + ellipsis.
class _ToolChip extends StatelessWidget {
  final ToolStep step;

  /// Aynı adı taşıyan tool'ların arasında sıra (transcript eşleştirmesi).
  final int nth;
  final ChatMessage message;
  final String? sessionId;

  /// "Tam sonucu getir" için bağlı istemci (chat controller'dan).
  final HermesClient? client;
  const _ToolChip({
    required this.step,
    required this.nth,
    required this.message,
    this.sessionId,
    this.client,
  });

  @override
  Widget build(BuildContext context) {
    final color = step.done
        ? (step.error ? Colors.red.shade400 : Colors.green.shade400)
        : Colors.amber.shade400;
    return GestureDetector(
      onTap: () => _showDetail(context),
      child: Container(
        margin: const EdgeInsets.only(bottom: 0),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          border: Border.all(color: color),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (step.done)
              Icon(
                step.error ? Icons.error : Icons.check,
                size: 12,
                color: color,
              )
            else
              const SizedBox(
                width: 10,
                height: 10,
                child: CircularProgressIndicator(strokeWidth: 1.5),
              ),
            const SizedBox(width: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: Text(
                step.name,
                style: TextStyle(fontSize: 11, color: color),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showDetail(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _ToolDetailPopup(
        step: step,
        nth: nth,
        sessionId: sessionId,
        client: client,
      ),
    );
  }
}

/// 21.10 (0.4.0) — tool detay popup (T1 + tembel T2):
/// adı + durum, birincil argüman, sonuç özeti (≤500 kr), süre, hata +
/// kopyala; "Tam sonucu getir" transcript'ten tam gövdeyi çeker
/// (20 KB cap + "devamı var"; markdown render edilmez). `_FilePopup`
/// akışı (spinner/hata/tekrar dene) şablonu.
class _ToolDetailPopup extends StatefulWidget {
  final ToolStep step;
  final int nth;
  final String? sessionId;
  final HermesClient? client;
  const _ToolDetailPopup({
    required this.step,
    required this.nth,
    this.sessionId,
    this.client,
  });

  @override
  State<_ToolDetailPopup> createState() => _ToolDetailPopupState();
}

class _ToolDetailPopupState extends State<_ToolDetailPopup> {
  static const _fullCap = 20000;
  String? _full;
  int _fullTotal = 0;
  String? _fullError;
  bool _loading = false;

  @override
  Widget build(BuildContext context) {
    final step = widget.step;
    final statusColor = step.done
        ? (step.error ? Colors.redAccent : Colors.green.shade400)
        : Colors.amber;
    final durLabel = step.durationSec != null
        ? (step.durationSec! >= 10
              ? '${step.durationSec!.toStringAsFixed(0)} sn'
              : '${step.durationSec!.toStringAsFixed(1)} sn')
        : null;
    final canFetchFull =
        widget.client != null && widget.sessionId != null && step.done;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.55,
      minChildSize: 0.35,
      maxChildSize: 0.9,
      builder: (context, scrollCtrl) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Icon(
                  step.done
                      ? (step.error ? Icons.error : Icons.check_circle_outline)
                      : Icons.sync,
                  size: 18,
                  color: statusColor,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    step.name,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Kapat'),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              children: [
                if (durLabel != null || step.done)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      [
                        step.done ? 'Tamamlandı' : 'Çalışıyor…',
                        ?durLabel,
                        if (step.error) 'HATA',
                      ].join(' · '),
                      style: TextStyle(
                        fontSize: 12,
                        color: step.error ? Colors.redAccent : Colors.grey,
                      ),
                    ),
                  ),
                _section(context, 'Argüman', step.argsPreview),
                if (_full != null)
                  _section(
                    context,
                    'Tam sonuç',
                    _full,
                    more: _fullTotal > _fullCap
                        ? '… ($_fullTotal karakterin $_fullCap ilk karakteri)'
                        : null,
                  )
                else
                  _section(context, 'Sonuç', step.resultPreview ?? '(yok)'),
                if (_fullError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _fullError!,
                            style: const TextStyle(color: Colors.redAccent),
                          ),
                        ),
                        TextButton(
                          onPressed: _fetchFull,
                          child: const Text('Tekrar dene'),
                        ),
                      ],
                    ),
                  ),
                if (canFetchFull && _full == null && !step.error)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      children: [
                        if (_loading)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        const SizedBox(width: 8),
                        TextButton.icon(
                          onPressed: _loading ? null : _fetchFull,
                          icon: const Icon(
                            Icons.file_download_outlined,
                            size: 16,
                          ),
                          label: const Text('Tam sonucu getir'),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(
    BuildContext context,
    String title,
    String? value, {
    String? more,
  }) {
    final text = (value == null || value.isEmpty) ? '(boş)' : value;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: Colors.grey,
                ),
              ),
              const Spacer(),
              if (value != null && value.isNotEmpty)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.copy, size: 14, color: Colors.grey),
                  tooltip: 'Kopyala',
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: text));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Kopyalandı.')),
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: 2),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.grey.shade900,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  text,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: _textOnDark,
                  ),
                ),
                if (more != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      more,
                      style: const TextStyle(fontSize: 10, color: Colors.grey),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// T2 tembel: transcript'ten aynı adlı tool'un [widget.nth]'inci sonucu.
  /// Eşleştirme sıraya dayanır (rapor §8 — kabul edilen risk).
  Future<void> _fetchFull() async {
    final client = widget.client;
    final sessionId = widget.sessionId;
    if (client == null || sessionId == null || _loading) return;
    setState(() {
      _loading = true;
      _fullError = null;
    });
    try {
      final rows = await client.sessionMessages(sessionId);
      var seen = 0;
      String? hit;
      for (final r in rows) {
        if (r['role']?.toString() != 'tool') continue;
        if (r['tool_name']?.toString() != widget.step.name) continue;
        if (seen == widget.nth) {
          hit = r['content']?.toString() ?? '';
          break;
        }
        seen++;
      }
      if (!mounted) return;
      if (hit == null) {
        setState(() {
          _fullError = 'Transcript\'te bu araç sonucu bulunamadı.';
          _loading = false;
        });
        return;
      }
      final fullText = hit;
      setState(() {
        _fullTotal = fullText.length;
        _full = fullText.length > _fullCap
            ? fullText.substring(0, _fullCap)
            : fullText;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _fullError = 'Tam sonuç alınamadı.';
        _loading = false;
      });
    }
  }
}

/// 21.10 (0.4.0) — run onay kartı (approval.request): sunucu agent'in
/// tehlikeli komutunu onaya sunar; butonlar event'in `choices` alt
/// kümesinden. Cevap POST /v1/runs/{id}/approval (controller).
/// Sunucu timeout fail-closed: cevap gelmezse komut çalışmaz.
bool approvalNeedsConfirm(String choice) =>
    choice == 'session' || choice == 'always';

class _ApprovalCard extends StatelessWidget {
  final ChatMessage message;
  final ValueChanged<String> onChoose;
  const _ApprovalCard({required this.message, required this.onChoose});

  static const _labels = {
    'once': 'Bu sefer',
    'session': 'Bu oturum için',
    'always': 'Her zaman',
    'deny': 'Reddet',
  };

  @override
  Widget build(BuildContext context) {
    final ap = message.approval!;
    final choices = (ap['choices'] as List? ?? const [])
        .map((e) => e.toString())
        .toList();
    final command = ap['command']?.toString() ?? '';
    final description = ap['description']?.toString();
    final resolved = message.approvalChoice;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(
          color: resolved == null ? Colors.purple.shade300 : Colors.grey,
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.verified_user_outlined,
                size: 16,
                color: Colors.purpleAccent,
              ),
              const SizedBox(width: 6),
              const Text(
                'Onay gerekiyor',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Colors.purpleAccent,
                ),
              ),
            ],
          ),
          if (description != null && description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                description,
                style: const TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
          if (command.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 6),
              constraints: const BoxConstraints(maxHeight: 180),
              decoration: BoxDecoration(
                color: Colors.grey.shade900,
                borderRadius: BorderRadius.circular(6),
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(8),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SelectableText(
                    command,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      color: _textOnDark,
                    ),
                  ),
                ),
              ),
            ),
          if (resolved != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Karar: ${_labels[resolved] ?? resolved}',
                style: const TextStyle(fontSize: 12, color: _mutedOnDark),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final c in choices)
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.grey.shade800,
                        foregroundColor: c == 'deny'
                            ? Colors.redAccent
                            : Colors.purpleAccent,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        textStyle: const TextStyle(fontSize: 12),
                      ),
                      onPressed: () => _choose(context, c),
                      child: Text(_labels[c] ?? c),
                    ),
                ],
              ),
            ),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Sunucuda cevap verilmezse (zaman aşımı) komut çalışmaz.',
              style: TextStyle(fontSize: 10, color: Colors.grey),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _choose(BuildContext context, String c) async {
    logDebug('[APR] BUTTON tap $c');
    final ap = message.approval!;
    final command = ap['command']?.toString() ?? '';
    if (approvalNeedsConfirm(c)) {
      final scope = c == 'always'
          ? 'her zaman (sunucu ayarına yazılacak)'
          : 'bu oturumun geri kalanı için';
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Onayla: ${_labels[c] ?? c}'),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Bu komut $scope onaylanacak:'),
                const SizedBox(height: 8),
                Container(
                  constraints: const BoxConstraints(maxHeight: 200),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade900,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      command,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        color: _textOnDark,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Vazgeç'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Onayla'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      if (!context.mounted) return;
      final authed = await BiometricGate.authorize('Komut onayını doğrula');
      if (!authed) return;
      if (!context.mounted) return;
    }
    onChoose(c);
  }
}

/// Profil + session seçimiyle bağlanan sohbet ekranı.
/// 1.4 — bağlanamamazlıkta "Yeniden dene" ekranı; 1.2 — run sürerken
/// çıkış engellenir (onay diyaloğuyla stop + çıkış).
class SessionChat extends ConsumerStatefulWidget {
  final HermesProfile profile;
  final String? sessionId;
  const SessionChat({
    super.key,
    required this.profile,
    required this.sessionId,
  });

  @override
  ConsumerState<SessionChat> createState() => _SessionChatState();
}

class _SessionChatState extends ConsumerState<SessionChat>
    with WidgetsBindingObserver {
  bool _ready = false;
  bool _attachOk = false;
  // dispose'ta ref.read kullanılamaz (widget unmounted); notifier'ı
  // field'da tut (riverpod uyarısı 2026-09-29 log'da: "Bad state: Using ref
  // when a widget is about to or has been unmounted").
  ChatController? _chatNotifier;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 0.8.0 — oda takibi: bu oturumun chat ekranındayken bildirim bastır.
    // Servis çalışmıyorsa sendData no-op; main taraf RunPresence güncellenir.
    sendMonitorFocus(widget.sessionId);
    _chatNotifier = ref.read(chatControllerProvider.notifier);
    _connect();
  }

  /// 0.3.19 (async run) — uygulama ön plana dönerse askındaki run'ları
  /// hemen senkronla (Q3a: bildirim yok, açılışta senkron).
  /// 0.8.0 — oda/bildirim bastırma takibi de burada yürür.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      RunPresence.foreground = true;
      // Yeni oturumda widget.sessionId null kalır; gerçek kimlik controller
      // state'indedir (0.8.0: 202 kancası oda focus'u da kurar).
      sendMonitorFocus(_chatNotifier?.currentSessionId ?? widget.sessionId);
      _chatNotifier?.syncPending();
    } else {
      // Ekrandan ayrıldı/arka plan: arka plan monitor'ü bildirim atmalı.
      RunPresence.foreground = false;
      sendMonitorFocus(null);
    }
  }

  Future<void> _connect() async {
    final store = ref.read(profileStoreProvider);
    final key = await store.apiKeyFor(widget.profile.id);
    if (key == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Bu profil için anahtar yok.')),
        );
        Navigator.pop(context);
      }
      return;
    }
    await store.touch(widget.profile.id);
    final fileKey = await store.fileKeyFor(widget.profile.id) ?? '';
    final notifier = ref.read(chatControllerProvider.notifier);
    final ok = await notifier.attach(
      widget.profile,
      key,
      widget.sessionId,
      fileServerKey: fileKey,
    );
    if (!ok) {
      if (mounted) {
        setState(() {
          _attachOk = false;
          _ready = true;
        });
      }
      return;
    }
    if (widget.sessionId != null) {
      await notifier.restoreSession(widget.sessionId!);
      await notifier.restoreMessages(widget.sessionId!);
    }
    if (mounted) {
      setState(() {
        _attachOk = true;
        _ready = true;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    sendMonitorFocus(null); // 0.8.0 — ekrandan çıkıldı: oda bırakıldı
    _chatNotifier?.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!_attachOk) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.profile.name)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cloud_off, size: 48, color: Colors.orange),
                const SizedBox(height: 12),
                const Text(
                  'Sunucuya bağlanılamadı.',
                  style: TextStyle(fontSize: 16),
                ),
                const SizedBox(height: 8),
                Text(
                  widget.profile.normalizedBaseUrl,
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Adres ve Tailscale bağlantısını kontrol edin.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilledButton.icon(
                      onPressed: () => setState(() => _connect()),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Yeniden dene'),
                    ),
                    const SizedBox(width: 12),
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Geri'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }
    // 0.3.19 (async run) — çıkış ARTIK ENGELLENMEZ: run sunucuda devam
    // eder, pending kaydı + resume senkronu geri kalanı çözer (Q1a:
    // ekran açıkken canlı akış korunur; "Durdur" yalnız açık eylemle).
    return ChatScreenShell(profile: widget.profile);
  }
}
