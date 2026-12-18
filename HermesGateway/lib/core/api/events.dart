import 'package:hermes_gateway/core/api/sse_parser.dart';

/// Run olay akışından gelen tek olay (runs events SSE).
class RunEvent {
  final String type;
  final Map<String, dynamic> raw;
  final String? text;
  final String? tool;
  final bool? error;

  RunEvent(this.type, this.raw, {this.text, this.tool, this.error});

  factory RunEvent.parse(SseFrame frame) {
    final j = frame.jsonMap;
    // Run event'lerinde SSE `event:` satırı yoktur; olay tipi JSON'daki
    // `event` alanındadır. SSE event: satırı varsa (genel kullanım) o
    // önceliklidir.
    final type = (j['event'] as String?) ??
        (frame.event != 'message' ? frame.event : 'unknown');
    final merged = <String, dynamic>{...j};

    String? text;
    String? tool;
    bool? error;

    switch (type) {
      case 'message.delta':
        text = j['delta'] as String?;
        break;
      case 'message.interim':
        text = j['text'] as String?;
        break;
      case 'reasoning.available':
        text = j['text'] as String?;
        break;
      case 'reasoning.delta':
        text = j['delta'] as String?;
        break;
      case 'tool.started':
      case 'tool.completed':
        tool = j['tool'] as String?;
        error = (j['error'] as bool?) ?? false;
        break;
      case 'run.completed':
      case 'run.failed':
      case 'run.interrupted':
      case 'run.cancelled':
        text = j['output'] as String?;
        error = type != 'run.completed' ? true : false;
        merged['finalText'] = j['output'] as String?;
        break;
      // 21.10 (0.4.0) — run onayı: agent tehlikeli komut isteyince run
      // `waiting_for_approval`'a düşer; cevap POST /v1/runs/{id}/approval.
      // Olay = approval_data (command redakte, description, request_id) +
      // `choices` (["once","session","always","deny"] alt kümesi).
      case 'approval.request':
        merged['approval'] = <String, dynamic>{
          'command': j['command']?.toString() ?? '',
          'description': j['description']?.toString(),
          'request_id': j['request_id']?.toString() ?? '',
          // 11.12 — authority sunucu cevapta ister; olayda yoksa null kalır
          // ve respondApproval run status'tan çeker.
          'execution_generation': j['execution_generation'],
          'choices':
              (j['choices'] as List? ?? const []).map((e) => e.toString()).toList(),
        };
        break;
      case 'approval.responded':
        merged['choice'] = j['choice']?.toString();
        break;
      default:
        break;
    }
    return RunEvent(type, merged, text: text, tool: tool, error: error);
  }
}

/// Chat Completions SSE delta'si (fallback yol).
class ChatChunk {
  final String? content;
  final String? reasoning;
  final bool done;

  ChatChunk(this.content, this.reasoning, this.done);

  factory ChatChunk.parse(SseFrame frame) {
    if (frame.data.trim() == '[DONE]') {
      return ChatChunk(null, null, true);
    }
    final j = frame.jsonMap;
    final choices = (j['choices'] as List?)?.cast<dynamic>() ?? const [];
    if (choices.isEmpty) return ChatChunk(null, null, false);
    final first = (choices.first as Map).cast<String, dynamic>();
    final delta = (first['delta'] as Map?)?.cast<String, dynamic>() ??
        (first['message'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    return ChatChunk(
      delta['content'] as String?,
      delta['reasoning_content'] as String?,
      false,
    );
  }
}
