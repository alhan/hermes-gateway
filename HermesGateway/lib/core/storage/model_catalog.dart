import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Global model kataloğu girişi. Tüm profillerde kullanılır;
/// model/provider sunucudaki Hermes provider slug'ıdır.
class ModelEntry {
  final String id;
  final String label;
  final String model;
  final String? provider;

  const ModelEntry({
    required this.id,
    required this.label,
    required this.model,
    this.provider,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'model': model,
        'provider': provider,
      };

  factory ModelEntry.fromJson(Map<String, dynamic> j) => ModelEntry(
        id: j['id'] as String,
        label: j['label'] as String,
        model: j['model'] as String,
        provider: j['provider'] as String?,
      );

  static String newId() {
    const c = '0123456789abcdef';
    final r = math.Random.secure();
    return List.generate(12, (_) => c[r.nextInt(16)]).join();
  }
}

/// Profil-bağımsız (global) model kataloğu. Ayarlar'dan bir kez eklenir,
/// tüm hermes gateway profilleri aynı katalogu kullanır.
class ModelCatalogStore {
  ModelCatalogStore({FlutterSecureStorage? secureStorage})
      : _secure = secureStorage ?? const FlutterSecureStorage();

  static const _key = 'model_catalog';
  final FlutterSecureStorage _secure;

  Future<List<ModelEntry>> list() async {
    final raw = await _secure.read(key: _key);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = (jsonDecode(raw) as List).cast<dynamic>();
      return list
          .map((e) => ModelEntry.fromJson((e as Map).cast<String, dynamic>()))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> add(ModelEntry entry) async {
    final all = await list();
    if (all.indexWhere((e) => e.id == entry.id) < 0) {
      all.add(entry);
      await _secure.write(
          key: _key, value: jsonEncode(all.map((e) => e.toJson()).toList()));
    }
  }

  Future<void> upsert(ModelEntry entry) async {
    final all = await list();
    final i = all.indexWhere((e) => e.id == entry.id);
    if (i >= 0) {
      all[i] = entry;
    } else {
      all.add(entry);
    }
    await _secure.write(
        key: _key, value: jsonEncode(all.map((e) => e.toJson()).toList()));
  }

  Future<void> remove(String id) async {
    final all = await list();
    all.removeWhere((e) => e.id == id);
    await _secure.write(
        key: _key, value: jsonEncode(all.map((e) => e.toJson()).toList()));
  }
}

final modelCatalogProvider = Provider<ModelCatalogStore>((ref) {
  return ModelCatalogStore();
});
