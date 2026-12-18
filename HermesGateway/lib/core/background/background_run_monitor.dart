import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../api/hermes_client.dart';
import '../log.dart';
import '../notifications/notifications.dart';
import '../storage/pending_run_store.dart';
import '../storage/profile_store.dart';

/// 0.8.0 — arka plan run monitor'ü (danışmanlık kararı E / vizyon Faz 1).
///
/// FGS (dataSync) + ayrı engine'de task handler: PendingRunStore'u okur,
/// ~8 sn'de bir GET /v1/runs/{id} çeker; durum değişince (tamamlandı /
/// başarısız / onay bekliyor) bildirim atar; bekleyen run kalmayınca
/// servisi kendisi durdurur. Android 15 dataSync kotası → onDestroy
/// (isTimeout) → tek bilgilendirme bildirimi.
///
/// Monitor store'a READ-ONLY'dır (UI syncPending ile yazış yarışması sıfır);
/// tekilleştirme in-memory harita + runId'den türetilen bildirim ID'si.
///
/// Bastırma modeli (0.8.0 — "iki tık onayı"): notifiable durum İLK görülüşte
/// BEKLETİLİR (pendingAlerts); aynı durum bir tık sonra hâlâ store'daysa
/// bildirilir. Tur normal bittiyse tail record'u temizler → onay tükener →
/// kullanıcı ekranı izliyordu, bildirim düşmez. Ana isolate ani öldüyse
/// record kalır → ikinci tıkta bildirilir. Task-taraflı oda mesajı
/// BİLİNÇLİ olarak YOK: ani öldürmede lifecycle mesajları teslim edilmiyor
/// (emülatör Test B'de kanıtlandı), stale oda güvenilmez.

const _serviceId = 0x4847; // 'HG'
const _pollIntervalMs = 8000;
const _errorPollCap = 60; // ~8 dk kesintisiz hata → bırak; resume catch-up yedek.

// ===================== Main isolate tarafı =====================

/// Main isolate varlık takibi (bildirim bastırma için). Process her zaman
/// ön plandan başladığından başlangıç değeri true; lifecycle observer'lar
/// (chat ekranı) false'a çeker.
class RunPresence {
  RunPresence._();

  static bool foreground = true;
  static String? focusedSession;
}

/// Monitor'ü başlat: bekleyen run varsa + servis çalışmıyorsa.
/// Uygulama ön plandayken çağrılmalı (Android 12+ FGS arka plandan
/// başlatmayı yasaklar — danışmanlık q3c).
Future<void> ensureRunMonitor({String? focusSessionId}) async {
  if (!Platform.isAndroid) return;
  // Yeni oturumda widget.sessionId 202'ye kadar null'dır; gerçek kimlik
  // (conv-*) burada odaya yazılır — tail bildiriminin bastırması bunu kullanır.
  if (focusSessionId != null) RunPresence.focusedSession = focusSessionId;
  try {
    if (await FlutterForegroundTask.isRunningService) return;
    final runs = await PendingRunStore().list();
    if (runs.isEmpty) return;
    await _requestNotificationPermission();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'run_progress',
        channelName: 'Run Progress',
        channelDescription: 'Run izlenirken arka planda gösterilir.',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
        playSound: false,
        enableVibration: false,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(_pollIntervalMs),
        // Danışmanlık v1: açılışta otomatik başlatma yok (Android 15 dataSync
        // boot'tan başlatmayı da yasaklar).
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        // Kısmi wakelock yalnız servis ayakta iken (= bekleyen run varken).
        allowWakeLock: true,
        allowWifiLock: false,
        // Beklenmedik öldürme sonrası yeniden başlat (RestartReceiver); o
        // durumda task handler store'u kendisi okuyup devam eder.
        allowAutoRestart: true,
        // stopWithTask BILEREK set edilmiyor → recents'tan kaydırınca servis
        // yaşamaya devam eder (danışmanlık kararı).
      ),
    );
    final result = await FlutterForegroundTask.startService(
      serviceId: _serviceId,
      serviceTypes: const [ForegroundServiceTypes.dataSync],
      notificationTitle: 'Hermes Gateway',
      notificationText: 'Run izleniyor — bitince haber verilecek',
      callback: runMonitorCallback,
    );
    // Kota aşımı / başlatma reddi → sessiz kal; resume catch-up yedekte
    // kalır (danışmanlık q3d).
    if (result is ServiceRequestFailure) {
      logDebug('[MON] startService başarısız: ${result.error}');
    }
  } catch (e) {
    logDebug('[MON] ensureRunMonitor: $e');
  }
}

/// Oda takibi (0.8.0): chat ekranı lifecycle/initState/dispose + 202 kancası
/// RunPresence.focusedSession'i günceller; tail bildiriminin bastırılması
/// buna dayanır. Task isolate'e mesaj GÖNDERİLMEZ (aşağıdaki model notu).
void sendMonitorFocus(String? sessionId) {
  RunPresence.focusedSession = sessionId;
}

/// Main-taraflı bitiş bildirimi: run SSE üzerinden normal bittiğinde record
/// tur sonu temizlenir — monitor geçişi GÖREMEZ → burada bildir.
/// Kullanıcı o oturumun chat ekranındaysa ve uygulama ön plandaysa bastır.
/// [status]: 'completed' (hata yok) veya 'failed' (run.failed event'i geldi).
void notifyRunFinishedLocally({
  required String profileId,
  required String sessionId,
  required String runId,
  required String status,
}) {
  if (RunPresence.foreground && RunPresence.focusedSession == sessionId) {
    return;
  }
  Notifications.postRunAlert(
    id: Notifications.alertId(runId),
    body: Notifications.bodyFor(status),
    profileId: profileId,
    sessionId: sessionId,
    runId: runId,
    status: status,
  );
}

Future<void> _requestNotificationPermission() async {
  try {
    final perm = await FlutterForegroundTask.checkNotificationPermission();
    if (perm != NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
      // Reddedilirse: FGS yine çalışır ama uyarı bildirimleri görünmez —
      // kabul edilebilir trade-off (danışmanlık E); resume catch-up yürükte.
    }
  } catch (e) {
    logDebug('[MON] bildirim izni: $e');
  }
}

// ===================== Task isolate tarafı =====================

@pragma('vm:entry-point')
void runMonitorCallback() {
  FlutterForegroundTask.setTaskHandler(RunMonitorTaskHandler());
}

class RunMonitorTaskHandler extends TaskHandler {
  static const _notifiable = {
    'completed',
    'failed',
    'interrupted',
    'cancelled',
    'waiting_for_approval',
  };
  static const _settled = {'completed', 'failed', 'interrupted', 'cancelled'};

  final _notified = <String, String>{}; // runId → bildirilen son durum
  /// İlk görülüşi onay bekleyen durum (runId → status): bir tık sonra aynı
  /// durum hâlâ store'daysa BİLDİR; record bu arada temizlendiyse (tail/UI —
  /// kullanıcı ekranı izledi) AT.
  final _pendingAlerts = <String, String>{};
  final _clients = <String, HermesClient>{}; // profileId → client
  bool _polling = false;
  int _consecutiveErrors = 0;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    logDebug('[MON] onStart starter=${starter.name}');
    await _poll();
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    _poll(); // Asenkron; _polling guard'ı üst üste binmeyi engeller.
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    logDebug('[MON] onDestroy isTimeout=$isTimeout');
    if (isTimeout) {
      // Android 15 dataSync 6 saat/24 saat kotası: tek bilgilendirme
      // (danışmanlık metni). Native taraf servisi zaten durdurdu.
      await Notifications.postRunAlert(
        id: 0x4848,
        body:
            'Arka plan izleme süresi doldu; uygulamayı açınca senkronize edilecek.',
        profileId: '',
        sessionId: '',
        runId: 'timeout',
        status: 'timeout',
      );
    }
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    try {
      final runs = await PendingRunStore().list();
      if (runs.isEmpty) {
        await _stopService();
        return;
      }
      final profileStore = ProfileStore();
      final profiles = {
        for (final p in await profileStore.listProfiles()) p.id: p,
      };
      var allSettled = true;
      var errored = false;
      final seenIds = <String>{};
      for (final run in runs) {
        seenIds.add(run.runId);
        final profile = profiles[run.profileId];
        if (profile == null) continue; // Profil silinmiş → yetim kayıt.
        final secret = await profileStore.apiKeyFor(run.profileId);
        if (secret == null) continue;
        final client = _clients.putIfAbsent(
          run.profileId,
          () => HermesClient(
            baseUrl: profile.baseUrl,
            apiKey: (secret),
            // Bağlı-tunnel yavaşlığında poll'ün kilitlememesi için kısa
            // zaman aşımları (varsayılan client'ta receiveTimeout yok).
            dio: Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 30),
            )),
          ),
        );
        String? status;
        var gone = false;
        try {
          status = (await client.runStatus(run.runId))['status'] as String?;
          _consecutiveErrors = 0;
        } on HermesApiException catch (e) {
          if (e.statusCode == 404) {
            gone = true; // Sunucu durum penceresi doldu; UI resume'da temizler.
          } else {
            errored = true;
          }
        } catch (_) {
          errored = true; // Ağ hatası (tunnel koptu?) → sonraki tick'te dene.
        }
        if (gone) continue; // Süresi dolmuş: bildirimi yok, duruşu engellemez.
        if (status == null) {
          errored = true;
          continue;
        }
        if (_notifiable.contains(status) && _notified[run.runId] != status) {
          if (_pendingAlerts[run.runId] == status) {
            // İkinci tık onayı: record hâlâ burada (tail temizlemedi →
            // ana isolate bu turu bitirene kadar ulaşamadı) → bildir.
            _pendingAlerts.remove(run.runId);
            _notified[run.runId] = status;
            await Notifications.postRunAlert(
              id: Notifications.alertId(run.runId),
              body: Notifications.bodyFor(status),
              profileId: run.profileId,
              sessionId: run.sessionId,
              runId: run.runId,
              status: status,
            );
          } else {
            // İlk görülüşi: bir tık bekle — tail/UI record'u temizlerse
            // kullanıcı izliyordu, bildirim gürültüsü olmasın.
            _pendingAlerts[run.runId] = status;
            allSettled = false;
          }
        }
        if (!_settled.contains(status)) allSettled = false;
      }
      // Record kaybolmuşsa (tail/UI temizledi) onay bekleyen uyarı geçersiz.
      _pendingAlerts.removeWhere((id, _) => !seenIds.contains(id));
      if (errored) {
        // Hata bildirimi YOK (danışmanlık: spam yapılmaz) — sayacı tut,
        // kapak aşılırsa servisi bırak (resume catch-up yedekte).
        _consecutiveErrors++;
        if (_consecutiveErrors == 10) {
          logDebug('[MON] 10 ardışık hatalı poll (tunnel koptu?)');
        }
        if (_consecutiveErrors >= _errorPollCap) {
          logDebug('[MON] hata kapağı — monitor bırakılıyor');
          await _stopService();
        }
      } else {
        _consecutiveErrors = 0;
        if (allSettled) await _stopService();
      }
    } catch (e) {
      logDebug('[MON] poll: $e');
    } finally {
      _polling = false;
    }
  }

  Future<void> _stopService() async {
    try {
      await FlutterForegroundTask.stopService();
    } catch (e) {
      logDebug('[MON] stopService: $e');
    }
  }
}