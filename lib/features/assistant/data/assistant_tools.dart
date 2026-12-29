import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:uuid/uuid.dart';

import '../../../core/db/database.dart';
import '../../../core/utils/app_exception.dart';
import '../../chat/data/memory_service.dart';

const _uuid = Uuid();

const _readToolNames = <String>{
  'list_characters',
  'get_character',
  'list_worlds',
  'get_world',
  'list_worldbooks',
  'get_worldbook',
  'list_presets',
  'get_memory',
  'get_settings',
};

const _destructiveToolNames = <String>{
  'delete_character',
  'delete_world',
  'delete_worldbook_entry',
  'delete_system_prompt_preset',
};

/// A structured action emitted by a built-in assistant inside
/// `<paracosm_action>{...}</paracosm_action>`.
class AssistantAction {
  const AssistantAction({
    required this.tool,
    required this.args,
    this.summary,
  });

  final String tool;
  final Map<String, dynamic> args;
  final String? summary;

  bool get isRead => _readToolNames.contains(tool);
  bool get isDestructive => _destructiveToolNames.contains(tool);

  String get badgeLabel {
    if (isRead) return '读取';
    if (isDestructive) return '删除';
    if (tool.startsWith('upsert_')) return '新增 / 更新';
    if (tool == 'bind_character_preset') {
      return args['bind'] == false ? '解绑' : '绑定';
    }
    return '修改';
  }

  String get displayTitle {
    final s = summary?.trim();
    if (s != null && s.isNotEmpty) return s;
    final target = (args['name'] ??
            args['characterName'] ??
            args['worldName'] ??
            args['worldbookName'] ??
            args['presetName'] ??
            args['characterId'] ??
            args['worldId'] ??
            args['worldbookId'] ??
            '')
        .toString()
        .trim();
    return switch (tool) {
      'update_character' => '修改角色${target.isEmpty ? '' : '「$target」'}',
      'delete_character' => '删除角色${target.isEmpty ? '' : '「$target」'}',
      'update_world' => '修改异世界${target.isEmpty ? '' : '「$target」'}',
      'delete_world' => '删除异世界${target.isEmpty ? '' : '「$target」'}',
      'upsert_worldbook_entry' => '编辑世界书条目${target.isEmpty ? '' : '（$target）'}',
      'delete_worldbook_entry' => '删除世界书条目${target.isEmpty ? '' : '（$target）'}',
      'upsert_system_prompt_preset' =>
        '保存系统提示词预设${target.isEmpty ? '' : '「$target」'}',
      'delete_system_prompt_preset' =>
        '删除系统提示词预设${target.isEmpty ? '' : '「$target」'}',
      'bind_character_preset' =>
        '${args['bind'] == false ? '解绑' : '绑定'}角色系统提示词预设',
      'update_memory' => '修改角色记忆${target.isEmpty ? '' : '「$target」'}',
      'update_settings' => '修改应用设置',
      'upsert_sampling_preset' => '保存采样预设${target.isEmpty ? '' : '「$target」'}',
      _ => tool,
    };
  }

  String get detailPreview {
    try {
      return const JsonEncoder.withIndent('  ').convert(args);
    } catch (_) {
      return args.toString();
    }
  }
}

class AssistantWriteResult {
  const AssistantWriteResult({
    required this.ok,
    required this.message,
    this.affectedCharacterId,
  });

  final bool ok;
  final String message;
  final String? affectedCharacterId;
}

final _closedActionRe = RegExp(
  r'<paracosm_action>\s*([\s\S]*?)\s*</paracosm_action>',
  caseSensitive: false,
);

final _openActionRe = RegExp(
  r'<paracosm_action>[\s\S]*$',
  caseSensitive: false,
);

/// Parses all valid `<paracosm_action>{...}</paracosm_action>` blocks from
/// [content].
List<AssistantAction> parseAssistantActions(String content) {
  final out = <AssistantAction>[];
  for (final m in _closedActionRe.allMatches(content)) {
    final raw = (m.group(1) ?? '').trim();
    if (raw.isEmpty) continue;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) continue;
      final tool = (decoded['tool'] ?? '').toString().trim();
      if (tool.isEmpty) continue;
      final rawArgs = decoded['args'];
      final args = rawArgs is Map
          ? Map<String, dynamic>.from(rawArgs)
          : <String, dynamic>{};
      final summary = decoded['summary']?.toString().trim();
      out.add(AssistantAction(tool: tool, args: args, summary: summary));
    } catch (_) {
      // Skip malformed action blocks gracefully.
    }
  }
  return out;
}

/// Removes `<paracosm_action>...</paracosm_action>` blocks (and any trailing
/// unclosed `<paracosm_action>...` while streaming) so the chat bubble renders
/// clean prose without raw JSON.
String stripAssistantActionTags(String content) {
  var out = content.replaceAll(_closedActionRe, '');
  out = out.replaceFirst(_openActionRe, '');
  return out.trim();
}

/// Executes read and write tools for built-in assistants against [AppDatabase].
class AssistantTools {
  AssistantTools._();

  /// Concise protocol & tool documentation appended to built-in assistant
  /// system prompts.
  static const String toolPromptGuide = '''

【读取与编辑软件数据能力】
你可以直接读取用户的本地数据，或提议修改软件数据（修改类操作会在消息下方生成确认卡片，经用户点击「应用」后才会生效）。
调用方式：在回复中输出 `<paracosm_action>{"tool":"工具名","args":{...},"summary":"简短中文说明"}</paracosm_action>`。

1. 读取工具（自动静默执行，系统会把真实结果返回给你，再由你整理回复给用户；调用读取工具时只输出标签，不要编造数据）：
- list_characters：列出所有角色（args: {}）
- get_character：读取角色详情与正则脚本（args: {"name":"角色名"} 或 {"characterId":"id"}）
- list_worlds：列出所有异世界（args: {}）
- get_world：读取异世界详情（args: {"name":"世界名"} 或 {"worldId":"id"}）
- list_worldbooks：列出所有共享世界书（args: {}）
- get_worldbook：读取世界书完整条目（args: {"name":"世界书名"} 或 {"worldbookId":"id"}）
- list_presets：列出所有系统提示词预设与采样预设（args: {}）
- get_memory：读取角色记忆（args: {"characterName":"角色名","worldId":""}）
- get_settings：读取应用配置（用户名、向量召回开关、默认模型等，不含 API Key）（args: {}）

2. 写入 / 删除工具（向用户解释改动后，在回复末尾输出标签，用户点确认卡片后执行）：
- update_character：局部修改角色（args: {"name":"原角色名"或"characterId","fields":{"name","description","personality","scenario","first_mes","alternate_greetings","system_prompt","mes_example","post_history_instructions","creator_notes","nickname","tags","virtualAge","realAge","regex_scripts"}}）
- delete_character：删除普通角色（args: {"name":"角色名"或"characterId"}）
- update_world：局部修改异世界（args: {"name":"原世界名"或"worldId","fields":{"name","description","rules","initialState","npcPool"}}）
- delete_world：删除异世界（args: {"name":"世界名"或"worldId"}）
- upsert_worldbook_entry：新增或更新世界书条目（args: {"worldbookName":"世界书名"或"worldbookId","entry":{"comment":"条目名","keys":["关键词"],"secondary_keys":[],"content":"内容","constant":false,"enabled":true,"priority":10,"probability":100,"group":"","delay":0}}）
- delete_worldbook_entry：删除世界书条目（args: {"worldbookName":"世界书名"或"worldbookId","comment":"条目名"} 或 {"index":0}）
- upsert_system_prompt_preset：新建或更新系统提示词预设（args: {"name":"预设名","content":"内容","description":""}）
- delete_system_prompt_preset：删除系统提示词预设（args: {"name":"预设名"或"presetId"}）
- bind_character_preset：为角色绑定/解绑系统提示词预设（args: {"characterName":"角色名","presetName":"预设名","bind":true}）
- update_memory：修改角色×世界记忆（args: {"characterName":"角色名","worldId":"","state":{...},"summaryText":"...","relation":{...},"affinity":{...}}）
- update_settings：修改应用设置（args: {"user_name":"...","vector_recall_enabled":true,"vector_recall_top_k":3}）
- upsert_sampling_preset：新建或更新采样预设（args: {"name":"预设名","temperature":1.0,"topP":1.0,"maxTokens":4096,"presencePenalty":0.0,"frequencyPenalty":0.0}）

使用原则：
- 当用户问到“我有哪些角色/世界/世界书/预设/设置/记忆”或要求“帮我改某某角色/世界书/记忆/设置”时，先用读取工具查清真实数据，再回答或提出精确修改。
- 严禁编造不存在的 ID 或内容；修改前尽量先读取目标对象。''';

  /// Executes a read-only tool and returns a compact JSON string.
  static Future<String> executeRead(
    AppDatabase db,
    AssistantAction action,
  ) async {
    try {
      final result = switch (action.tool) {
        'list_characters' => await _listCharacters(db),
        'get_character' => await _getCharacter(db, action.args),
        'list_worlds' => await _listWorlds(db),
        'get_world' => await _getWorld(db, action.args),
        'list_worldbooks' => await _listWorldbooks(db),
        'get_worldbook' => await _getWorldbook(db, action.args),
        'list_presets' => await _listPresets(db),
        'get_memory' => await _getMemory(db, action.args),
        'get_settings' => await _getSettings(db),
        _ => {'error': '未知读取工具：${action.tool}'},
      };
      final encoded = jsonEncode(result);
      // Guard against huge payloads blowing the model's context window.
      if (encoded.length > 16000) {
        return '${encoded.substring(0, 16000)}…(结果过长已截断)';
      }
      return encoded;
    } catch (e) {
      return jsonEncode({'error': e is AppException ? e.message : '$e'});
    }
  }

  /// Executes a user-confirmed write/delete tool against [db].
  static Future<AssistantWriteResult> executeWrite(
    AppDatabase db,
    AssistantAction action, {
    void Function(String sessionId)? onInvalidateMemoryJob,
  }) async {
    try {
      return switch (action.tool) {
        'update_character' => await _updateCharacter(db, action.args),
        'delete_character' => await _deleteCharacter(db, action.args),
        'update_world' => await _updateWorld(db, action.args),
        'delete_world' => await _deleteWorld(db, action.args),
        'upsert_worldbook_entry' =>
          await _upsertWorldbookEntry(db, action.args),
        'delete_worldbook_entry' =>
          await _deleteWorldbookEntry(db, action.args),
        'upsert_system_prompt_preset' =>
          await _upsertSystemPromptPreset(db, action.args),
        'delete_system_prompt_preset' =>
          await _deleteSystemPromptPreset(db, action.args),
        'bind_character_preset' => await _bindCharacterPreset(db, action.args),
        'update_memory' => await _updateMemory(
            db,
            action.args,
            onInvalidateMemoryJob: onInvalidateMemoryJob,
          ),
        'update_settings' => await _updateSettings(db, action.args),
        'upsert_sampling_preset' =>
          await _upsertSamplingPreset(db, action.args),
        _ => AssistantWriteResult(
            ok: false,
            message: '不支持的操作：${action.tool}',
          ),
      };
    } catch (e) {
      return AssistantWriteResult(
        ok: false,
        message: e is AppException ? e.message : '执行失败：$e',
      );
    }
  }

  // --- Read implementations ------------------------------------------------

  static Future<Map<String, dynamic>> _listCharacters(AppDatabase db) async {
    final list = (await db.watchCharacters().first)
        .where((c) => c.builtInKey == null && c.sourceType != 'assistant')
        .toList();
    return {
      'count': list.length,
      'characters': [
        for (final c in list)
          () {
            final core = _decodeMap(c.corePersonaJson);
            final scripts = core['regex_scripts'];
            return {
              'id': c.id,
              'name': c.name,
              'tags': _decodeStringList(c.tags),
              'virtualAge': c.virtualAge ?? '',
              'realAge': c.realAge ?? '',
              'hasBuiltInWorldbook': (c.worldbookJson ?? '').isNotEmpty &&
                  c.worldbookJson != '{}',
              'regexScriptCount': scripts is List ? scripts.length : 0,
            };
          }(),
      ],
    };
  }

  static Future<Map<String, dynamic>> _getCharacter(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final c = await _findCharacter(db, args);
    if (c == null) return {'error': '未找到对应角色'};
    final core = _decodeMap(c.corePersonaJson);
    final worldbookIds = await db.getCharacterWorldbookIds(c.id);
    final presetIds = await db.getCharacterSystemPromptIds(c.id);
    final adaptations = await db.watchAdaptationsFor(c.id).first;
    return {
      'id': c.id,
      'name': c.name,
      'tags': _decodeStringList(c.tags),
      'virtualAge': c.virtualAge ?? '',
      'realAge': c.realAge ?? '',
      'description': core['description'] ?? '',
      'personality': core['personality'] ?? '',
      'scenario': core['scenario'] ?? '',
      'first_mes': core['first_mes'] ?? '',
      'alternate_greetings': core['alternate_greetings'] ?? [],
      'system_prompt': core['system_prompt'] ?? '',
      'mes_example': core['mes_example'] ?? '',
      'post_history_instructions': core['post_history_instructions'] ?? '',
      'creator_notes': core['creator_notes'] ?? '',
      'nickname': core['nickname'] ?? '',
      'regex_scripts': core['regex_scripts'] ?? [],
      'boundWorldbookIds': worldbookIds,
      'boundPresetIds': presetIds,
      'adaptations': [
        for (final a in adaptations)
          {
            'worldId': a.adaptation.worldId,
            'worldName': a.worldName ?? '',
            'adaptationJson': a.adaptation.adaptationJson,
          },
      ],
    };
  }

  static Future<Map<String, dynamic>> _listWorlds(AppDatabase db) async {
    final list = await db.watchWorlds().first;
    return {
      'count': list.length,
      'worlds': [
        for (final w in list)
          {'id': w.id, 'name': w.name, 'description': w.description},
      ],
    };
  }

  static Future<Map<String, dynamic>> _getWorld(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final w = await _findWorld(db, args);
    if (w == null) return {'error': '未找到对应异世界'};
    final wbIds = await db.getWorldWorldbookIds(w.id);
    return {
      'id': w.id,
      'name': w.name,
      'description': w.description,
      'rules': _unwrapTextOrRaw(w.rulesJson),
      'initialState': _unwrapTextOrRaw(w.initialStateJson),
      'npcPool': _unwrapTextOrRaw(w.npcPoolJson),
      'boundWorldbookIds': wbIds,
    };
  }

  static Future<Map<String, dynamic>> _listWorldbooks(AppDatabase db) async {
    final list = await db.watchWorldbooks().first;
    return {
      'count': list.length,
      'worldbooks': [
        for (final wb in list)
          () {
            final entries = _extractEntries(wb.bookJson);
            return {
              'id': wb.id,
              'name': wb.name,
              'description': wb.description,
              'entryCount': entries.length,
            };
          }(),
      ],
    };
  }

  static Future<Map<String, dynamic>> _getWorldbook(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final wb = await _findWorldbook(db, args);
    if (wb == null) return {'error': '未找到对应世界书'};
    return {
      'id': wb.id,
      'name': wb.name,
      'description': wb.description,
      'entries': _extractEntries(wb.bookJson),
    };
  }

  static Future<Map<String, dynamic>> _listPresets(AppDatabase db) async {
    final sysPresets = await db.watchSystemPromptPresets().first;
    final samplingPresets = await db.watchPresets().first;
    return {
      'systemPromptPresets': [
        for (final p in sysPresets)
          {
            'id': p.id,
            'name': p.name,
            'description': p.description,
            'contentPreview': p.content.length > 200
                ? '${p.content.substring(0, 200)}…'
                : p.content,
          },
      ],
      'samplingPresets': [
        for (final p in samplingPresets)
          {
            'id': p.id,
            'name': p.name,
            'temperature': p.temperature,
            'topP': p.topP,
            'maxTokens': p.maxTokens,
            'presencePenalty': p.presencePenalty,
            'frequencyPenalty': p.frequencyPenalty,
          },
      ],
    };
  }

  static Future<Map<String, dynamic>> _getMemory(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final c = await _findCharacter(db, args);
    if (c == null) return {'error': '未找到对应角色'};
    final worldId = (args['worldId'] ?? '').toString().trim();
    final mem = await db.getCharacterMemory(c.id, worldId);
    final rel = await db.getCharacterRelation(c.id, worldId);
    final hasSkill = MemoryService.hasSkillGrowth(c);
    final aff = hasSkill ? await db.getCharacterAffinity(c.id, worldId) : null;
    return {
      'characterId': c.id,
      'characterName': c.name,
      'worldId': worldId,
      'state': _decodeMap(mem?.stateJson),
      'summaryText': mem?.summaryText ?? '',
      if (hasSkill)
        'affinity': _decodeMap(aff?.affinityJson)
      else
        'relation': _decodeMap(rel?.relationJson),
    };
  }

  static Future<Map<String, dynamic>> _getSettings(AppDatabase db) async {
    final userName = await db.getSetting('user_name') ?? '我';
    final vectorEnabled =
        (await db.getSetting('vector_recall_enabled')) == 'true';
    final vectorTopK =
        int.tryParse(await db.getSetting('vector_recall_top_k') ?? '') ?? 3;
    final defaultProvider = await db.getDefaultProviderConfig();
    return {
      'user_name': userName,
      'vector_recall_enabled': vectorEnabled,
      'vector_recall_top_k': vectorTopK,
      'defaultProvider': defaultProvider == null
          ? null
          : {
              'name': defaultProvider.name,
              'type': defaultProvider.type,
              'model': defaultProvider.model,
              'memoryModel': defaultProvider.memoryModel ?? '',
              'embeddingModel': defaultProvider.embeddingModel ?? '',
              'contextWindowLimit': defaultProvider.contextWindowLimit ?? 32000,
            },
    };
  }

  // --- Write implementations -----------------------------------------------

  static Future<AssistantWriteResult> _updateCharacter(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final c = await _findCharacter(db, args);
    if (c == null) {
      return const AssistantWriteResult(ok: false, message: '未找到对应角色');
    }
    if (c.builtInKey != null || c.sourceType == 'assistant') {
      return const AssistantWriteResult(ok: false, message: '不能修改内置助手');
    }
    final rawFields = args['fields'];
    final fields = rawFields is Map
        ? Map<String, dynamic>.from(rawFields)
        : Map<String, dynamic>.from(args)
      ..remove('characterId')
      ..remove('characterName');

    final core = _decodeMap(c.corePersonaJson);
    const coreTextKeys = [
      'description',
      'personality',
      'scenario',
      'first_mes',
      'system_prompt',
      'mes_example',
      'post_history_instructions',
      'creator_notes',
      'nickname',
    ];
    for (final k in coreTextKeys) {
      if (fields.containsKey(k)) {
        core[k] = (fields[k] ?? '').toString();
      }
    }
    if (fields['alternate_greetings'] is List) {
      core['alternate_greetings'] = (fields['alternate_greetings'] as List)
          .map((e) => e.toString())
          .toList();
    }
    if (fields['regex_scripts'] is List) {
      core['regex_scripts'] = [
        for (final item in fields['regex_scripts'] as List)
          if (item is Map) Map<String, dynamic>.from(item),
      ];
    }

    final nextName = fields['name'] is String &&
            (fields['name'] as String).trim().isNotEmpty
        ? (fields['name'] as String).trim()
        : c.name;
    final nextTags = fields['tags'] is List
        ? jsonEncode((fields['tags'] as List).map((e) => e.toString()).toList())
        : c.tags;
    final nextVirtualAge = fields.containsKey('virtualAge')
        ? Value<String?>((fields['virtualAge'] ?? '').toString().trim())
        : const Value<String?>.absent();
    final nextRealAge = fields.containsKey('realAge')
        ? Value<String?>((fields['realAge'] ?? '').toString().trim())
        : const Value<String?>.absent();

    await db.updateCharacter(
      c.id,
      CharactersCompanion(
        name: Value(nextName),
        corePersonaJson: Value(jsonEncode(core)),
        tags: Value(nextTags),
        virtualAge: nextVirtualAge,
        realAge: nextRealAge,
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    return AssistantWriteResult(
      ok: true,
      message: '已更新角色「$nextName」',
      affectedCharacterId: c.id,
    );
  }

  static Future<AssistantWriteResult> _deleteCharacter(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final c = await _findCharacter(db, args);
    if (c == null) {
      return const AssistantWriteResult(ok: false, message: '未找到对应角色');
    }
    if (c.builtInKey != null || c.sourceType == 'assistant') {
      return const AssistantWriteResult(ok: false, message: '不能删除内置助手');
    }
    await db.deleteCharacter(c.id);
    return AssistantWriteResult(
      ok: true,
      message: '已删除角色「${c.name}」',
      affectedCharacterId: c.id,
    );
  }

  static Future<AssistantWriteResult> _updateWorld(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final w = await _findWorld(db, args);
    if (w == null) {
      return const AssistantWriteResult(ok: false, message: '未找到对应异世界');
    }
    final rawFields = args['fields'];
    final fields = rawFields is Map
        ? Map<String, dynamic>.from(rawFields)
        : Map<String, dynamic>.from(args)
      ..remove('worldId')
      ..remove('worldName');

    final nextName = fields['name'] is String &&
            (fields['name'] as String).trim().isNotEmpty
        ? (fields['name'] as String).trim()
        : w.name;
    final nextDesc = fields.containsKey('description')
        ? Value((fields['description'] ?? '').toString().trim())
        : const Value<String>.absent();
    final nextRules = fields.containsKey('rules')
        ? Value(_wrapJsonField(fields['rules']))
        : const Value<String>.absent();
    final nextInit = fields.containsKey('initialState')
        ? Value(_wrapJsonField(fields['initialState']))
        : const Value<String>.absent();
    final nextNpc = fields.containsKey('npcPool')
        ? Value(_wrapJsonField(fields['npcPool']))
        : const Value<String>.absent();

    await db.updateWorld(
      w.id,
      WorldsCompanion(
        name: Value(nextName),
        description: nextDesc,
        rulesJson: nextRules,
        initialStateJson: nextInit,
        npcPoolJson: nextNpc,
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    return AssistantWriteResult(ok: true, message: '已更新异世界「$nextName」');
  }

  static Future<AssistantWriteResult> _deleteWorld(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final w = await _findWorld(db, args);
    if (w == null) {
      return const AssistantWriteResult(ok: false, message: '未找到对应异世界');
    }
    await db.deleteWorld(w.id);
    return AssistantWriteResult(ok: true, message: '已删除异世界「${w.name}」');
  }

  static Future<AssistantWriteResult> _upsertWorldbookEntry(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final wb = await _findWorldbook(db, args);
    if (wb == null) {
      return const AssistantWriteResult(ok: false, message: '未找到对应世界书');
    }
    final rawEntry = args['entry'];
    if (rawEntry is! Map) {
      return const AssistantWriteResult(ok: false, message: '缺少 entry 字段');
    }
    final entry = Map<String, dynamic>.from(rawEntry);
    final book = _decodeMap(wb.bookJson);
    final entries = _extractEntries(wb.bookJson);

    final comment =
        (entry['comment'] ?? entry['name'] ?? '').toString().trim();
    final existingIdx = comment.isEmpty
        ? -1
        : entries.indexWhere((e) =>
            (e['comment'] ?? e['name'] ?? '').toString().trim() == comment);

    final normalized = <String, dynamic>{
      if (existingIdx >= 0) ...entries[existingIdx],
      ...entry,
      if (comment.isNotEmpty) 'comment': comment,
      if (entry['enabled'] == null && existingIdx < 0) 'enabled': true,
    };
    if (existingIdx >= 0) {
      entries[existingIdx] = normalized;
    } else {
      entries.add(normalized);
    }

    book['entries'] = entries;
    await db.updateWorldbook(
      wb.id,
      WorldbooksCompanion(
        bookJson: Value(jsonEncode(book)),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    final label = comment.isEmpty ? '新条目' : '「$comment」';
    return AssistantWriteResult(
      ok: true,
      message: existingIdx >= 0
          ? '已更新世界书「${wb.name}」的条目$label'
          : '已向世界书「${wb.name}」新增条目$label',
    );
  }

  static Future<AssistantWriteResult> _deleteWorldbookEntry(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final wb = await _findWorldbook(db, args);
    if (wb == null) {
      return const AssistantWriteResult(ok: false, message: '未找到对应世界书');
    }
    final book = _decodeMap(wb.bookJson);
    final entries = _extractEntries(wb.bookJson);
    var idx = -1;
    final comment = (args['comment'] ?? args['entryName'] ?? '')
        .toString()
        .trim();
    if (comment.isNotEmpty) {
      idx = entries.indexWhere((e) =>
          (e['comment'] ?? e['name'] ?? '').toString().trim() == comment);
    } else if (args['index'] is int) {
      final i = args['index'] as int;
      if (i >= 0 && i < entries.length) idx = i;
    }
    if (idx < 0) {
      return const AssistantWriteResult(ok: false, message: '未找到对应世界书条目');
    }
    final removed = entries.removeAt(idx);
    book['entries'] = entries;
    await db.updateWorldbook(
      wb.id,
      WorldbooksCompanion(
        bookJson: Value(jsonEncode(book)),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    final label = (removed['comment'] ?? removed['name'] ?? '#$idx').toString();
    return AssistantWriteResult(
      ok: true,
      message: '已从世界书「${wb.name}」删除条目「$label」',
    );
  }

  static Future<AssistantWriteResult> _upsertSystemPromptPreset(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final name = (args['name'] ?? '').toString().trim();
    final content = (args['content'] ?? '').toString().trim();
    final description = (args['description'] ?? '').toString().trim();
    if (name.isEmpty || content.isEmpty) {
      return const AssistantWriteResult(ok: false, message: '预设名称和内容不能为空');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final all = await db.watchSystemPromptPresets().first;
    final existing = all.where((p) => p.name == name).firstOrNull;
    if (existing != null) {
      await db.updateSystemPromptPreset(
        existing.id,
        SystemPromptPresetsCompanion(
          content: Value(content),
          description: Value(description),
          updatedAt: Value(now),
        ),
      );
      return AssistantWriteResult(ok: true, message: '已更新系统提示词预设「$name」');
    }
    await db.insertSystemPromptPreset(SystemPromptPresetsCompanion.insert(
      id: _uuid.v4(),
      name: name,
      content: content,
      description: Value(description),
      createdAt: now,
      updatedAt: now,
    ));
    return AssistantWriteResult(ok: true, message: '已新建系统提示词预设「$name」');
  }

  static Future<AssistantWriteResult> _deleteSystemPromptPreset(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final all = await db.watchSystemPromptPresets().first;
    final id = (args['presetId'] ?? args['id'] ?? '').toString().trim();
    final name = (args['presetName'] ?? args['name'] ?? '').toString().trim();
    final target = id.isNotEmpty
        ? all.where((p) => p.id == id).firstOrNull
        : all.where((p) => p.name == name).firstOrNull;
    if (target == null) {
      return const AssistantWriteResult(ok: false, message: '未找到对应系统提示词预设');
    }
    await db.deleteSystemPromptPreset(target.id);
    return AssistantWriteResult(ok: true, message: '已删除系统提示词预设「${target.name}」');
  }

  static Future<AssistantWriteResult> _bindCharacterPreset(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final c = await _findCharacter(db, args);
    if (c == null) {
      return const AssistantWriteResult(ok: false, message: '未找到对应角色');
    }
    final all = await db.watchSystemPromptPresets().first;
    final pid = (args['presetId'] ?? '').toString().trim();
    final pname = (args['presetName'] ?? '').toString().trim();
    final preset = pid.isNotEmpty
        ? all.where((p) => p.id == pid).firstOrNull
        : all.where((p) => p.name == pname).firstOrNull;
    if (preset == null) {
      return const AssistantWriteResult(ok: false, message: '未找到对应系统提示词预设');
    }
    final bind = args['bind'] != false;
    if (bind) {
      await db.bindCharacterSystemPrompt(
        c.id,
        preset.id,
        DateTime.now().millisecondsSinceEpoch,
      );
    } else {
      await db.unbindCharacterSystemPrompt(c.id, preset.id);
    }
    return AssistantWriteResult(
      ok: true,
      message: bind
          ? '已为「${c.name}」绑定预设「${preset.name}」'
          : '已为「${c.name}」解绑预设「${preset.name}」',
      affectedCharacterId: c.id,
    );
  }

  static Future<AssistantWriteResult> _updateMemory(
    AppDatabase db,
    Map<String, dynamic> args, {
    void Function(String sessionId)? onInvalidateMemoryJob,
  }) async {
    final c = await _findCharacter(db, args);
    if (c == null) {
      return const AssistantWriteResult(ok: false, message: '未找到对应角色');
    }
    final worldId = (args['worldId'] ?? '').toString().trim();
    final session = await db.getSessionForCharacter(
      c.id,
      worldId.isEmpty ? null : worldId,
    );
    if (session != null) onInvalidateMemoryJob?.call(session.id);

    final now = DateTime.now().millisecondsSinceEpoch;
    await db.transaction(() async {
      final existingMem = await db.getCharacterMemory(c.id, worldId);
      final hasState = args['state'] is Map;
      final hasSummary = args.containsKey('summaryText');
      if (hasState || hasSummary) {
        final mergedState = hasState
            ? <String, dynamic>{
                ..._decodeMap(existingMem?.stateJson),
                for (final e in (args['state'] as Map).entries)
                  e.key.toString(): e.value,
              }
            : null;
        final nextSummary =
            hasSummary ? (args['summaryText'] ?? '').toString().trim() : null;
        await db.upsertCharacterMemory(CharacterMemoriesCompanion.insert(
          characterId: c.id,
          worldId: Value(worldId),
          stateJson: mergedState != null
              ? Value(jsonEncode(mergedState))
              : const Value.absent(),
          summaryText: nextSummary != null
              ? Value(nextSummary)
              : const Value.absent(),
          updatedAt: now,
        ));
        if (nextSummary != null &&
            nextSummary.isEmpty &&
            session != null &&
            (existingMem?.summaryText.trim().isNotEmpty ?? false)) {
          await db.upsertSessionState(SessionStatesCompanion.insert(
            sessionId: session.id,
            summaryIndex: const Value(0),
            updatedAt: now,
          ));
        }
      }

      if (args['relation'] is Map) {
        final existingRel = await db.getCharacterRelation(c.id, worldId);
        final mergedRel = <String, dynamic>{
          ..._decodeMap(existingRel?.relationJson),
          for (final e in (args['relation'] as Map).entries)
            e.key.toString(): e.value,
        };
        await db.upsertCharacterRelation(CharacterRelationsCompanion.insert(
          characterId: c.id,
          worldId: Value(worldId),
          relationJson: Value(jsonEncode(mergedRel)),
          updatedAt: now,
        ));
      }

      if (args['affinity'] is Map) {
        final existingAff = await db.getCharacterAffinity(c.id, worldId);
        final mergedAff = <String, dynamic>{
          ..._decodeMap(existingAff?.affinityJson),
          for (final e in (args['affinity'] as Map).entries)
            e.key.toString(): e.value,
        };
        await db.upsertCharacterAffinity(CharacterAffinitiesCompanion.insert(
          characterId: c.id,
          worldId: Value(worldId),
          affinityJson: Value(jsonEncode(mergedAff)),
          updatedAt: now,
        ));
      }
    });

    return AssistantWriteResult(ok: true, message: '已更新「${c.name}」的记忆');
  }

  static Future<AssistantWriteResult> _updateSettings(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final changed = <String>[];
    if (args.containsKey('user_name')) {
      final name = (args['user_name'] ?? '').toString().trim();
      if (name.isNotEmpty) {
        await db.setSetting('user_name', name);
        changed.add('用户名 → $name');
      }
    }
    if (args.containsKey('vector_recall_enabled')) {
      final enabled = args['vector_recall_enabled'] == true ||
          args['vector_recall_enabled']?.toString() == 'true';
      await db.setSetting('vector_recall_enabled', enabled.toString());
      changed.add('向量召回 → ${enabled ? '开启' : '关闭'}');
    }
    if (args.containsKey('vector_recall_top_k')) {
      final k = int.tryParse(args['vector_recall_top_k'].toString());
      if (k != null && k >= 1 && k <= 20) {
        await db.setSetting('vector_recall_top_k', k.toString());
        changed.add('向量召回条数 → $k');
      }
    }
    if (changed.isEmpty) {
      return const AssistantWriteResult(ok: false, message: '没有可修改的有效设置项');
    }
    return AssistantWriteResult(ok: true, message: '已更新设置：${changed.join('，')}');
  }

  static Future<AssistantWriteResult> _upsertSamplingPreset(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final name = (args['name'] ?? '').toString().trim();
    if (name.isEmpty) {
      return const AssistantWriteResult(ok: false, message: '采样预设名称不能为空');
    }
    double? toDouble(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '');
    int? toInt(dynamic v) =>
        v is num ? v.toInt() : int.tryParse(v?.toString() ?? '');

    final now = DateTime.now().millisecondsSinceEpoch;
    final all = await db.watchPresets().first;
    final existing = all.where((p) => p.name == name).firstOrNull;
    if (existing != null) {
      await db.updatePreset(
        existing.id,
        PresetsCompanion(
          temperature: args.containsKey('temperature')
              ? Value(toDouble(args['temperature']))
              : const Value.absent(),
          topP: args.containsKey('topP')
              ? Value(toDouble(args['topP']))
              : const Value.absent(),
          maxTokens: args.containsKey('maxTokens')
              ? Value(toInt(args['maxTokens']))
              : const Value.absent(),
          presencePenalty: args.containsKey('presencePenalty')
              ? Value(toDouble(args['presencePenalty']))
              : const Value.absent(),
          frequencyPenalty: args.containsKey('frequencyPenalty')
              ? Value(toDouble(args['frequencyPenalty']))
              : const Value.absent(),
          updatedAt: Value(now),
        ),
      );
      return AssistantWriteResult(ok: true, message: '已更新采样预设「$name」');
    }
    await db.insertPreset(PresetsCompanion.insert(
      id: _uuid.v4(),
      name: name,
      temperature: Value(toDouble(args['temperature'])),
      topP: Value(toDouble(args['topP'])),
      maxTokens: Value(toInt(args['maxTokens'])),
      presencePenalty: Value(toDouble(args['presencePenalty'])),
      frequencyPenalty: Value(toDouble(args['frequencyPenalty'])),
      createdAt: now,
      updatedAt: now,
    ));
    return AssistantWriteResult(ok: true, message: '已新建采样预设「$name」');
  }

  // --- Lookup & JSON helpers -----------------------------------------------

  static Future<Character?> _findCharacter(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final id = (args['characterId'] ?? args['id'] ?? '').toString().trim();
    if (id.isNotEmpty) return db.getCharacter(id);
    final name = (args['characterName'] ?? args['name'] ?? '').toString().trim();
    if (name.isEmpty) return null;
    final exact = await db.getCharacterByName(name);
    if (exact != null) return exact;
    final all = await db.watchCharacters().first;
    return all.where((c) => c.name == name).firstOrNull;
  }

  static Future<World?> _findWorld(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final id = (args['worldId'] ?? args['id'] ?? '').toString().trim();
    if (id.isNotEmpty) return db.getWorld(id);
    final name = (args['worldName'] ?? args['name'] ?? '').toString().trim();
    if (name.isEmpty) return null;
    final all = await db.watchWorlds().first;
    return all.where((w) => w.name == name).firstOrNull;
  }

  static Future<Worldbook?> _findWorldbook(
    AppDatabase db,
    Map<String, dynamic> args,
  ) async {
    final id = (args['worldbookId'] ?? args['id'] ?? '').toString().trim();
    if (id.isNotEmpty) return db.getWorldbook(id);
    final name =
        (args['worldbookName'] ?? args['name'] ?? '').toString().trim();
    if (name.isEmpty) return null;
    final all = await db.watchWorldbooks().first;
    return all.where((w) => w.name == name).firstOrNull;
  }

  static Map<String, dynamic> _decodeMap(String? raw) {
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    try {
      final d = jsonDecode(raw);
      return d is Map ? Map<String, dynamic>.from(d) : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  static List<String> _decodeStringList(String raw) {
    try {
      final d = jsonDecode(raw);
      return d is List ? d.map((e) => e.toString()).toList() : const [];
    } catch (_) {
      return const [];
    }
  }

  static List<Map<String, dynamic>> _extractEntries(String contentJson) {
    final book = _decodeMap(contentJson);
    final entries = book['entries'];
    if (entries is List) {
      return [
        for (final e in entries)
          if (e is Map) Map<String, dynamic>.from(e),
      ];
    }
    if (entries is Map) {
      return [
        for (final e in entries.values)
          if (e is Map) Map<String, dynamic>.from(e),
      ];
    }
    return <Map<String, dynamic>>[];
  }

  static dynamic _unwrapTextOrRaw(String raw) {
    try {
      final d = jsonDecode(raw);
      if (d is Map && d.length == 1 && d.containsKey('text')) {
        return d['text'];
      }
      return d;
    } catch (_) {
      return raw;
    }
  }

  static String _wrapJsonField(dynamic value) {
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return '{}';
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map || decoded is List) return jsonEncode(decoded);
      } catch (_) {}
      return jsonEncode({'text': trimmed});
    }
    if (value is Map || value is List) return jsonEncode(value);
    return '{}';
  }
}
