import 'dart:convert';

import '../../../core/utils/app_exception.dart';

typedef ImportedChatMessage = ({
  String role,
  String content,
  int? timestamp,
  bool visibleToAi,
  String metadata,
});

List<ImportedChatMessage> parseSillyTavernChat(String text) {
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  final messages = <ImportedChatMessage>[];
  var hasHeader = false;
  var lineNumber = 0;
  for (final line in const LineSplitter().convert(text)) {
    lineNumber++;
    if (line.trim().isEmpty) continue;
    final Object? row;
    try {
      row = jsonDecode(line);
    } on FormatException {
      throw AppException('第 $lineNumber 行不是有效的 JSON');
    }
    if (row is! Map<String, dynamic>) {
      throw AppException('第 $lineNumber 行不是有效的聊天记录');
    }
    if (!hasHeader) {
      if (row.containsKey('mes') ||
          !(row.containsKey('user_name') ||
              row.containsKey('character_name') ||
              row.containsKey('chat_metadata'))) {
        throw AppException('第 $lineNumber 行缺少酒馆聊天文件头');
      }
      hasHeader = true;
      continue;
    }
    final content = row['mes'];
    final isUser = row['is_user'];
    if (content is! String || isUser is! bool) {
      throw AppException('第 $lineNumber 行缺少消息文本或发言人类型');
    }
    final swipes = row['swipes'];
    final selected = row['swipe_id'];
    if (swipes != null &&
        (swipes is! List ||
            swipes.isEmpty ||
            swipes.any((value) => value is! String) ||
            selected is! int ||
            selected < 0 ||
            selected >= swipes.length)) {
      throw AppException('第 $lineNumber 行的候选回复或选中项无效');
    }
    messages.add((
      role: isUser ? 'user' : 'assistant',
      content: content,
      timestamp: _parseTimestamp(row['send_date']),
      visibleToAi: row['is_system'] != true,
      metadata: jsonEncode({
        'sillytavern': {
          for (final key in ['swipes', 'swipe_id', 'swipe_info', 'extra'])
            if (row.containsKey(key)) key: row[key],
        },
      }),
    ));
  }
  if (messages.isEmpty) throw AppException('酒馆聊天文件没有可导入的消息');
  return messages;
}

final _legacyDate = RegExp(
  r'^(\d{4}-\d{2}-\d{2})@(\d{2})h(\d{2})m(\d{2})s(\d{3})ms$',
);

int? _parseTimestamp(Object? input) {
  if (input is int) return input;
  if (input is! String) return null;
  final legacy = _legacyDate.firstMatch(input);
  final iso = legacy == null
      ? input
      : '${legacy[1]}T${legacy[2]}:${legacy[3]}:${legacy[4]}.${legacy[5]}';
  return DateTime.tryParse(iso)?.millisecondsSinceEpoch;
}
