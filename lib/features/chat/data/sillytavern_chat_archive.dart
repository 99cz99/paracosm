import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/db/database.dart';
import '../../../core/utils/app_exception.dart';
import 'chat_bundle.dart';
import 'session_exporter.dart';
import 'sillytavern_chat_import.dart';

/// A transport container, not a native ST ZIP-import format. chat.jsonl uses
/// ST's normal contract; user/* resources are relative to its user directory.
class SillyTavernChatArchive {
  SillyTavernChatArchive(this.db, this.mediaRoot);
  final AppDatabase db;
  final Directory mediaRoot;
  static const _link = '_st_attachment';

  Future<String> import(String sourceSessionId, List<int> bytes) async {
    if (bytes.length > ChatBundle.maxBytes * 2) throw AppException('压缩包超过大小限制');
    final archive = ZipDecoder().decodeBytes(bytes);
    if (archive.length > 4096) throw AppException('压缩包文件数量过多');
    final entries = <String, ArchiveFile>{};
    var size = 0;
    for (final file in archive) {
      final name = _safePath(file.name);
      if (!file.isFile) continue;
      if (entries.containsKey(name)) throw AppException('压缩包包含重复路径');
      if (file.size < 0 || file.size > ChatBundle.maxBytes) {
        throw AppException('解压后总量超过 32 MB');
      }
      size += file.size;
      if (size > ChatBundle.maxBytes) throw AppException('解压后总量超过 32 MB');
      entries[name] = file;
    }
    final transcripts = entries.keys.where((name) => name.toLowerCase().endsWith('.jsonl')).toList();
    if (transcripts.length != 1) throw AppException('请选择只包含一份 JSONL 聊天记录的资源包');
    final transcriptBytes = entries[transcripts.single]!.content;
    var actualSize = transcriptBytes.length;
    if (actualSize > ChatBundle.maxBytes) throw AppException('解压后总量超过 32 MB');
    final text = utf8.decode(transcriptBytes);
    final messages = parseSillyTavernChat(text);
    final rows = <Map<String, dynamic>>[];
    for (final message in messages) {
      final parent = const Uuid().v4();
      final metadata = jsonDecode(message.metadata) as Map<String, dynamic>;
      metadata['_st_message_id'] = parent;
      rows.add({
        'role': message.role, 'content': message.content, 'type': null,
        'timestamp': message.timestamp ?? DateTime.now().millisecondsSinceEpoch,
        'visibleToAi': message.visibleToAi, 'metadata': jsonEncode(metadata),
      });
      final fields = metadata['sillytavern'] as Map;
      final extra = fields['extra'];
      if (extra is! Map) continue;
      final attachments = <({String key, int index, Map descriptor})>[];
      for (final key in ['media', 'files']) {
        final values = extra[key];
        if (values == null) continue;
        if (values is! List) throw AppException('附件列表格式无效');
        for (final (index, value) in values.indexed) {
          if (value is! Map || value['url'] is! String) throw AppException('附件地址无效');
          attachments.add((key: key, index: index, descriptor: value));
        }
      }
      if (extra['image'] is String && (extra['image'] as String).isNotEmpty) {
        attachments.add((key: 'image', index: 0, descriptor: {'url': extra['image'], 'type': 'image'}));
      }
      for (final attachment in attachments) {
        final url = attachment.descriptor['url'] as String;
        final uri = Uri.tryParse(url);
        if (uri == null || uri.hasScheme || uri.hasAuthority || uri.hasQuery || uri.hasFragment) {
          throw AppException('资源包必须包含本地附件，不能依赖远端地址');
        }
        final path = _safePath(Uri.decodeComponent(uri.path).replaceFirst(RegExp(r'^/'), ''));
        final file = entries[path];
        if (file == null) throw AppException('聊天附件缺失：${p.posix.basename(path)}');
        final content = file.content;
        actualSize += content.length;
        if (actualSize > ChatBundle.maxBytes) throw AppException('附件总量超过 32 MB');
        final filename = (attachment.descriptor['name'] ?? attachment.descriptor['title'] ?? p.posix.basename(path)).toString();
        rows.add({
          'role': message.role, 'content': '',
          'type': attachment.key == 'image' || attachment.descriptor['type'] == 'image' ? 'image' : 'file',
          'timestamp': message.timestamp ?? DateTime.now().millisecondsSinceEpoch,
          'visibleToAi': false, 'media': base64Encode(content), 'filename': p.posix.basename(filename),
          'metadata': jsonEncode({_link: {
            'parent': parent, 'key': attachment.key, 'index': attachment.index,
          }}),
        });
      }
    }
    // Reuse native bundle validation, staging, transaction and cleanup.
    return ChatBundle(db, mediaRoot).import(sourceSessionId, jsonEncode({
      'format': 'paracosm-chat-bundle', 'version': 1, 'messages': rows,
    }));
  }

  Future<List<int>> export(String sessionId, {required String characterName, String userName = 'User'}) async {
    final native = jsonDecode(await ChatBundle(db, mediaRoot).export(sessionId)) as Map;
    final rows = native['messages'] as List;
    final archive = Archive();
    final output = <Map<String, dynamic>>[];
    final parents = <String, Map<String, dynamic>>{};
    final originalExtras = <String, Map<String, dynamic>>{};
    final textRows = <int, Map<String, dynamic>>{};
    final header = jsonDecode(const LineSplitter().convert(exportSillyTavernChatJsonl(
      [], characterName: characterName, userName: userName,
    )).first) as Map<String, dynamic>;
    output.add(header);
    for (final (index, raw) in rows.indexed) {
      final message = raw as Map;
      if (message['type'] != null || !['user', 'assistant'].contains(message['role'])) continue;
      final metadata = jsonDecode(message['metadata'] as String) as Map;
      final fields = metadata['sillytavern'];
      final row = <String, dynamic>{
        'name': message['role'] == 'user' ? userName : characterName,
        'is_user': message['role'] == 'user', 'is_system': message['visibleToAi'] != true,
        'send_date': DateTime.fromMillisecondsSinceEpoch(message['timestamp'] as int, isUtc: true).toIso8601String(),
        'mes': message['content'], 'extra': <String, dynamic>{},
        if (fields is Map)
          for (final key in ['swipes', 'swipe_id', 'swipe_info', 'extra'])
            if (fields.containsKey(key)) key: fields[key],
      };
      if (metadata['_st_message_id'] is String) {
        final parentId = metadata['_st_message_id'] as String;
        parents[parentId] = row;
        if (row['extra'] is Map) {
          final orig = Map<String, dynamic>.from(row['extra'] as Map);
          originalExtras[parentId] = orig;
          final cleaned = Map<String, dynamic>.from(orig)
            ..remove('image')
            ..remove('media')
            ..remove('files');
          row['extra'] = cleaned;
        }
      }
      textRows[index] = row;
      output.add(row);
    }
    for (final (index, raw) in rows.indexed) {
      final row = raw as Map;
      if (row['type'] != 'image' && row['type'] != 'file') continue;
      final metadata = jsonDecode(row['metadata'] as String) as Map;
      final link = metadata[_link];
      Map<String, dynamic>? parent;
      String? parentId;
      if (link is Map) {
        parentId = link['parent'] as String?;
        parent = parentId == null ? null : parents[parentId];
        if (parent == null) throw AppException('附件所属消息已删除，无法保留酒馆关联');
      }
      if (parent == null) {
        parent = {
          'name': row['role'] == 'user' ? userName : characterName,
          'is_user': row['role'] == 'user', 'is_system': false,
          'mes': '', 'send_date': DateTime.fromMillisecondsSinceEpoch(row['timestamp'] as int, isUtc: true).toIso8601String(),
          'extra': <String, dynamic>{},
        };
        // Native standalone attachment keeps its position among text messages.
        final nextText = textRows.keys.where((key) => key > index).firstOrNull;
        final next = nextText == null ? -1 : output.indexOf(textRows[nextText]!);
        if (next < 0) { output.add(parent); } else { output.insert(next, parent); }
      }
      final filename = row['filename'] as String;
      final extension = p.extension(filename);
      final suffix = RegExp(r'^\.[a-zA-Z0-9]{1,10}$').hasMatch(extension) ? extension : '';
      final path = 'user/${row['type'] == 'image' ? 'images' : 'files'}/${const Uuid().v4()}$suffix';
      final data = base64Decode(row['media'] as String);
      archive.addFile(ArchiveFile(path, data.length, data));
      final extra = parent['extra'] is Map ? Map<String, dynamic>.from(parent['extra'] as Map) : <String, dynamic>{};
      parent['extra'] = extra;
      final key = link is Map ? link['key'] as String : (row['type'] == 'image' ? 'media' : 'files');
      if (key == 'image') {
        extra['image'] = path;
      } else {
        final values = extra[key] is List ? List<dynamic>.from(extra[key] as List) : <dynamic>[];
        extra[key] = values;
        final origList = parentId == null ? null : originalExtras[parentId]?[key];
        final origSlot = link is Map ? link['index'] as int : -1;
        final original = origList is List && origSlot >= 0 && origSlot < origList.length && origList[origSlot] is Map
            ? Map<String, dynamic>.from(origList[origSlot] as Map)
            : <String, dynamic>{};
        original['url'] = path;
        if (key == 'files') {
          original.addAll({'name': filename, 'size': data.length});
        } else {
          original.putIfAbsent('type', () => 'image');
          original.putIfAbsent('title', () => filename);
          original.putIfAbsent('source', () => 'upload');
        }
        values.add(original);
      }
    }
    final resourcePaths = archive.map((file) => file.name).toSet();
    for (final row in output.skip(1)) {
      final extra = row['extra'];
      if (extra is! Map) continue;
      final urls = <String>[
        if (extra['image'] is String && (extra['image'] as String).isNotEmpty) extra['image'] as String,
        for (final key in ['media', 'files'])
          if (extra[key] is List)
            for (final value in extra[key] as List)
              if (value is Map && value['url'] is String) value['url'] as String,
      ];
      if (urls.any((url) => !resourcePaths.contains(url))) {
        throw AppException('存在未打包的酒馆附件，请先导入包含资源的 ZIP');
      }
    }
    final transcript = utf8.encode(output.map(jsonEncode).join('\n'));
    archive.addFile(ArchiveFile('chat.jsonl', transcript.length, transcript));
    final readme = utf8.encode('This ZIP is a transfer container, not a SillyTavern native ZIP import.\nImport chat.jsonl into the matching character. Copy user/ into the selected SillyTavern user data directory before opening the chat.\nOnly synthetic or explicitly selected data is included.\n');
    archive.addFile(ArchiveFile('README.txt', readme.length, readme));
    if (archive.fold<int>(0, (sum, file) => sum + file.size) > ChatBundle.maxBytes) {
      throw AppException('聊天及资源总量超过 32 MB');
    }
    return ZipEncoder().encode(archive);
  }

  static String _safePath(String name) {
    if (name.isEmpty || name.contains('\\') || name.contains('\u0000') ||
        p.posix.isAbsolute(name) || name.contains(':') ||
        name.split('/').any((part) => part == '..' || part == '.')) {
      throw AppException('资源包包含不安全路径');
    }
    return name.replaceFirst(RegExp(r'/$'), '');
  }
}
