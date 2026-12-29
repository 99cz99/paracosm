import 'dart:convert';

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/database.dart';
import '../../../core/providers/db_providers.dart';
import '../../../core/utils/dialogs.dart';
import '../data/memory_service.dart';
import 'chat_controller.dart';
import 'chat_providers.dart';

/// Shows an interactive modal sheet to inspect and edit the current session's
/// world-scoped character memory (structured state, rolling summary, and
/// relation or skill affinity).
Future<void> showMemoryEditorSheet(
  BuildContext context,
  WidgetRef ref, {
  required String sessionId,
}) async {
  final db = ref.read(dbProvider);
  final chatController = ref.read(chatControllerProvider.notifier);
  final session = await db.getSession(sessionId);
  if (session == null || !context.mounted) return;
  final character = await db.getCharacter(session.characterId);
  if (character == null || !context.mounted) return;
  final worldId = session.worldId ?? '';
  final memory = await db.getCharacterMemory(character.id, worldId);
  final relation = await db.getCharacterRelation(character.id, worldId);
  final hasSkill = MemoryService.hasSkillGrowth(character);
  final affinity =
      hasSkill ? await db.getCharacterAffinity(character.id, worldId) : null;
  if (!context.mounted) return;

  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => _MemoryEditorSheet(
      db: db,
      session: session,
      character: character,
      worldId: worldId,
      memory: memory,
      relation: relation,
      affinity: affinity,
      hasSkillGrowth: hasSkill,
      onBeforeSave: () => chatController.invalidateMemoryJob(sessionId),
    ),
  );
  if (saved == true) {
    ref.invalidate(tokenUsageProvider(sessionId));
  }
}

class _MemoryEditorSheet extends StatefulWidget {
  const _MemoryEditorSheet({
    required this.db,
    required this.session,
    required this.character,
    required this.worldId,
    required this.memory,
    required this.relation,
    required this.affinity,
    required this.hasSkillGrowth,
    required this.onBeforeSave,
  });

  final AppDatabase db;
  final Session session;
  final Character character;
  final String worldId;
  final CharacterMemory? memory;
  final CharacterRelation? relation;
  final CharacterAffinity? affinity;
  final bool hasSkillGrowth;
  final VoidCallback onBeforeSave;

  @override
  State<_MemoryEditorSheet> createState() => _MemoryEditorSheetState();
}

class _MemoryEditorSheetState extends State<_MemoryEditorSheet> {
  late final Map<String, dynamic> _stateMap;
  late final Map<String, dynamic> _relationMap;
  late final TextEditingController _time;
  late final TextEditingController _place;
  late final TextEditingController _scene;
  late final TextEditingController _environment;
  late final TextEditingController _outfit;
  late final TextEditingController _body;
  late final TextEditingController _nearbyItems;
  late final TextEditingController _npcs;
  late final TextEditingController _facts;
  late final TextEditingController _summary;
  late final TextEditingController _relStage;
  late final TextEditingController _relTrust;
  late final TextEditingController _relAffection;
  late final TextEditingController _relIntimacy;
  late final TextEditingController _relNotes;
  late final TextEditingController _affinityJson;
  bool _saving = false;

  Map<String, dynamic> _decodeMap(String? raw) {
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  String _str(Map<String, dynamic> map, String key) =>
      map[key]?.toString() ?? '';

  @override
  void initState() {
    super.initState();
    _stateMap = _decodeMap(widget.memory?.stateJson);
    _relationMap = _decodeMap(widget.relation?.relationJson);

    _time = TextEditingController(text: _str(_stateMap, 'time'));
    _place = TextEditingController(text: _str(_stateMap, 'place'));
    _scene = TextEditingController(text: _str(_stateMap, 'scene'));
    _environment = TextEditingController(text: _str(_stateMap, 'environment'));
    _outfit = TextEditingController(text: _str(_stateMap, 'char_outfit'));
    _body = TextEditingController(text: _str(_stateMap, 'char_body'));
    final rawItems = _stateMap['nearby_items'] ?? _stateMap['items'];
    final itemsText = rawItems is List
        ? rawItems.map((e) => e.toString()).where((s) => s.isNotEmpty).join('\n')
        : '';
    _nearbyItems = TextEditingController(text: itemsText);
    final rawNpcs = _stateMap['npcs'];
    final npcsLines = <String>[];
    if (rawNpcs is Map) {
      rawNpcs.forEach((k, v) {
        final key = k.toString().trim();
        final val = v?.toString().trim() ?? '';
        if (key.isNotEmpty) {
          npcsLines.add(val.isEmpty ? key : '$key：$val');
        }
      });
    } else if (rawNpcs is List) {
      for (final e in rawNpcs) {
        final s = e.toString().trim();
        if (s.isNotEmpty) npcsLines.add(s);
      }
    }
    _npcs = TextEditingController(text: npcsLines.join('\n'));
    final rawFacts = _stateMap['facts'];
    final factsText = rawFacts is List
        ? rawFacts.map((e) => e.toString()).where((s) => s.isNotEmpty).join('\n')
        : '';
    _facts = TextEditingController(text: factsText);

    _summary = TextEditingController(text: widget.memory?.summaryText ?? '');

    _relStage = TextEditingController(text: _str(_relationMap, 'stage'));
    _relTrust = TextEditingController(text: _str(_relationMap, 'trust'));
    _relAffection = TextEditingController(text: _str(_relationMap, 'affection'));
    _relIntimacy = TextEditingController(text: _str(_relationMap, 'intimacy'));
    _relNotes = TextEditingController(
      text: _str(_relationMap, 'notes').isNotEmpty
          ? _str(_relationMap, 'notes')
          : _str(_relationMap, 'summary'),
    );

    final rawAffinity = widget.affinity?.affinityJson ?? '{}';
    String prettyAffinity = rawAffinity;
    try {
      prettyAffinity =
          const JsonEncoder.withIndent('  ').convert(jsonDecode(rawAffinity));
    } catch (_) {}
    _affinityJson = TextEditingController(text: prettyAffinity);
  }

  @override
  void dispose() {
    _time.dispose();
    _place.dispose();
    _scene.dispose();
    _environment.dispose();
    _outfit.dispose();
    _body.dispose();
    _nearbyItems.dispose();
    _npcs.dispose();
    _facts.dispose();
    _summary.dispose();
    _relStage.dispose();
    _relTrust.dispose();
    _relAffection.dispose();
    _relIntimacy.dispose();
    _relNotes.dispose();
    _affinityJson.dispose();
    super.dispose();
  }

  void _setOrRemove(Map<String, dynamic> map, String key, String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      map.remove(key);
    } else {
      map[key] = trimmed;
    }
  }

  void _setNumberOrRemove(Map<String, dynamic> map, String key, String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      map.remove(key);
      return;
    }
    final parsed = int.tryParse(trimmed);
    map[key] = parsed ?? trimmed;
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final nextState = Map<String, dynamic>.from(_stateMap);
      _setOrRemove(nextState, 'time', _time.text);
      _setOrRemove(nextState, 'place', _place.text);
      _setOrRemove(nextState, 'scene', _scene.text);
      _setOrRemove(nextState, 'environment', _environment.text);
      _setOrRemove(nextState, 'char_outfit', _outfit.text);
      _setOrRemove(nextState, 'char_body', _body.text);
      final itemLines = _nearbyItems.text
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (itemLines.isEmpty) {
        nextState.remove('nearby_items');
        nextState.remove('items');
      } else {
        nextState['nearby_items'] = itemLines;
        nextState.remove('items');
      }
      final npcMap = <String, String>{};
      for (final rawLine in _npcs.text.split('\n')) {
        final line = rawLine.trim();
        if (line.isEmpty) continue;
        final zhColon = line.indexOf('：');
        final sep = zhColon >= 0 ? zhColon : line.indexOf(':');
        if (sep > 0) {
          final k = line.substring(0, sep).trim();
          final v = line.substring(sep + 1).trim();
          if (k.isNotEmpty) npcMap[k] = v;
        } else {
          npcMap[line] = '';
        }
      }
      if (npcMap.isEmpty) {
        nextState.remove('npcs');
      } else {
        nextState['npcs'] = npcMap;
      }
      final factLines = _facts.text
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (factLines.isEmpty) {
        nextState.remove('facts');
      } else {
        nextState['facts'] = factLines;
      }

      String? validatedAffinity;
      if (widget.hasSkillGrowth) {
        try {
          final decoded = jsonDecode(_affinityJson.text.trim().isEmpty
              ? '{}'
              : _affinityJson.text.trim());
          if (decoded is! Map) {
            throw const FormatException('成长数据必须是 JSON 对象');
          }
          validatedAffinity = jsonEncode(decoded);
        } catch (e) {
          if (mounted) {
            await showErrorDialog(context, '成长数据 JSON 格式无效：$e');
          }
          return;
        }
      }

      final nextRelation = Map<String, dynamic>.from(_relationMap);
      _setOrRemove(nextRelation, 'stage', _relStage.text);
      _setNumberOrRemove(nextRelation, 'trust', _relTrust.text);
      _setNumberOrRemove(nextRelation, 'affection', _relAffection.text);
      _setNumberOrRemove(nextRelation, 'intimacy', _relIntimacy.text);
      _setOrRemove(nextRelation, 'notes', _relNotes.text);
      nextRelation.remove('summary');

      final nextSummary = _summary.text.trim();
      final clearedSummary = nextSummary.isEmpty &&
          (widget.memory?.summaryText.trim().isNotEmpty ?? false);

      // Cancel any in-flight background extraction so it cannot overwrite this
      // manual edit moments later.
      widget.onBeforeSave();

      final now = DateTime.now().millisecondsSinceEpoch;
      await widget.db.transaction(() async {
        await widget.db.upsertCharacterMemory(CharacterMemoriesCompanion.insert(
          characterId: widget.character.id,
          worldId: Value(widget.worldId),
          stateJson: Value(jsonEncode(nextState)),
          summaryText: Value(nextSummary),
          updatedAt: now,
        ));
        if (clearedSummary) {
          await widget.db.upsertSessionState(SessionStatesCompanion.insert(
            sessionId: widget.session.id,
            summaryIndex: const Value(0),
            updatedAt: now,
          ));
        }
        if (widget.hasSkillGrowth && validatedAffinity != null) {
          await widget.db.upsertCharacterAffinity(
            CharacterAffinitiesCompanion.insert(
              characterId: widget.character.id,
              worldId: Value(widget.worldId),
              affinityJson: Value(validatedAffinity),
              updatedAt: now,
            ),
          );
        } else {
          await widget.db.upsertCharacterRelation(
            CharacterRelationsCompanion.insert(
              characterId: widget.character.id,
              worldId: Value(widget.worldId),
              relationJson: Value(jsonEncode(nextRelation)),
              updatedAt: now,
            ),
          );
        }
      });
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) await showErrorDialog(context, '保存记忆失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.of(context).size.height * 0.85;
    final relTabLabel = widget.hasSkillGrowth ? '成长数值' : '角色关系';
    return SizedBox(
      height: height,
      child: DefaultTabController(
        length: 3,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '记忆管理 · ${widget.character.name}',
                      style: Theme.of(context).textTheme.titleMedium,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: _saving ? null : () => Navigator.of(context).pop(false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: _saving || !widget.session.memoryEnabled ? null : _save,
                    child: const Text('保存'),
                  ),
                ],
              ),
            ),
            if (!widget.session.memoryEnabled)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text('当前会话已关闭记忆（如导入的聊天记录），不会读写角色记忆。'),
              ),
            TabBar(
              tabs: [
                const Tab(text: '当前状态'),
                const Tab(text: '滚动摘要'),
                Tab(text: relTabLabel),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _buildStateTab(),
                  _buildSummaryTab(),
                  _buildRelationTab(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStateTab() => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _field(_time, '时间', hint: '例如：黄昏、次日清晨'),
          _field(_place, '地点', hint: '例如：旧图书馆二楼'),
          _field(_scene, '当前场景 / 事件'),
          _field(_environment, '环境氛围'),
          _field(_outfit, '角色衣着'),
          _field(_body, '角色状态'),
          _field(
            _nearbyItems,
            '周围物品（每行一条）',
            maxLines: 3,
            hint: '当前场景中的重要道具或物品',
          ),
          _field(
            _npcs,
            '在场人物（每行「名字：状态」）',
            maxLines: 3,
            hint: '例如：店长：正在柜台后擦杯子',
          ),
          _field(
            _facts,
            '关键事实（每行一条）',
            maxLines: 5,
            hint: '手动修正或锁定 AI 容易遗忘的设定事实',
          ),
        ],
      );

  Widget _buildSummaryTab() => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: TextField(
                controller: _summary,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                decoration: const InputDecoration(
                  labelText: '滚动摘要',
                  hintText: '早期对话的压缩记忆，会在每轮注入系统提示词',
                  border: OutlineInputBorder(),
                  alignLabelWithHint: true,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => setState(() => _summary.clear()),
                child: const Text('清空摘要'),
              ),
            ),
          ],
        ),
      );

  Widget _buildRelationTab() {
    if (widget.hasSkillGrowth) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          controller: _affinityJson,
          maxLines: null,
          expands: true,
          textAlignVertical: TextAlignVertical.top,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          decoration: const InputDecoration(
            labelText: 'Skill 成长状态（JSON）',
            border: OutlineInputBorder(),
            alignLabelWithHint: true,
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _field(_relStage, '关系阶段', hint: '例如：初识、熟悉、暧昧、信赖'),
        _field(_relAffection, '好感度（0-100）'),
        _field(_relTrust, '信任度（0-100）'),
        _field(_relIntimacy, '亲密度（0-100）'),
        _field(_relNotes, '关系备注', maxLines: 5),
      ],
    );
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    int maxLines = 1,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: controller,
          maxLines: maxLines,
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            border: const OutlineInputBorder(),
            alignLabelWithHint: maxLines > 1,
          ),
        ),
      );
}
