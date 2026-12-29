import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../db/database.dart';

/// Exports a system-prompt preset to a shareable JSON document, round-trippable
/// via [parseSystemPromptImport].
String exportSystemPromptPresetJson(SystemPromptPreset p) => jsonEncode({
      'type': 'paracosm_sysprompt',
      'name': p.name,
      'content': p.content,
    });

/// Parses an imported system-prompt preset into zero or more companions.
///
/// Recognizes the common SillyTavern shapes:
/// 1. simple `{name, content|prompt|system_prompt}` (content is a string);
/// 2. prompt template `{prompt: [{role, content}, …]}` — one preset;
/// 3. settings export `{prompts: [{name, content, …}, …]}` — one preset per
///    block with non-empty content.
/// Falls back to plain text only when the document is NOT JSON (the whole text
/// becomes one preset). Unrecognized JSON returns empty.
List<SystemPromptPresetsCompanion> parseSystemPromptImport(
  String text, {
  String? fallbackName,
}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return const [];
  final now = DateTime.now().millisecondsSinceEpoch;

  SystemPromptPresetsCompanion make(String name, String content) {
    final resolved =
        name.trim().isEmpty ? (fallbackName ?? '未命名预设') : name.trim();
    return SystemPromptPresetsCompanion.insert(
      id: const Uuid().v4(),
      name: resolved,
      content: content.trim(),
      createdAt: now,
      updatedAt: now,
    );
  }

  dynamic decoded;
  var isJson = false;
  try {
    decoded = jsonDecode(trimmed);
    isJson = true;
  } catch (_) {
    isJson = false;
  }

  if (isJson && decoded is Map<String, dynamic>) {
    // 1. Simple string content.
    final simple = decoded['content'] ?? decoded['prompt'] ?? decoded['system_prompt'];
    if (simple is String && simple.trim().isNotEmpty) {
      return [make((decoded['name'] ?? '').toString(), simple)];
    }

    // 2. Prompt template: `prompt` is a list of {role, content} messages.
    final prompt = decoded['prompt'];
    if (prompt is List) {
      final content = prompt
          .whereType<Map>()
          .map(_formatMessage)
          .where((s) => s.isNotEmpty)
          .join('\n\n');
      if (content.isNotEmpty) {
        return [make((decoded['name'] ?? '').toString(), content)];
      }
    }

    // 3. Settings export: `prompts` is a list of prompt blocks. These belong
    // to ONE preset (SillyTavern's prompt manager), so concatenate enabled
    // non-empty blocks in `prompt_order` (when present) into one system prompt.
    final prompts = decoded['prompts'];
    if (prompts is List) {
      final content = _assemblePrompts(prompts, decoded['prompt_order']);
      if (content.isNotEmpty) {
        return [make((decoded['name'] ?? '').toString(), content)];
      }
    }
  }

  // JSON but an unrecognized shape → no usable content.
  if (isJson) return const [];

  // Plain text: the whole document becomes one preset.
  return [make(fallbackName ?? '未命名预设', trimmed)];
}

/// Concatenates enabled, non-marker blocks from a SillyTavern `prompts` array.
/// When `prompt_order` is present (preferring character_id 100001 or the last
/// entry with a non-empty `order`), respects its exact ordering and enabled
/// flags; otherwise keeps every block whose `enabled != false` & `marker != true`.
String _assemblePrompts(List<dynamic> prompts, dynamic promptOrder) {
  final maps = prompts.whereType<Map>().toList();
  final byId = <String, Map>{};
  for (final p in maps) {
    final id = p['identifier']?.toString();
    if (id != null && id.isNotEmpty) byId[id] = p;
  }

  List<dynamic>? activeOrder;
  if (promptOrder is List && byId.isNotEmpty) {
    for (final entry in promptOrder.whereType<Map>()) {
      final order = entry['order'];
      if (order is! List || order.isEmpty) continue;
      if (entry['character_id'] == 100001) {
        activeOrder = order;
        break;
      }
      activeOrder = order;
    }
  }

  final blocks = <String>[];
  if (activeOrder != null) {
    for (final item in activeOrder.whereType<Map>()) {
      if (item['enabled'] == false) continue;
      final id = item['identifier']?.toString();
      if (id == null) continue;
      final p = byId[id];
      if (p == null || p['marker'] == true) continue;
      if (item['enabled'] == null && p['enabled'] == false) continue;
      final text = (p['content'] ?? '').toString().trim();
      if (text.isNotEmpty) blocks.add(text);
    }
  } else {
    for (final p in maps) {
      if (p['marker'] == true || p['enabled'] == false) continue;
      final text = (p['content'] ?? '').toString().trim();
      if (text.isNotEmpty) blocks.add(text);
    }
  }
  return blocks.join('\n\n');
}

/// Renders one prompt-template message as `role: content`, skipping empties.
String _formatMessage(Map m) {
  final role = (m['role'] ?? '').toString().trim();
  final content = (m['content'] ?? '').toString().trim();
  if (content.isEmpty) return '';
  return role.isEmpty ? content : '$role: $content';
}
