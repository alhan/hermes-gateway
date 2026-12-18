import 'package:flutter/foundation.dart';

import '../core/api/url_utils.dart';

/// Bir hedef Hermes'in kimliği. [apiKey] bu nesne içinde tutulmaz;
/// anahtar ayrı secure store'da [id] ile eşleşir.
@immutable
class HermesProfile {
  final String id;
  final String name;
  final String baseUrl;

  /// Optional explicit file-server base URL; empty = derive from [baseUrl]
  /// (port 8642 → 8643).
  final String fileServerUrl;
  final String model;
  final int createdAt;
  final int lastUsed;

  const HermesProfile({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.fileServerUrl = '',
    this.model = 'hermes-agent',
    required this.createdAt,
    required this.lastUsed,
  });

  String get host {
    final noScheme = baseUrl.replaceFirst(RegExp('^https?://'), '');
    return noScheme.split('/').first;
  }

  String get normalizedBaseUrl => normalizeBaseUrl(baseUrl);

  HermesProfile copyWith({
    String? name,
    String? baseUrl,
    String? fileServerUrl,
    String? model,
    int? lastUsed,
  }) {
    return HermesProfile(
      id: id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      fileServerUrl: fileServerUrl ?? this.fileServerUrl,
      model: model ?? this.model,
      createdAt: createdAt,
      lastUsed: lastUsed ?? this.lastUsed,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'fileServerUrl': fileServerUrl,
    'model': model,
    'createdAt': createdAt,
    'lastUsed': lastUsed,
  };

  factory HermesProfile.fromJson(Map<String, dynamic> j) => HermesProfile(
    id: j['id'] as String,
    name: j['name'] as String,
    baseUrl: j['baseUrl'] as String,
    fileServerUrl: (j['fileServerUrl'] as String?) ?? '',
    model: (j['model'] as String?) ?? 'hermes-agent',
    createdAt: (j['createdAt'] as num).toInt(),
    lastUsed: (j['lastUsed'] as num).toInt(),
  );
}
