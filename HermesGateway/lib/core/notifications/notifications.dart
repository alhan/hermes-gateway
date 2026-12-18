import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../log.dart';

/// 0.8.0 — bildirim altyapısı (vizyon Faz 1 / danışmanlık kararı E).
///
/// Main isolate sorumlulukları: kanal kurulumu, initialize + tap yönlendirme,
/// soğuk başlatma (bildirimden açıldıysa oturumu aç). Task isolate tarafı
/// (FGS monitor) [postRunAlert]/[runAlertId] yardımcılarını doğrudan kullanır;
/// task isolate'da initialize() ÇAĞRILMAZ — tap dispatcher anahtarını ezerdi.
class Notifications {
  Notifications._();

  /// Run uyarıları için yüksek önem kanalı (tamamlandı / başarısız / onay).
  static const alertsChannelId = 'run_alerts';
  static const alertsChannelName = 'Run Bildirimleri';
  static const alertsChannelDescription =
      'Run tamamlandı, başarısız oldu veya onay bekliyor.';

  static const runAlertsChannel = AndroidNotificationChannel(
    alertsChannelId,
    alertsChannelName,
    description: alertsChannelDescription,
    importance: Importance.high,
  );

  static final _fln = FlutterLocalNotificationsPlugin();

  /// Tap → oturum açma için global navigator anahtarı (main.dart MaterialApp).
  static final navigatorKey = GlobalKey<NavigatorState>();

  /// main.dart ayarlar: payload (json: profileId/sessionId/runId) → oturum aç.
  static Future<void> Function(String payload)? onOpenSession;

  static Future<void> init() async {
    try {
      await _fln.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
        onDidReceiveNotificationResponse: (response) {
          final payload = response.payload;
          if (payload != null) onOpenSession?.call(payload);
        },
      );
      await _fln
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(runAlertsChannel);
      // Soğuk başlatma: bildirim tap'i uygulamayı başlattıysa ilk frame'de aç.
      final launch = await _fln.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp == true) {
        final payload = launch!.notificationResponse?.payload;
        if (payload != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            onOpenSession?.call(payload);
          });
        }
      }
    } catch (e) {
      logDebug('[NOTIF] init: $e');
    }
  }

  /// Run uyarısı gönder (main + task isolate ortak).
  static Future<void> postRunAlert({
    required int id,
    required String body,
    required String profileId,
    required String sessionId,
    required String runId,
    required String status,
  }) async {
    try {
      await _fln.show(
        id: id,
        title: 'Hermes Gateway',
        body: body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            alertsChannelId,
            alertsChannelName,
            channelDescription: alertsChannelDescription,
            importance: Importance.high,
            priority: Priority.high,
          ),
        ),
        payload: jsonEncode({
          'profileId': profileId,
          'sessionId': sessionId,
          'runId': runId,
          'status': status,
        }),
      );
    } catch (e) {
      logDebug('[NOTIF] postRunAlert: $e');
    }
  }

  /// Durum metni (task + main ortak).
  static String bodyFor(String status) => switch (status) {
        'completed' => 'Run tamamlandı — dokunarak aç',
        'failed' => 'Run başarısız — dokunarak aç',
        'interrupted' => 'Run kesintiye uğradı — dokunarak aç',
        'cancelled' => 'Run durduruldu — dokunarak aç',
        'waiting_for_approval' => 'Onay bekliyor — 5 dakika içinde karar ver',
        _ => 'Run durumu: $status',
      };

  /// runId → deterministik pozitif bildirim ID'si (FNV-1a):
  /// aynı run → aynı ID → yeniden gönderim yığını (stack) oluşturmaz, değiştirir.
  static int alertId(String runId) {
    var h = 0x811c9dc5;
    for (final u in runId.codeUnits) {
      h = ((h ^ u) * 0x01000193) & 0x7fffffff;
    }
    return h == 0 ? 1 : h;
  }
}