import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/network/llm/anthropic_provider.dart';
import 'package:paracosm/core/network/llm/llm_provider.dart';
import 'package:paracosm/core/network/llm/openai_compatible_provider.dart';
import 'package:paracosm/core/utils/app_exception.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  RequestOptions? lastOptions;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    lastOptions = options;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _sseBody(List<String> lines, {int statusCode = 200}) {
  final text = '${lines.join('\n')}\n';
  return ResponseBody.fromBytes(
    utf8.encode(text),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['text/event-stream'],
    },
  );
}

void main() {
  test('ChatMessage.toJson stays text-only without images', () {
    const m = ChatMessage(role: 'user', content: 'hi');
    expect(m.toJson(), {'role': 'user', 'content': 'hi'});
  });

  test('ChatMessage.toJson emits multimodal content with images', () {
    const m = ChatMessage(
      role: 'user',
      content: '看这张图',
      images: ['data:image/png;base64,AAAA'],
    );
    final json = m.toJson();
    expect(json['role'], 'user');
    final content = json['content'] as List;
    expect(content[0], {'type': 'text', 'text': '看这张图'});
    expect(content[1], {
      'type': 'image_url',
      'image_url': {'url': 'data:image/png;base64,AAAA'},
    });
  });

  test('ChatMessage.toAnthropicJson stays text-only without images', () {
    const m = ChatMessage(role: 'user', content: 'hi');
    expect(m.toAnthropicJson(), {'role': 'user', 'content': 'hi'});
  });

  test('ChatMessage.toAnthropicJson emits Anthropic image blocks', () {
    const m = ChatMessage(
      role: 'user',
      content: '看这张图',
      images: ['data:image/png;base64,AAAA'],
    );
    final json = m.toAnthropicJson();
    expect(json['role'], 'user');
    final content = json['content'] as List;
    expect(content[0], {'type': 'text', 'text': '看这张图'});
    expect(content[1], {
      'type': 'image',
      'source': {'type': 'base64', 'media_type': 'image/png', 'data': 'AAAA'},
    });
  });

  test('OpenAiCompatibleProvider reads empty-choices usage chunk and reasoning_content', () async {
    final dio = Dio();
    dio.httpClientAdapter = _FakeAdapter((_) async => _sseBody([
          'data: {"choices":[{"delta":{"reasoning_content":"先想一下"}}]}',
          'data: {"choices":[{"delta":{"content":"最终回答"}}]}',
          'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}',
          'data: {"choices":[],"usage":{"prompt_tokens":120,"completion_tokens":45}}',
          'data: [DONE]',
        ]));
    final provider = OpenAiCompatibleProvider(
      id: 'p1',
      baseUrl: 'https://api.example.com/v1',
      model: 'deepseek-reasoner',
      apiKey: 'k',
      dio: dio,
    );
    final chunks = await provider
        .streamChat(ChatRequest(messages: const [ChatMessage(role: 'user', content: 'hi')]))
        .toList();
    final fullText = chunks.map((c) => c.textDelta ?? '').join();
    expect(fullText, '<think>先想一下</think>\n最终回答');
    expect(chunks.where((c) => c.promptTokens != null).single.promptTokens, 120);
    expect(chunks.where((c) => c.completionTokens != null).single.completionTokens, 45);
  });

  test('OpenAiCompatibleProvider extracts error message from streaming ResponseBody', () async {
    final dio = Dio();
    dio.httpClientAdapter = _FakeAdapter((_) async => ResponseBody.fromString(
          jsonEncode({'error': {'message': 'Insufficient balance'}}),
          402,
          headers: {Headers.contentTypeHeader: ['application/json']},
        ));
    final provider = OpenAiCompatibleProvider(
      id: 'p1',
      baseUrl: 'https://api.example.com/v1',
      model: 'm',
      apiKey: 'k',
      dio: dio,
    );
    await expectLater(
      provider
          .streamChat(ChatRequest(messages: const [ChatMessage(role: 'user', content: 'hi')]))
          .toList(),
      throwsA(isA<LlmException>().having((e) => e.message, 'message', 'Insufficient balance')),
    );
  });

  test('AnthropicProvider handles /v1 baseUrl, message_start input_tokens, thinking_delta, and omits default top_p', () async {
    final dio = Dio();
    final adapter = _FakeAdapter((_) async => _sseBody([
          'event: message_start',
          'data: {"type":"message_start","message":{"usage":{"input_tokens":100,"cache_read_input_tokens":50}}}',
          'event: content_block_delta',
          'data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"思考中"}}',
          'event: content_block_stop',
          'data: {"type":"content_block_stop"}',
          'event: content_block_delta',
          'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"回答内容"}}',
          'event: message_delta',
          'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":30}}',
          'event: message_stop',
          'data: {"type":"message_stop"}',
        ]));
    dio.httpClientAdapter = adapter;
    final provider = AnthropicProvider(
      id: 'a1',
      baseUrl: 'https://api.anthropic.com/v1/',
      model: 'claude-sonnet-4-5',
      apiKey: 'k',
      dio: dio,
    );
    final chunks = await provider
        .streamChat(ChatRequest(messages: const [ChatMessage(role: 'user', content: 'hi')]))
        .toList();
    expect(adapter.lastOptions?.uri.toString(), 'https://api.anthropic.com/v1/messages');
    expect((adapter.lastOptions?.data as Map).containsKey('top_p'), isFalse);
    expect(chunks.map((c) => c.textDelta ?? '').join(), '<think>思考中</think>\n回答内容');
    expect(chunks.where((c) => c.promptTokens != null).single.promptTokens, 150);
    expect(chunks.where((c) => c.completionTokens != null).single.completionTokens, 30);
  });
}
