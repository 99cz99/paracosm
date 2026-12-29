import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/commands/slash_commands.dart';
import '../../../core/commands/script_variables.dart';
import '../../../core/db/database.dart';
import '../../../core/network/llm/llm_provider.dart';
import '../../../core/network/llm/token_estimator.dart';
import '../../../core/utils/app_exception.dart';
import '../../../core/utils/prompt_template.dart';
import '../../../core/utils/regex_scripts.dart';
import '../../../core/world/world_context.dart';
import '../../chat/data/memory_service.dart';

/// Builds group-chat prompts and extracts character↔character pair relations.
///
/// The provider is injected so the LLM parts are testable with a fake.
class GroupService {
  GroupService(this._db);

  final AppDatabase _db;

  /// Builds the request for the next group turn.
  Future<ChatRequest> buildRequest(
    String groupId, {
    String? forcedSpeakerId,
    int? contextWindowLimit,
  }) async {
    final group = await _db.getGroup(groupId);
    if (group == null) throw AppException('群聊不存在');
    final members = await _db.watchMembersFor(groupId).first;
    final groupMemoryRow = await _db.getGroupMemory(groupId);
    final summaryIndex = groupMemoryRow?.summaryIndex ?? 0;
    final allMessages = await _db.getGroupMessages(groupId);
    final latestUserIndex = allMessages.lastIndexWhere(
      (m) => m.visibleToAi && m.role == 'user',
    );
    final latestUserId = latestUserIndex < 0
        ? null
        : allMessages[latestUserIndex].id;
    final history = allMessages
        .where(
          (m) =>
              m.visibleToAi &&
              (m.orderIndex >= summaryIndex || m.id == latestUserId),
        )
        .toList();
    final pairs = await _db.getPairRelations(groupId);

    final worldIds = await _db.getGroupWorldIds(groupId);
    if (worldIds.isEmpty && (group.worldId?.isNotEmpty ?? false)) {
      worldIds.add(group.worldId!);
    }
    final worldCtx = await WorldContextBuilder(_db).build(
      worldIds: worldIds,
      worldbookIds: (await _db.getGroupWorldbookIds(groupId)).toSet(),
    );
    final textMessages = <String>[
      for (final m in history)
        if (m.type == null || m.type == 'text') m.content,
    ];
    final recentContext = textMessages.length <= MemoryService.worldbookScanMessages
        ? textMessages.join('\n')
        : textMessages
            .sublist(textMessages.length - MemoryService.worldbookScanMessages)
            .join('\n');

    // Inject the group's own memory (state + summary), independent of
    // single-chat memory.
    final groupMemory = _groupMemorySection(groupMemoryRow);

    final forcedName = forcedSpeakerId == null
        ? null
        : _nameOf(members, forcedSpeakerId);
    final userName = await _db.getSetting('user_name') ?? '我';
    final primaryWorldId = group.worldId ?? '';
    final adaptations = <String, String>{};
    final seenPresetIds = <String>{};
    final presetTexts = <String>[];
    for (final m in members) {
      final ad = await _db.getAdaptation(m.character.id, primaryWorldId);
      final text = _adaptationPersona(ad);
      if (text.isNotEmpty) adaptations[m.character.id] = text;
      final presets = await _db.getSystemPromptPresetsForCharacter(m.character.id);
      for (final p in presets) {
        if (!seenPresetIds.add(p.id)) continue;
        final content = p.content.trim();
        if (content.isNotEmpty) {
          presetTexts.add(applyPlaceholders(content, m.character.name, userName));
        }
      }
    }

    final memberWorldbookEntries = <String>{
      for (final m in members)
        ...WorldbookMatcher.triggered(
          m.character.worldbookJson,
          recentContext,
          depth: allMessages.length,
          recentMessages: textMessages,
        ),
      ...worldCtx.matchedEntries(
        recentContext,
        depth: allMessages.length,
        recentMessages: textMessages,
      ),
    }.toList();
    final worldbookSection = memberWorldbookEntries.isEmpty
        ? ''
        : '【世界书】\n${memberWorldbookEntries.join('\n\n')}';

    final rawBasePrompt = _buildSystemPrompt(
      members,
      adaptations,
      presetTexts,
      worldCtx.buildWorldSection(),
      applyPlaceholders(worldbookSection, forcedName ?? '', userName),
      pairs,
      groupMemory,
      userName,
    );
    final speakerInstruction = _speakerInstruction(forcedName);
    final variables = ScriptVariables(_db, 'group:$groupId');
    final basePrompt = await variables
        .expandReads(expandStVariables(rawBasePrompt));

    final messages = <ChatMessage>[];
    for (final (index, m) in history.indexed) {
      if (m.role == 'user') {
        messages.add(ChatMessage(role: 'user', content: await variables.expandReads(m.content)));
        continue;
      }
      final name = _nameOf(members, m.speakerCharacterId);
      final speaker = members.where((member) => member.character.id == m.speakerCharacterId).firstOrNull;
      var content = m.content;
      if (speaker != null) {
        try {
          final core = jsonDecode(speaker.character.corePersonaJson);
          final rawScripts = core is Map ? core['regex_scripts'] : null;
          final scripts = rawScripts is List ? [
            for (final script in rawScripts)
              if (script is Map) Map<String, dynamic>.from(script),
          ] : <Map<String, dynamic>>[];
          content = applyPromptRegexScripts(
            scripts,
            content,
            role: 'assistant',
            depth: history.length - index - 1,
            charName: speaker.character.name,
            userName: userName,
          );
        } on FormatException { /* malformed legacy core: retain message */ }
      }
      messages.add(ChatMessage(role: 'assistant', content: '$name：${await variables.expandReads(content)}'));
    }

    final maxTokens = group.maxTokens ?? 4096;
    final limit = contextWindowLimit != null && contextWindowLimit > 0
        ? contextWindowLimit
        : 32000;
    int messageCost(ChatMessage message) => estimateTokens(message.content) + 4;
    final latestUser = messages.lastIndexWhere((m) => m.role == 'user');
    var start = latestUser >= 0
        ? latestUser
        : (messages.isEmpty ? 0 : messages.length - 1);
    var remaining =
        limit -
        maxTokens -
        estimateTokens('$basePrompt\n\n$speakerInstruction') -
        4;
    for (final message in messages.skip(start)) {
      remaining -= messageCost(message);
    }
    if (maxTokens <= 0 || remaining < 0) {
      throw AppException('群聊设定和最近一轮消息超出可用上下文，请调整模型上下文窗口或最大回复 token。');
    }

    final promptSections = [basePrompt];
    if (group.memoryEnabled) {
      for (final member in members) {
        final block = await _memberMemory(
          member.character,
          group.worldId ?? '',
          userName,
        );
        if (block == null) continue;
        final cost = estimateTokens('\n\n$block');
        if (cost > remaining) continue;
        promptSections.add(block);
        remaining -= cost;
      }
    }
    while (start > 0) {
      final cost = messageCost(messages[start - 1]);
      if (cost > remaining) break;
      remaining -= cost;
      start--;
    }
    while (start < latestUser && messages[start].role != 'user') {
      start++;
    }

    return ChatRequest(
      messages: messages.sublist(start),
      systemPrompt: [...promptSections, speakerInstruction].join('\n\n'),
      temperature: group.temperature ?? 1.2,
      topP: group.topP ?? 1.0,
      maxTokens: maxTokens,
      presencePenalty: group.presencePenalty,
      frequencyPenalty: group.frequencyPenalty,
    );
  }

  /// Extracts character↔character relations for every pair in the group.
  Future<void> extractPairRelations(
    String groupId,
    LlmProvider provider, {
    bool Function()? isLatest,
  }) async {
    final revision = _db.dataRevision;
    final members = await _db.watchMembersFor(groupId).first;
    if (members.length < 2) return;
    final history = (await _db.getGroupMessages(groupId))
        .where((m) => m.visibleToAi)
        .toList();
    final pairs = _pairs(members);
    final existing = await _db.getPairRelations(groupId);
    final existingMap = <String, String>{
      for (final p in existing) '${p.charA}|${p.charB}': p.relationJson,
    };

    final text = await _complete(
      provider,
      _pairPrompt(members, pairs, existingMap, history),
    );
    final parsed = _parsePairObject(text);
    if (parsed == null) return;

    final nameCounts = <String, int>{};
    for (final member in members) {
      nameCounts.update(
        member.character.name,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    await _db.transaction(() async {
      final live = await _db.getMembers(groupId);
      if (revision != _db.dataRevision || isLatest?.call() == false) return;
      final currentIds = live.map((member) => member.characterId).toSet();
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final (charA, charB) in pairs) {
        if (!currentIds.contains(charA) || !currentIds.contains(charB)) {
          continue;
        }
        final aName = _nameOf(members, charA);
        final bName = _nameOf(members, charB);
        final uniqueNames = nameCounts[aName] == 1 && nameCounts[bName] == 1;
        final raw =
            parsed['$charA|$charB'] ??
            parsed['$charB|$charA'] ??
            (uniqueNames
                ? parsed['$aName|$bName'] ?? parsed['$bName|$aName']
                : null);
        if (raw is! Map) continue;
        await _db.upsertPairRelation(
          PairRelationsCompanion.insert(
            id: const Uuid().v4(),
            groupId: groupId,
            charA: charA,
            charB: charB,
            relationJson: Value(jsonEncode(raw)),
            updatedAt: now,
          ),
        );
      }
    });
  }

  // --- prompt ------------------------------------------------------------

  String _buildSystemPrompt(
    List<GroupMemberWithCharacter> members,
    Map<String, String> adaptations,
    List<String> presetTexts,
    String worldSection,
    String worldbookSection,
    List<PairRelation> pairs,
    String? groupMemory,
    String userName,
  ) {
    final parts = <String>[];
    if (presetTexts.isNotEmpty) parts.addAll(presetTexts);
    if (worldSection.isNotEmpty) parts.add(worldSection);
    for (final m in members) {
      final ad = adaptations[m.character.id];
      final base = _persona(m.character, userName);
      final extra = ad == null || ad.isEmpty
          ? ''
          : '\n世界适配：${applyPlaceholders(ad, m.character.name, userName)}';
      parts.add('【${m.character.name}】\n$base$extra');
    }
    if (worldbookSection.isNotEmpty) parts.add(worldbookSection);
    if (groupMemory != null && groupMemory.isNotEmpty) {
      parts.add(groupMemory);
    }
    if (pairs.isNotEmpty) {
      final rel = pairs
          .map(
            (p) =>
                '${_nameOf(members, p.charA)}-${_nameOf(members, p.charB)}：${p.relationJson}',
          )
          .join('\n');
      parts.add('【角色间关系】\n$rel');
    }
    return parts.join('\n\n');
  }

  String _adaptationPersona(CharacterAdaptation? adaptation) {
    if (adaptation == null || adaptation.adaptationJson.isEmpty) return '';
    try {
      final map = jsonDecode(adaptation.adaptationJson);
      return map is Map ? (map['persona'] ?? '').toString().trim() : '';
    } catch (_) {
      return '';
    }
  }

  String _speakerInstruction(String? forcedName) => forcedName == null
      ? '根据对话，让一个或多个合适的角色依次发言。每个角色单独一行，格式「角色名：内容」，内容里不要换行。不要重复同一个角色。'
      : '现在轮到 $forcedName 发言。只输出 $forcedName 说的话（不要名字前缀）。';

  Future<String?> _memberMemory(
    Character character,
    String worldId,
    String userName,
  ) async {
    final memory = await _db.getCharacterMemory(character.id, worldId);
    final state = formatStateForPrompt(memory?.stateJson ?? '');
    final summary = memory?.summaryText.trim() ?? '';
    final relation = await loadCharacterRelationText(_db, character, worldId);
    final lines = [
      if (state.isNotEmpty) '当前状态：\n$state',
      if (summary.isNotEmpty) '单聊摘要：$summary',
      if (relation.isNotEmpty) '与用户的关系与成长：\n$relation',
    ];
    if (lines.isEmpty) return null;
    return applyPlaceholders(
      '【${character.name}的角色记忆】\n${lines.join('\n')}',
      character.name,
      userName,
    );
  }

  String _pairPrompt(
    List<GroupMemberWithCharacter> members,
    List<(String, String)> pairs,
    Map<String, String> existing,
    List<GroupMessage> history,
  ) {
    final names = members
        .map((member) => '${member.character.name}（${member.character.id}）')
        .join('、');
    final pairIds = pairs.map((p) => '${p.$1}|${p.$2}').join('、');
    final existingJson = existing.isEmpty ? '{}' : jsonEncode(existing);
    const maxRecent = 20;
    final recent = history.length <= maxRecent
        ? history
        : history.sublist(history.length - maxRecent);
    final transcript = recent
        .map(
          (m) => m.role == 'user'
              ? '用户：${m.content}'
              : '${_nameOf(members, m.speakerCharacterId)}'
                    '（${m.speakerCharacterId ?? ''}）：${m.content}',
        )
        .join('\n');
    return '群成员：$names\n角色对 ID：$pairIds\n\n'
        '当前角色间关系：\n$existingJson\n\n最近对话：\n$transcript\n\n'
        '请更新每对角色间的关系（relation 描述、affinity 0-100、notes 简述），只输出 JSON：\n'
        '{"角色A的ID|角色B的ID":{"relation":"...","affinity":0,"notes":""}, ...}';
  }

  // --- helpers -----------------------------------------------------------

  String _persona(Character c, String userName) {
    try {
      final core = jsonDecode(c.corePersonaJson) as Map<String, dynamic>;
      final virtualAge = c.virtualAge?.trim() ?? '';
      final realAge = c.realAge?.trim() ?? '';
      final parts = <String>[
        (core['description'] ?? '').toString(),
        (core['personality'] ?? '').toString(),
        if (virtualAge.isNotEmpty) '对外年龄：$virtualAge',
        if (realAge.isNotEmpty)
          '实际年龄：$realAge（幕后设定，仅用于判断已成年；被问及时不按此回答）',
      ].where((s) => s.isNotEmpty).toList();
      return applyPlaceholders(parts.join('\n'), c.name, userName);
    } catch (_) {
      return '';
    }
  }

  /// The group's own memory block (state + summary), or null when empty.
  String? _groupMemorySection(GroupMemory? memory) {
    if (memory == null) return null;
    final parts = <String>[];
    if (memory.summaryText.isNotEmpty) parts.add('历史摘要：${memory.summaryText}');
    if (memory.stateJson.isNotEmpty && memory.stateJson != '{}') {
      final formatted = formatStateForPrompt(memory.stateJson);
      if (formatted.isNotEmpty) parts.add('当前状态：\n$formatted');
    }
    if (parts.isEmpty) return null;
    return '【群聊记忆】\n${parts.join('\n')}';
  }

  String _nameOf(List<GroupMemberWithCharacter> members, String? characterId) {
    if (characterId == null) return '角色';
    for (final m in members) {
      if (m.member.characterId == characterId) return m.character.name;
    }
    return '角色';
  }

  List<(String, String)> _pairs(List<GroupMemberWithCharacter> members) {
    final ids = members.map((m) => m.member.characterId).toList()..sort();
    final pairs = <(String, String)>[];
    for (var i = 0; i < ids.length; i++) {
      for (var j = i + 1; j < ids.length; j++) {
        pairs.add((ids[i], ids[j]));
      }
    }
    return pairs;
  }

  Future<String> _complete(LlmProvider provider, String prompt) async {
    final buffer = StringBuffer();
    await for (final chunk in provider.streamChat(
      ChatRequest(
        messages: [ChatMessage(role: 'user', content: prompt)],
        systemPrompt: '你是结构化信息提取器。只输出 JSON，不要解释、不要代码块。',
        maxTokens: 16384,
        temperature: 0.2,
      ),
    )) {
      if (chunk.textDelta != null) buffer.write(chunk.textDelta);
    }
    return buffer.toString();
  }

  Map<String, dynamic>? _parsePairObject(String text) {
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      final decoded = jsonDecode(text.substring(start, end + 1));
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }
}
