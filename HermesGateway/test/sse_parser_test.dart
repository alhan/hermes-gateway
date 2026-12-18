import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_gateway/core/api/events.dart';
import 'package:hermes_gateway/core/api/sse_parser.dart';

void main() {
  group('SseLineParser', () {
    test('tek data satırı', () {
      final p = SseLineParser();
      final frames = p.push('data: {"a":1}\n');
      expect(frames, hasLength(1));
      expect(frames.first.event, 'message');
      expect(frames.first.jsonMap, {'a': 1});
    });

    test('boş satır olmadan ikinci push ile tamamlanır (split chunk)', () {
      final p = SseLineParser();
      var frames = p.push('data: {"a":');
      expect(frames, isEmpty);
      frames = p.push('1}\n');
      expect(frames, hasLength(1));
      expect(frames.first.jsonMap, {'a': 1});
    });

    test('keepalive comment satırı yok sayılır', () {
      final p = SseLineParser();
      final frames = p.push(': keepalive\ndata: {"ok":true}\n\n');
      expect(frames, hasLength(1));
      expect(frames.first.jsonMap, {'ok': true});
    });

    test('event alanı frame tipi olarak gelir', () {
      final p = SseLineParser();
      final frames = p.push(
          'event: tool.started\ndata: {"tool":"terminal"}\n\n');
      expect(frames, hasLength(1));
      expect(frames.first.event, 'tool.started');
    });

    test('CRLF satır sonu desteklenir', () {
      final p = SseLineParser();
      final frames = p.push('data: {"x":1}\r\n');
      expect(frames, hasLength(1));
      expect(frames.first.jsonMap, {'x': 1});
    });

    test('[DONE] işaretçisi', () {
      final p = SseLineParser();
      final frames = p.push('data: [DONE]\n');
      expect(frames, hasLength(1));
      expect(p.isDone(frames.first), isTrue);
    });

    test('OpenAI chat completions stream örnek akışı', () {
      final p = SseLineParser();
      final raw = 'data: {"choices":[{"delta":{"content":"Mer"}}]}\n'
          'data: {"choices":[{"delta":{"content":"haba"}}]}\n'
          'data: [DONE]\n';
      var frames = p.push(raw);
      expect(frames, hasLength(3));
      final chunks = frames.map(ChatChunk.parse).toList();
      expect(chunks[0].content, 'Mer');
      expect(chunks[1].content, 'haba');
      expect(chunks[2].done, isTrue);
    });

    test('reasoning_content delta ayrıştırılır', () {
      final p = SseLineParser();
      final frames = p.push(
          'data: {"choices":[{"delta":{"reasoning_content":"düşünüyorum"}}]}\n');
      final c = ChatChunk.parse(frames.first);
      expect(c.reasoning, 'düşünüyorum');
      expect(c.content, isNull);
    });

    test('bozuk JSON atlanır, istisna fırlatmaz', () {
      final p = SseLineParser();
      final frames = p.push('data: {broken json\n');
      expect(frames, hasLength(1));
      expect(frames.first.jsonMap, isEmpty);
    });
  });

  group('RunEvent', () {
    test('tool.started parse edilir (event tipi JSON içinden)', () {
      // Run event'lerinde SSE event: satırı yoktur; event JSON'dadır.
      final f = SseFrame(
          event: 'message',
          data: '{"event":"tool.started","run_id":"r","timestamp":0,"tool":"terminal","preview":"ls"}');
      final e = RunEvent.parse(f);
      expect(e.type, 'tool.started');
      expect(e.tool, 'terminal');
    });

    test('message.delta delta alanından text', () {
      final f = SseFrame(
          event: 'message',
          data: '{"event":"message.delta","run_id":"r","timestamp":0,"delta":"selam"}');
      final e = RunEvent.parse(f);
      expect(e.type, 'message.delta');
      expect(e.text, 'selam');
    });

    test('reasoning.delta delta alanından text (M-003 canlı reasoning)', () {
      final f = SseFrame(
          event: 'message',
          data: '{"event":"reasoning.delta","run_id":"r","timestamp":0,"delta":"dusunuyorum"}');
      final e = RunEvent.parse(f);
      expect(e.type, 'reasoning.delta');
      expect(e.text, 'dusunuyorum');
    });

    test('run.completed output alanı finalText olur', () {
      final f = SseFrame(
          event: 'message',
          data: '{"event":"run.completed","run_id":"r","timestamp":0,"output":"bitti"}');
      final e = RunEvent.parse(f);
      expect(e.type, 'run.completed');
      expect(e.text, 'bitti');
      expect(e.raw['finalText'], 'bitti');
    });

    test('tool.completed error bayrağı', () {
      final f = SseFrame(
          event: 'message',
          data: '{"event":"tool.completed","run_id":"r","timestamp":0,"tool":"terminal","duration":1.2,"error":true,"preview":""}');
      final e = RunEvent.parse(f);
      expect(e.tool, 'terminal');
      expect(e.error, isTrue);
    });
  });
}
