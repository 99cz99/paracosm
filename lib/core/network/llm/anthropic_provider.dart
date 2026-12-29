import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../utils/app_exception.dart';
import '../sse/sse_parser.dart';
import 'llm_errors.dart';
import 'llm_provider.dart';

/// Anthropic Messages API with streaming events.
class AnthropicProvider implements LlmProvider {
  AnthropicProvider({
    required this.id,
    required this.baseUrl,
    required this.model,
    required this.apiKey,
    this.extraParams = const {},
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
  final Dio _dio;

  CancelToken? _cancelToken;

  @override
  ProviderType get type => ProviderType.anthropic;

  @override
  bool get supportsEmbeddings => false;

  @override
  Future<List<double>> embed(String text) async =>
      throw UnsupportedError('Anthropic does not support embeddings');

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    _cancelToken = CancelToken();
    final trimmedBase = baseUrl.replaceAll(RegExp(r'/+$'), '');
    final url = trimmedBase.endsWith('/v1')
        ? '$trimmedBase/messages'
        : '$trimmedBase/v1/messages';

    // Anthropic forbids a "system" role inside messages; it lives top-level.
    final messages = request.messages
        .where((m) => m.role != 'system')
        .map((m) => m.toAnthropicJson())
        .toList();

    final body = <String, dynamic>{
      'model': model,
      'messages': messages,
      'max_tokens': request.maxTokens,
      'stream': true,
      'temperature': request.temperature,
      // Newer Claude models reject requests specifying both temperature and
      // top_p; only send top_p when the caller explicitly lowered it.
      if (request.topP < 1.0) 'top_p': request.topP,
      if (request.systemPrompt != null && request.systemPrompt!.isNotEmpty)
        // Emit the system prompt as a single cached block so Anthropic's
        // prompt caching can reuse it across turns (stable prefix → cache hit).
        'system': [
          {
            'type': 'text',
            'text': request.systemPrompt,
            'cache_control': {'type': 'ephemeral'},
          },
        ],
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
            'x-api-key': apiKey,
            'anthropic-version': '2023-06-01',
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

    var inThinking = false;
    await for (final event in lineStream.transform(SseParser())) {
      if (event.event == 'ping' || event.data.isEmpty) continue;
      if (event.event == 'message_stop') {
        if (inThinking) {
          inThinking = false;
          yield ChatChunk(textDelta: '</think>');
        }
        return;
      }

      final Object? decoded;
      try {
        decoded = jsonDecode(event.data);
      } on FormatException {
        continue;
      }
      if (decoded is! Map<String, dynamic>) continue;

      if (decoded['type'] == 'error') {
        final err = decoded['error'];
        final msg = err is Map
            ? (err['message']?.toString() ?? 'Unknown API error')
            : 'Unknown API error';
        throw LlmException(msg);
      }

      switch (event.event) {
        case 'message_start':
          // Anthropic reports input_tokens (including cached prompt tokens) on
          // message_start, whereas message_delta only reports output_tokens.
          final message = decoded['message'];
          final usage = message is Map ? message['usage'] : null;
          if (usage is Map) {
            final baseIn = (usage['input_tokens'] as num?)?.toInt() ?? 0;
            final cacheRead =
                (usage['cache_read_input_tokens'] as num?)?.toInt() ?? 0;
            final cacheCreate =
                (usage['cache_creation_input_tokens'] as num?)?.toInt() ?? 0;
            final totalIn = baseIn + cacheRead + cacheCreate;
            if (totalIn > 0) {
              yield ChatChunk(promptTokens: totalIn, metadata: decoded);
            }
          }
          break;
        case 'content_block_delta':
          final delta = decoded['delta'];
          if (delta is Map && delta['type'] == 'thinking_delta') {
            final thinking = delta['thinking'];
            if (thinking is String && thinking.isNotEmpty) {
              final prefix = inThinking ? '' : '<think>';
              inThinking = true;
              yield ChatChunk(
                textDelta: '$prefix$thinking',
                metadata: decoded,
              );
            }
          } else if (delta is Map && delta['type'] == 'text_delta') {
            final text = delta['text'];
            if (text is String && text.isNotEmpty) {
              final prefix = inThinking ? '</think>\n' : '';
              inThinking = false;
              yield ChatChunk(
                textDelta: '$prefix$text',
                metadata: decoded,
              );
            }
          }
          break;
        case 'content_block_stop':
          if (inThinking) {
            inThinking = false;
            yield ChatChunk(textDelta: '</think>\n');
          }
          break;
        case 'message_delta':
          final delta = decoded['delta'];
          final usage = decoded['usage'];
          yield ChatChunk(
            finishReason:
                delta is Map ? delta['stop_reason']?.toString() : null,
            promptTokens: usage is Map
                ? (usage['input_tokens'] as num?)?.toInt()
                : null,
            completionTokens: usage is Map
                ? (usage['output_tokens'] as num?)?.toInt()
                : null,
            metadata: decoded,
          );
          break;
        default:
          break;
      }
    }
    if (inThinking) {
      yield ChatChunk(textDelta: '</think>');
    }
  }

  @override
  Future<void> cancel() async {
    _cancelToken?.cancel();
    _cancelToken = null;
  }
}
