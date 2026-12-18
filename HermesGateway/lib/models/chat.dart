import 'package:flutter/foundation.dart';

enum MessageRole { user, assistant }

// 0.3.19 (async run) — `pending`: sunucuda işleniyor (canlı akış yok,
// poll/transcript ile tamamlanacak); `failed`: sunucuda başarısız bitti
// ("Yeniden gönder" gösterilir).
enum MessageStatus { sending, streaming, complete, error, pending, failed }

/// Bir asistan yanıtına ait araç (tool) adımı.
/// 21.10 (0.4.0) — detay popup alanları:
/// - `argsPreview`: tool.started `preview` (birincil argüman; restore'da
///   transcript'teki tool_calls arguments'ü).
/// - `resultPreview`: tool.completed `preview` (sonuç özeti, sunucuda
///   ≤500 kr + secret-redakte); restore'da tool satırı content'ının
///   ilk 500 kr.
/// - `durationSec`: tool.completed `duration` (SANİYE, float — kaynak
///   api_server_runs.py `_FIXED_EVENT_FIELDS`).
@immutable
class ToolStep {
  final String name;
  final String? argsPreview;
  final String? resultPreview;
  final double? durationSec;
  final bool error;
  final bool done;
  const ToolStep({
    required this.name,
    this.argsPreview,
    this.resultPreview,
    this.durationSec,
    this.error = false,
    this.done = false,
  });

  ToolStep copyWith({
    bool? done,
    bool? error,
    String? argsPreview,
    String? resultPreview,
    double? durationSec,
  }) =>
      ToolStep(
        name: name,
        argsPreview: argsPreview ?? this.argsPreview,
        resultPreview: resultPreview ?? this.resultPreview,
        durationSec: durationSec ?? this.durationSec,
        error: error ?? this.error,
        done: done ?? this.done,
      );
}

/// Akış sırasında mutasyona uğrar (content/reasoning/status); bu yüzden
/// @immutable DEĞİLDİR. Liste içinde değişim, ChatState'ın messages
/// kopyalanmasıyla tetiklenir.
// ignore_for_file: must_be_immutable
class ChatMessage {
  final MessageRole role;
  String content;
  String? reasoning;
  /// Hata metni (run.failed output / API hata mesajı). Balonda gösterilir.
  String? errorText;
  final List<ToolStep> tools;
  MessageStatus status;
  final int timestamp;
  /// 21.10 — bu turda bekleyen run onayı (approval.request):
  /// {command, description?, request_id, choices}. null = onay yok/bitti.
  Map<String, dynamic>? approval;
  /// Onay verildiyse seçilen choice ("once"/"session"/"always"/"deny").
  String? approvalChoice;

  ChatMessage({
    required this.role,
    required this.content,
    this.reasoning,
    this.errorText,
    List<ToolStep>? tools,
    this.status = MessageStatus.complete,
    int? timestamp,
  }) : tools = tools ?? <ToolStep>[],
       timestamp = timestamp ?? DateTime.now().millisecondsSinceEpoch;

  bool get isUser => role == MessageRole.user;
}
