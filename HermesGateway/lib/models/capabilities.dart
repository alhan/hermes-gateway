import 'package:flutter/foundation.dart';

/// GET /v1/capabilities'in istemci tarafında kullandığı alt kümesi.
@immutable
class HermesCapabilities {
  final bool chatCompletions;
  final bool chatCompletionsStreaming;
  final bool responsesApi;
  final bool runSubmission;
  final bool runStatus;
  final bool runEventsSse;
  final bool runStop;
  final bool toolProgressEvents;
  final bool reasoningStreaming;
  final bool fileRead;
  final String? sessionContinuityHeader;

  const HermesCapabilities({
    required this.chatCompletions,
    required this.chatCompletionsStreaming,
    required this.responsesApi,
    required this.runSubmission,
    required this.runStatus,
    required this.runEventsSse,
    required this.runStop,
    required this.toolProgressEvents,
    required this.reasoningStreaming,
    this.fileRead = false,
    this.sessionContinuityHeader,
  });

  bool get supportsRuns => runSubmission && runEventsSse;
  bool get supportsStreamingChat => chatCompletionsStreaming;

  factory HermesCapabilities.fromJson(Map<String, dynamic> j) {
    final f = (j['features'] as Map?)?.cast<String, dynamic>() ?? {};
    bool b(String k) => f[k] == true;
    return HermesCapabilities(
      chatCompletions: b('chat_completions'),
      chatCompletionsStreaming: b('chat_completions_streaming'),
      responsesApi: b('responses_api'),
      runSubmission: b('run_submission'),
      runStatus: b('run_status'),
      runEventsSse: b('run_events_sse'),
      runStop: b('run_stop'),
      toolProgressEvents: b('tool_progress_events'),
      reasoningStreaming: b('reasoning_streaming'),
      fileRead: b('file_read'),
      sessionContinuityHeader: j['session_continuity_header'] as String?,
    );
  }
}
