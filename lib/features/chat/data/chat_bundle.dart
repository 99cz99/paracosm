import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/db/database.dart';
import '../../../core/utils/app_exception.dart';

/// Portable native transcripts include media bytes and retain message metadata.
class ChatBundle {
  ChatBundle(this.db, this.mediaRoot);

  final AppDatabase db;
  final Directory mediaRoot;
  static const maxBytes = 32 * 1024 * 1024;

  Future<String> export(String sessionId) async {
    final messages = await db.getMessages(sessionId);
    final rows = <Map<String, dynamic>>[];
    var total = 0;
    String? resolvedRoot;
    for (final message in messages) {
      String? media;
      String? filename;
      if (message.type == 'image' || message.type == 'file') {
        final file = File(message.content);
        if (!await file.exists()) {
          throw AppException('附件已缺失：${p.basename(message.content)}');
        }
        resolvedRoot ??= await mediaRoot.resolveSymbolicLinks();
        final resolved = await file.resolveSymbolicLinks();
        if (!p.isWithin(resolvedRoot, resolved)) {
          throw AppException('附件不在应用媒体目录内');
        }
        if (total + await file.length() > maxBytes) throw AppException('附件总量超过 32 MB');
        final bytes = await file.readAsBytes();
        total += bytes.length;
        if (total > maxBytes) throw AppException('附件总量超过 32 MB');
        media = base64Encode(bytes);
        try {
          final metadata = jsonDecode(message.metadata);
          final original = metadata is Map ? metadata['filename'] : null;
          filename = original is String && original.isNotEmpty
              ? p.basename(original) : p.basename(file.path);
        } on FormatException {
          filename = p.basename(file.path);
        }
      }
      rows.add({
        'role': message.role,
        'content': media == null ? message.content : '',
        'type': message.type,
        'timestamp': message.timestamp,
        'visibleToAi': message.visibleToAi,
        'metadata': message.metadata,
        'media': ?media,
        'filename': ?filename,
      });
    }
    return jsonEncode({'format': 'paracosm-chat-bundle', 'version': 1, 'messages': rows});
  }

  Future<String> import(String sourceSessionId, String text) async {
    if (utf8.encode(text).length > maxBytes * 2) {
      throw AppException('聊天包超过大小限制');
    }
    final decoded = jsonDecode(text);
    if (decoded is! Map ||
        decoded['format'] != 'paracosm-chat-bundle' ||
        decoded['version'] != 1 ||
        decoded['messages'] is! List ||
        (decoded['messages'] as List).isEmpty) {
      throw AppException('聊天包格式无效');
    }
    final rows = <Map<String, dynamic>>[];
    var total = 0;
    for (final raw in decoded['messages'] as List) {
      if (raw is! Map<String, dynamic> ||
          !const ['user', 'assistant', 'system'].contains(raw['role']) || raw['content'] is! String ||
          raw['timestamp'] is! int || raw['visibleToAi'] is! bool ||
          raw['metadata'] is! String ||
          (raw['type'] != null && raw['type'] is! String)) {
        throw AppException('聊天包消息无效');
      }
      final row = Map<String, dynamic>.from(raw);
      final metadata = jsonDecode(row['metadata'] as String);
      if (metadata is! Map<String, dynamic>) throw AppException('消息元数据无效');
      if (row['type'] == 'image' || row['type'] == 'file') {
        if (row['media'] is! String || row['filename'] is! String) {
          throw AppException('聊天包缺少附件');
        }
        final encoded = row['media'] as String;
        if (encoded.length > ((maxBytes - total + 2) ~/ 3) * 4) {
          throw AppException('附件总量超过 32 MB');
        }
        final bytes = base64Decode(encoded);
        total += bytes.length;
        if (total > maxBytes) throw AppException('附件总量超过 32 MB');
        row['bytes'] = bytes;
      }
      rows.add(row);
    }
    await mediaRoot.create(recursive: true);
    final directory = await mediaRoot.createTemp('restored_media_');
    try {
      for (final (index, row) in rows.indexed) {
        if (row['bytes'] case final List<int> bytes) {
          final suffix = p.extension(row['filename'] as String);
          final extension = RegExp(r'^\.[a-zA-Z0-9]{1,10}$').hasMatch(suffix) ? suffix : '';
          final file = File(p.join(directory.path, '$index$extension'));
          await file.writeAsBytes(bytes, flush: true);
          row['content'] = file.path;
          final metadata = jsonDecode(row['metadata'] as String);
          if (metadata is! Map<String, dynamic>) {
            throw AppException('附件元数据无效');
          }
          metadata['filename'] = p.basename(row['filename'] as String);
          row['metadata'] = jsonEncode(metadata);
        }
      }
      return await db.transaction(() async {
        final source = await db.getSession(sourceSessionId);
        if (source == null) throw AppException('原会话已不存在');
        final id = const Uuid().v4();
        final now = DateTime.now().millisecondsSinceEpoch;
        await db.insertSession(SessionsCompanion.insert(
          id: id, characterId: source.characterId, worldId: Value(source.worldId),
          adaptationId: Value(source.adaptationId), title: const Value('导入的聊天包'),
          memoryEnabled: const Value(false),
          createdAt: now, updatedAt: now, lastMessageAt: now,
        ));
        for (final (index, row) in rows.indexed) {
          await db.insertMessage(MessagesCompanion.insert(
            id: const Uuid().v4(), sessionId: id, role: row['role'] as String,
            content: row['content'] as String, orderIndex: index,
            timestamp: row['timestamp'] as int, type: Value(row['type'] as String?),
            visibleToAi: Value(row['visibleToAi'] as bool),
            metadata: Value(row['metadata'] as String),
          ));
        }
        return id;
      });
    } catch (_) {
      await directory.delete(recursive: true);
      rethrow;
    }
  }
}
