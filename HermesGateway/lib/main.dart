import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/log.dart';
import 'core/notifications/notifications.dart';
import 'core/storage/profile_store.dart';
import 'features/chat/chat_screen.dart';
import 'features/security/app_lock_gate.dart';
import 'features/sessions/home_screen.dart';
import 'models/profile.dart';

void main() {
  Notifications.onOpenSession = _openSessionFromPayload;
  runApp(const ProviderScope(child: HermesGatewayApp()));
  Notifications.init();
}

/// Bildirim tap → oturumu aç (0.8.0). Açıldıktan sonra mevcut syncPending /
/// onay kartı akışı devralır.
Future<void> _openSessionFromPayload(String payload) async {
  try {
    final data = jsonDecode(payload) as Map<String, dynamic>;
    final profileId = data['profileId'] as String?;
    final sessionId = data['sessionId'] as String?;
    if (profileId == null || sessionId == null || sessionId.isEmpty) return;
    final profiles = await ProfileStore().listProfiles();
    HermesProfile? found;
    for (final p in profiles) {
      if (p.id == profileId) {
        found = p;
        break;
      }
    }
    if (found == null) return;
    final profile = found;
    Notifications.navigatorKey.currentState?.push(
      MaterialPageRoute(
        builder: (_) => SessionChat(profile: profile, sessionId: sessionId),
      ),
    );
  } catch (e) {
    logDebug('[NOTIF] tap yönlendirme: $e');
  }
}

class HermesGatewayApp extends StatelessWidget {
  const HermesGatewayApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Hermes Gateway',
      debugShowCheckedModeBanner: false,
      navigatorKey: Notifications.navigatorKey,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF00B8D4),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const AppLockGate(child: HomeScreen()),
    );
  }
}