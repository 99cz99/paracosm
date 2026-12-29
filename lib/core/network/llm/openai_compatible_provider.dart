import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../utils/app_exception.dart';
import '../sse/sse_parser.dart';
import 'llm_errors.dart';
import 'llm_provider.dart';

/// OpenAI-compatible chat completions with SSE streaming.
///
/// Works with any provider exposing `POST {baseUrl}/chat/completions`
/// (DeepSeek, Kimi, GLM, SiliconFlow, OpenAI, …). Only baseUrl + model differ.
class OpenAiCompatibleProvider implements LlmProvider {
  OpenAiCompatibleProvider({
    required this.id,
    required this.baseUrl,
    required this.model,
    required this.apiKey,
    this.extraParams = const {},
    this.embeddingModel,
    Dio? dio,
  }) : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 30),
              receiveTimeout: const Duration(seconds: 120),
            ));

  @override
  final String id;
  final String baseUrl;
  final String model;
  final String apiKey;
  final Map<String, dynamic> extraParams;

  /// Separate embedding model (e.g. `BAAI/bge-m3`); null = no embeddings.
  final String? embeddingModel;
  final Dio _dio;

  CancelToken? _cancelToken;

  @override
  ProviderType get type => ProviderType.openaiCompatible;

  @override
  bool get supportsEmbeddings =>
      embeddingModel != null && embeddingModel!.isNotEmpty;

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    _cancelToken = CancelToken();
    final url = '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/chat/completions';

    final messages = <Map<String, dynamic>>[
      if (request.systemPrompt != null && request.systemPrompt!.isNotEmpty)
        {'role': 'system', 'content': request.systemPrompt},
      ...request.messages.map((m) => m.toJson()),
    ];

    final body = <String, dynamic>{
      'model': model,
      'messages': messages,
      'stream': true,
      // Ask OpenAI-compatible backends (DeepSeek/Kimi/GLM/SiliconFlow/OpenAI)
      // to include the per-request token usage block in the final SSE chunk.
      'stream_options': {'include_usage': true},
      'temperature': request.temperature,
      'top_p': request.topP,
      'max_tokens': request.maxTokens,
      if (request.presencePenalty != null)
        'presence_penalty': request.presencePenalty,
      if (request.frequencyPenalty != null)
        'frequency_penalty': request.frequencyPenalty,
      ...extraParams,
    };

    final Response<ResponseBody> response;
    try {
      response = await _dio.post<ResponseBody>(
        url,
        data: body,
        options: Options(
          responseType: ResponseType.stream,
          headers: {
            'Authorization': 'Bearer $apiKey',
            'Content-Type': 'application/json',
          },
        ),
        cancelToken: _cancelToken,
      );
    } on DioException catch (e) {
      throw await mapDioExceptionAsync(e);
    }

    final lineStream = utf8.decoder
        .bind(response.data!.stream)
        .transform(const LineSplitter());

    var inReasoning = false;
    await for (final event in lineStream.transform(SseParser())) {
      if (event.data == '[DONE]') {
        if (inReasoning) {
          inReasoning = false;
          yield ChatChunk(textDelta: '</think>');
        }
        return;
      }

      final Object? decoded;
      try {
        decoded = jsonDecode(event.data);
      } on FormatException {
        continue; // keepalive / partial line
      }
      if (decoded is! Map<String, dynamic>) continue;

      final error = decoded['error'];
      if (error != null) {
        final msg = error is Map
            ? (error['message']?.toString() ?? 'Unknown API error')
            : error.toString();
        throw LlmException(msg);
      }

      // Per OpenAI stream_options.include_usage spec, the final usage chunk
      // often arrives with `choices: []`. Parse usage before inspecting choices
      // so token counts are never silently dropped.
      final usage = decoded['usage'];
      int? promptTokens;
      int? completionTokens;
      if (usage is Map<String, dynamic>) {
        promptTokens = (usage['prompt_tokens'] as num?)?.toInt();
        completionTokens = (usage['completion_tokens'] as num?)?.toInt();
      }

      final choices = decoded['choices'];
      if (choices is! List || choices.isEmpty) {
        if (promptTokens != null || completionTokens != null) {
          yield ChatChunk(
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            metadata: decoded,
          );
        }
        continue;
      }
      final choice = choices.first;
      if (choice is! Map<String, dynamic>) continue;

      final buffer = StringBuffer();
      final delta = choice['delta'];
      if (delta is Map<String, dynamic>) {
        final reasoning = (delta['reasoning_content'] ?? delta['reasoning']);
        if (reasoning is String && reasoning.isNotEmpty) {
          if (!inReasoning) {
            buffer.write('<think>');
            inReasoning = true;
          }
          buffer.write(reasoning);
        }
        final c = delta['content'];
        if (c is String && c.isNotEmpty) {
          if (inReasoning) {
            buffer.write('</think>\n');
            inReasoning = false;
          }
          buffer.write(c);
        }
      }

      final finishReason = choice['finish_reason']?.toString();
      if (finishReason != null && inReasoning) {
        buffer.write('</think>');
        inReasoning = false;
      }
      final text = buffer.isEmpty ? null : buffer.toString();

      if (text == null &&
          finishReason == null &&
          promptTokens == null &&
          completionTokens == null) {
        continue;
      }

      yield ChatChunk(
        textDelta: text,
        finishReason: finishReason,
        promptTokens: promptTokens,
        completionTokens: completionTokens,
        metadata: decoded,
      );
    }
    if (inReasoning) {
      yield ChatChunk(textDelta: '</think>');
    }
  }

  @override
  Future<void> cancel() async {
    _cancelToken?.cancel();
    _cancelToken = null;
  }

  @override
  Future<List<double>> embed(String text) async {
    final em = embeddingModel;
    if (em == null || em.isEmpty) {
      throw UnsupportedError('No embedding model configured');
    }
    final url = '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/embeddings';
    final Response<Map<String, dynamic>> response;
    try {
      response = await _dio.post<Map<String, dynamic>>(
        url,
        data: {'model': em, 'input': text},
        options: Options(
          headers: {
            'Authorization': 'Bearer $apiKey',
            'Content-Type': 'application/json',
          },
        ),
      );
    } on DioException catch (e) {
      throw mapDioException(e);
    }
    final data = response.data;
    final list = data?['data'];
    if (list is List && list.isNotEmpty && list.first is Map) {
      final embedding = (list.first as Map)['embedding'];
      if (embedding is List) {
        return embedding.map((e) => (e as num).toDouble()).toList();
      }
    }
    throw LlmException('无效的 embeddings 响应');
  }
}
