import 'dart:convert';

import 'package:dio/dio.dart';

import '../../utils/app_exception.dart';

/// Maps a dio failure into a user-friendly [LlmException].
LlmException mapDioException(DioException e, {dynamic decodedBody}) {
  final status = e.response?.statusCode;
  final data = decodedBody ?? e.response?.data;

  if (e.type == DioExceptionType.cancel) {
    return LlmException('已取消', code: 'cancelled');
  }
  if (e.type == DioExceptionType.connectionTimeout ||
      e.type == DioExceptionType.sendTimeout ||
      e.type == DioExceptionType.receiveTimeout) {
    return LlmException('连接超时，请检查网络或 baseUrl', code: 'timeout');
  }
  if (e.type == DioExceptionType.connectionError) {
    return LlmException('网络连接失败，请检查网络', code: 'connection');
  }
  if (status == 401) {
    return LlmException('API Key 无效（401）', code: '401');
  }
  if (status == 429) {
    return LlmException('请求过于频繁（429），请稍后重试', code: '429');
  }
  if (status != null) {
    final extracted = _extractMessage(data);
    return LlmException(extracted ?? '请求失败（HTTP $status）', code: '$status');
  }
  return LlmException(e.message ?? '请求失败', code: null);
}

/// Async variant of [mapDioException] that also reads error bodies from
/// `ResponseType.stream` responses (`ResponseBody`) so users see the API's
/// actual error message (e.g. insufficient balance, invalid model, context
/// limit) instead of a generic "HTTP 400".
Future<LlmException> mapDioExceptionAsync(DioException e) async {
  dynamic body = e.response?.data;
  if (body is ResponseBody) {
    try {
      final bytes = <int>[];
      await for (final chunk
          in body.stream.timeout(const Duration(seconds: 3))) {
        bytes.addAll(chunk);
        if (bytes.length >= 4096) break;
      }
      final text = utf8.decode(bytes, allowMalformed: true).trim();
      if (text.isNotEmpty) {
        try {
          body = jsonDecode(text);
        } catch (_) {
          body = text;
        }
      }
    } catch (_) {
      // Fall back to status-based error message.
    }
  }
  return mapDioException(e, decodedBody: body);
}

String? _extractMessage(dynamic data) {
  if (data is Map) {
    final error = data['error'];
    if (error is Map && error['message'] is String) {
      return error['message'] as String;
    }
    if (error is String && error.trim().isNotEmpty) {
      return error.trim();
    }
    if (data['message'] is String) {
      return data['message'] as String;
    }
  } else if (data is String && data.trim().isNotEmpty) {
    final trimmed = data.trim();
    return trimmed.length > 240 ? '${trimmed.substring(0, 240)}…' : trimmed;
  }
  return null;
}
