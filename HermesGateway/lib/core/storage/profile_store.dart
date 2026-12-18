import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../models/profile.dart';
import 'pending_run_store.dart';
import 'session_store.dart';

/// Profilleri (JSON) ve API anahtarlarını (profile id ile eşleşen
/// secure storage) yönetir. Anahtarlar asla profil JSON'ına yazılmaz.
class ProfileStore {
  ProfileStore({FlutterSecureStorage? secureStorage})
      : _secure = secureStorage ?? const FlutterSecureStorage();

  static const _profilesKey = 'profiles';

  final FlutterSecureStorage _secure;

  Future<List<HermesProfile>> listProfiles() async {
    final raw = await _secure.read(key: _profilesKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = (jsonDecode(raw) as List).cast<dynamic>();
      return list
          .map((e) => HermesProfile.fromJson((e as Map).cast<String, dynamic>()))
          .toList()
        ..sort((a, b) => b.lastUsed.compareTo(a.lastUsed));
    } catch (_) {
      return [];
    }
  }

  Future<void> saveProfile(HermesProfile profile) async {
    final all = await listProfiles();
    final idx = all.indexWhere((p) => p.id == profile.id);
    if (idx >= 0) {
      all[idx] = profile;
    } else {
      all.add(profile);
    }
    await _secure.write(
        key: _profilesKey,
        value: jsonEncode(all.map((p) => p.toJson()).toList()));
  }

  Future<void> deleteProfile(String id) async {
    final sessions = await SessionStore(secureStorage: _secure).forProfile(id);
    for (final s in sessions) {
      await SessionStore(secureStorage: _secure).delete(s.id);
    }
    final snap = await _secure.readAll();
    for (final k in snap.keys.where((k) => k.startsWith('msgs3_${id}_')).toList()) {
      await _secure.delete(key: k);
    }
    await PendingRunStore(secureStorage: _secure).removeForProfile(id);
    final all = await listProfiles();
    all.removeWhere((p) => p.id == id);
    await _secure.write(
        key: _profilesKey,
        value: jsonEncode(all.map((p) => p.toJson()).toList()));
    await _secure.delete(key: 'api_key:$id');
    await _secure.delete(key: 'file_key:$id');
  }

  Future<String?> apiKeyFor(String profileId) =>
      _secure.read(key: 'api_key:$profileId');

  Future<void> setApiKey(String profileId, String apiKey) =>
      _secure.write(key: 'api_key:$profileId', value: apiKey);

  Future<String?> fileKeyFor(String profileId) =>
      _secure.read(key: 'file_key:$profileId');

  Future<void> setFileKey(String profileId, String fileKey) =>
      _secure.write(key: 'file_key:$profileId', value: fileKey);

  Future<void> touch(String profileId) async {
    final all = await listProfiles();
    final i = all.indexWhere((p) => p.id == profileId);
    if (i < 0) return;
    all[i] = all[i].copyWith(lastUsed: DateTime.now().millisecondsSinceEpoch);
    await _secure.write(
        key: _profilesKey,
        value: jsonEncode(all.map((p) => p.toJson()).toList()));
  }
}

final profileStoreProvider = Provider<ProfileStore>((ref) {
  return ProfileStore();
});
