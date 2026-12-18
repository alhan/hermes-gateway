import 'dart:convert';

import 'package:dio/dio.dart';

import '../api/events.dart';
import '../api/sse_parser.dart';
import '../api/url_utils.dart';
import '../log.dart';
import '../../models/capabilities.dart';

Map<String, String> hermesHeaders(String apiKey) => {
  if (apiKey.trim().isNotEmpty) 'Authorization': 'Bearer ${apiKey.trim()}',
  'X-Client-Type': 'hermes-gateway',
};

/// API hatası. [statusCode] 0 ise ağ hatası.
class HermesApiException implements Exception {
  final int statusCode;
  final String message;
  HermesApiException(this.statusCode, this.message);

  bool get isAuth => statusCode == 401 || statusCode == 403;
  bool get isRateLimit => statusCode == 429;

  @override
  String toString() => 'HermesApiException($statusCode): $message';
}

/// Hermes API Server istemcisi. Dio tabanlı; runs API birincil yol,
/// chat completions fallback. SSE, byte akışı üzerinden [SseLineParser] ile
/// ayrıştırılır.
class HermesClient {
  HermesClient({
    required String baseUrl,
    required String apiKey,
    String model = 'hermes-agent',
    String fileServerUrl = '',
    String fileServerKey = '',
    Dio? dio,
  }) : _dio =
           dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 15))),
       _baseUrl = normalizeBaseUrl(baseUrl),
       _fileServerOverride = fileServerUrl.trim().isEmpty
           ? ''
           : normalizeBaseUrl(fileServerUrl),
       // ignore: prefer_initializing_formals
       _apiKey = apiKey,
       // ignore: prefer_initializing_formals
       _model = model,
       // ignore: prefer_initializing_formals
       _fileServerKey = fileServerKey.trim();

  final Dio _dio;
  final String _baseUrl;
  final String _apiKey;
  final String _fileServerOverride;
  final String _fileServerKey;
  String _model;

  bool _cancelRequested = false;
  CancelToken? _cancelToken;
  void requestStreamCancel() {
    _cancelRequested = true;
    _cancelToken?.cancel('local-stop');
  }

  String get model => _model;
  void setModel(String m) => _model = m;

  /// File-server base URL: explicit profile override, otherwise the profile
  /// base URL with port 8642 → 8643.
  String get _fileServerUrl {
    if (_fileServerOverride.isNotEmpty) return _fileServerOverride;
    final i = _baseUrl.indexOf(':8642');
    return i < 0 ? _baseUrl : '${_baseUrl.substring(0, i)}:8643';
  }

  Map<String, String> get _headers => hermesHeaders(_apiKey);

  /// GET /health — auth gerektirmez.
  Future<bool> health() async {
    try {
      final r = await _dio.get('$_baseUrl/health');
      return r.statusCode == 200;
    } on DioException {
      return false;
    }
  }

  /// GET /v1/capabilities — auth gerektirir.
  Future<HermesCapabilities> capabilities() async {
    final r = await _getJson('/v1/capabilities');
    return HermesCapabilities.fromJson(r);
  }

  /// POST /v1/runs — Idempotency-Key ile güvenli retry.
  /// [conversation] verilirse sunucu tarafı adlandırılmış konuşmaya bağlanır.
  Future<String> createRun({
    required String input,
    String? conversation,
    String? sessionId,
    String? idempotencyKey,
    String? model,
    String? provider,
  }) async {
    final body = <String, dynamic>{
      'model': (model != null && model.isNotEmpty) ? model : _model,
      'input': input,
    };
    if (provider != null && provider.isNotEmpty) {
      body['provider'] = provider;
    }
    if (conversation != null && conversation.isNotEmpty) {
      body['conversation'] = conversation;
    }
    if (sessionId != null && sessionId.isNotEmpty) {
      body['session_id'] = sessionId;
    }
    final headers = <String, dynamic>{..._headers};
    if (idempotencyKey != null) {
      headers['Idempotency-Key'] = idempotencyKey;
    }
    final r = await _dio.post(
      '$_baseUrl/v1/runs',
      data: body,
      options: Options(headers: headers),
    );
    final data = r.data is Map
        ? (r.data as Map).cast<String, dynamic>()
        : const {};
    final runId = data['run_id'] as String?;
    if (runId == null || runId.isEmpty) {
      throw HermesApiException(r.statusCode ?? 0, 'run_id eksik: ${r.data}');
    }
    return runId;
  }

  /// GET /v1/runs/{id} — durum (completed/failed/cancelled/interrupted/running).
  Future<Map<String, dynamic>> runStatus(String runId) async {
    return _getJson('/v1/runs/$runId');
  }

  /// POST /v1/runs/{id}/stop — işbirlikçi durdurma (run bir sonraki adımda
  /// `run.cancelled` ile biter). Canlı doğrulandı (2026-09-28): 200
  /// `{"status":"stopping"}` → SSE `run.cancelled` → final `cancelled`.
  /// Token kesintisi garantisi YOK (cooperative); UI bunu dürüst göstermeli.
  Future<void> stopRun(String runId) async {
    try {
      await _dio.post(
        '$_baseUrl/v1/runs/$runId/stop',
        options: Options(headers: _headers),
      );
    } on DioException catch (e) {
      throw _fromDio(e);
    }
  }

  /// POST /v1/runs/{id}/approval — bekleyen run onayını cevapla (21.10).
  /// [choice]: "once" | "session" | "always" | "deny" (event'in `choices`
  /// alt kümesinden); [requestId]: `approval.request` event'inden.
  /// 11.12 — sunucu authority katmanı gövdeyi TAM olarak
  /// {request_id, execution_generation, choice} ister (generation eksikse
  /// 400 invalid_params); [generation]: run status'tan. Eski sunucular
  /// fazla alanı yok sayar → koşulsuz gönderim iki tarafla da uyumlu.
  Future<Map<String, dynamic>> respondApproval(
    String runId,
    String choice,
    String requestId, {
    int? generation,
  }) async {
    try {
      final r = await _dio.post(
        '$_baseUrl/v1/runs/$runId/approval',
        data: {
          'choice': choice,
          'request_id': requestId,
          'execution_generation': generation,
        },
        options: Options(headers: _headers),
      );
      return (r.data is Map) ? (r.data as Map).cast<String, dynamic>() : {};
    } on DioException catch (e) {
      throw _fromDio(e);
    }
  }

  /// GET /api/sessions?source=api_server — sunucu tarafı oturum listesi.
  /// App'in kendi `conv-*` session id'leri burada görünür (canlı doğrulandı
  /// 2026-09-28). Cihaz indexi silinse/bozulsa bile transcript'ler burada.
  /// [limit]: en son aktif N kayıt (varsayılan 50).
  Future<List<Map<String, dynamic>>> listServerSessions({
    int limit = 50,
  }) async {
    try {
      final r = await _dio.get(
        '$_baseUrl/api/sessions',
        queryParameters: {'source': 'api_server', 'limit': limit},
        options: Options(headers: _headers),
      );
      final d = r.data;
      final list = (d is Map ? d['data'] : null) ?? const [];
      return (list as List)
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
    } on DioException catch (e) {
      throw _fromDio(e);
    }
  }

  /// GET /api/sessions/{id}/messages — sunucu transcript'i.
  /// Satırlar: role/user|assistant|tool, content, tool_calls, timestamp (s).
  /// Cihaz cache'i boşken session açılışında kullanılır (2026-09-29).
  Future<List<Map<String, dynamic>>> sessionMessages(String sessionId) async {
    try {
      final r = await _dio.get(
        '$_baseUrl/api/sessions/$sessionId/messages',
        options: Options(headers: _headers),
      );
      final d = r.data;
      final list = (d is Map ? d['data'] : null) ?? const [];
      return (list as List)
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
    } on DioException catch (e) {
      throw _fromDio(e);
    }
  }

  /// GET /api/sessions/{id} — session meta (model, token total'ları).
  /// Home satır / chat chip backfill'inde kullanılır (0.3.14).
  Future<Map<String, dynamic>?> sessionDetail(String sessionId) async {
    try {
      final r = await _dio.get(
        '$_baseUrl/api/sessions/$sessionId',
        options: Options(headers: _headers),
      );
      final d = r.data;
      if (d is Map && d['session'] is Map) {
        return (d['session'] as Map).cast<String, dynamic>();
      }
      return null;
    } on DioException {
      return null;
    }
  }

  /// DELETE /api/sessions/{id} — sunucu transcript'ini siler (2026-09-29:
  /// silme kararı artık cihaz + sunucu tarafı).
  Future<void> deleteServerSession(String sessionId) async {
    try {
      await _dio.delete(
        '$_baseUrl/api/sessions/$sessionId',
        options: Options(headers: _headers),
      );
    } on DioException catch (e) {
      throw _fromDio(e);
    }
  }

  /// PATCH /api/sessions/{id} — sunucu transcript başlığını değiştirir (0.3.16).
  Future<void> renameServerSession(String sessionId, String title) async {
    try {
      await _dio.patch(
        '$_baseUrl/api/sessions/$sessionId',
        data: {'title': title},
        options: Options(headers: _headers),
      );
    } on DioException catch (e) {
      throw _fromDio(e);
    }
  }

  /// GET /api/files?path=... — file-server (port 8643) üzerinde .md/.txt
  /// raporu getirir (02.10: gateway patch'i ayrı backend'e taşındı).
  /// Sunucu yalnız ~/projects altı küçük metin dosyalarını döner; kök dışı 404.
  Future<String> fetchFile(String path) async {
    // path RAW olarak verilir: Dio queryParameters'ta tek encode yapar.
    // Önceden Uri.encodeComponent EDEBİLİR — %2F çift-encode (%252F) olur,
    // sunucu slash'ları göremez, mutlak yol değil → 400 (01.10 emülatör bug).
    try {
      final r = await _dio.get(
        '$_fileServerUrl/api/files',
        queryParameters: {'path': path},
        options: Options(
          headers: hermesHeaders(
            _fileServerKey.isEmpty ? _apiKey : _fileServerKey,
          ),
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 20),
        ),
      );
      final body = r.data;
      if (body is String) return body;
      if (body is List<int>) return utf8.decode(body, allowMalformed: true);
      throw HermesApiException(r.statusCode ?? 0, 'dosya gövdesi beklenmedik');
    } on DioException catch (e) {
      throw _fromDio(e);
    }
  }

  /// GET /v1/runs/{id}/events — SSE. Her olay [onEvent] ile verilir.
  /// Stream bittiğinde (run tamamlanır) döner. [onFrame] `false` döndürürse
  /// akış erken kesilir (stop butonu).
  Future<void> streamRunEvents(
    String runId, {
    required void Function(RunEvent) onEvent,
  }) async {
    await _sse(
      path: '/v1/runs/$runId/events',
      method: 'GET',
      onFrame: (f) {
        onEvent(RunEvent.parse(f));
        return !_cancelRequested;
      },
    );
  }

  /// POST /v1/chat/completions (stream: true) — fallback yol.
  /// [onChunk]: content delta; [onReasoning]: reasoning delta.
  Future<String> chatStream(
    List<Map<String, String>> messages, {
    String? sessionId,
    required void Function(String) onChunk,
    void Function(String)? onReasoning,
  }) async {
    final headers = <String, dynamic>{..._headers};
    if (sessionId != null) {
      final h = 'X-Hermes-Session-Id';
      headers[h] = sessionId;
    }
    final body = {'model': _model, 'messages': messages, 'stream': true};
    var full = '';
    await _sse(
      path: '/v1/chat/completions',
      method: 'POST',
      data: body,
      headers: headers,
      onFrame: (f) {
        final chunk = ChatChunk.parse(f);
        if (chunk.content != null) {
          full += chunk.content!;
          onChunk(chunk.content!);
        }
        if (chunk.reasoning != null) {
          onReasoning?.call(chunk.reasoning!);
        }
        return !_cancelRequested;
      },
    );
    return full;
  }

  // --- yardımcılar ---

  Future<Map<String, dynamic>> _getJson(String path) async {
    try {
      final r = await _dio.get(
        '$_baseUrl$path',
        options: Options(headers: _headers),
      );
      final d = r.data;
      if (d is Map) return d.cast<String, dynamic>();
      throw HermesApiException(r.statusCode ?? 0, 'beklenmeyen yanıt: $d');
    } on DioException catch (e) {
      throw _fromDio(e);
    }
  }

  Future<void> _sse({
    required String path,
    required String method,
    Object? data,
    Map<String, dynamic>? headers,
    required bool Function(SseFrame) onFrame,
  }) async {
    _cancelRequested = false;
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;
    final opts = Options(
      headers: headers ?? _headers,
      responseType: ResponseType.stream,
      receiveTimeout: const Duration(minutes: 10),
      sendTimeout: const Duration(seconds: 30),
    );
    Response<Object?> response;
    try {
      response = method == 'GET'
          ? await _dio.get(
              '$_baseUrl$path',
              options: opts,
              cancelToken: cancelToken,
            )
          : await _dio.post(
              '$_baseUrl$path',
              data: data,
              options: opts,
              cancelToken: cancelToken,
            );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) return;
      throw _fromDio(e);
    }

    final stream = (response.data as ResponseBody).stream;
    final parser = SseLineParser();
    try {
      await for (final text in stream
          .cast<List<int>>()
          .transform(const Utf8Decoder(allowMalformed: true))) {
        final frames = parser.push(text);
        for (final f in frames) {
          logDebug(
            '[SSE] frame ev=${f.event} len=${f.data.length} '
            'head=${f.data.length > 120 ? f.data.substring(0, 120) : f.data}',
          );
          if (!onFrame(f)) return;
        }
      }
      logDebug('[SSE] stream ended (loop exit)');
    } catch (_) {
      if (_cancelRequested) return;
      rethrow;
    } finally {
      if (identical(_cancelToken, cancelToken)) _cancelToken = null;
    }
  }

  HermesApiException _fromDio(DioException e) {
    final status = e.response?.statusCode ?? 0;
    final body = e.response?.data;
    String msg = e.message ?? 'bilinmeyen hata';
    if (body is Map && body['error'] is Map) {
      msg = (body['error'] as Map)['message']?.toString() ?? msg;
    } else if (body is Map && body['message'] != null) {
      msg = body['message'].toString();
    } else if (body is String && body.isNotEmpty) {
      msg = body.length > 200 ? body.substring(0, 200) : body;
    }
    return HermesApiException(status, msg);
  }
}
