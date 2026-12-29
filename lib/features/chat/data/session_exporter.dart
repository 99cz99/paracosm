import 'dart:convert';

import '../../../core/db/database.dart';

/// Exports a session's chat transcript as a shareable JSON document
/// (`type: paracosm_session`).
String exportSessionJson(Session session, List<Message> messages) =>
    jsonEncode({
      'type': 'paracosm_session',
      'title': session.title ?? '',
      'characterId': session.characterId,
      'worldId': session.worldId ?? '',
      'messages': [
        for (final m in messages)
          {'role': m.role, 'content': m.content, 'timestamp': m.timestamp},
      ],
    });

/// Exports a single chat's text to SillyTavern's JSONL transcript format.
String exportSillyTavernChatJsonl(
  List<Message> messages, {
  required String characterName,
  String userName = 'User',
}) {
  final ordered = [...messages]
    ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
  final lines = <String>[
    jsonEncode({
      'user_name': userName,
      'character_name': characterName,
      'chat_metadata': <String, Object?>{},
    }),
    for (final message in ordered)
      if (message.type == null &&
          (message.role == 'user' || message.role == 'assistant'))
        jsonEncode({
          'name': message.role == 'user' ? userName : characterName,
          'is_user': message.role == 'user',
          'is_system': !message.visibleToAi,
          'send_date': DateTime.fromMillisecondsSinceEpoch(
            message.timestamp,
            isUtc: true,
          ).toIso8601String(),
          'mes': message.content,
          'extra': <String, Object?>{},
          ..._importedFields(message.metadata),
        }),
  ];
  return lines.join('\n');
}

Map<String, dynamic> _importedFields(String metadata) {
  try {
    final decoded = jsonDecode(metadata);
    final fields = decoded is Map ? decoded['sillytavern'] : null;
    if (fields is! Map) return {};
    return {
      for (final key in ['swipes', 'swipe_id', 'swipe_info', 'extra'])
        if (fields.containsKey(key)) key: fields[key],
    };
  } on FormatException {
    return {};
  }
}
