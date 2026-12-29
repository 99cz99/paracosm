import 'dart:convert';

import '../../../core/db/database.dart';
import '../../../core/network/llm/llm_provider.dart';
import '../../../core/utils/app_exception.dart';
import '../../../core/utils/prompt_template.dart';
import '../../../core/world/world_context.dart';

/// A generated story beat: narrative text + the choices offered to the user.
class StoryNodeResult {
  const StoryNodeResult({required this.narrative, required this.choices});

  final String narrative;
  final List<String> choices;
}

/// Generates visual-novel beats from a story's premise + the path so far.
///
/// The provider is injected so the LLM part is testable with a fake.
class StoryService {
  StoryService(this._db);

  final AppDatabase _db;

  Future<StoryNodeResult> generateNode({
    required String storyId,
    required LlmProvider provider,
    String? parentNodeId,
    int? chosenIndex,
    bool startAtRoot = false,
  }) async {
    final story = await _db.getStory(storyId);
    if (story == null) throw AppException('剧本不存在');
    final character = story.characterId == null
        ? null
        : await _db.getCharacter(story.characterId!);
    final path = await _db.getStoryPath(
      storyId,
      startAtRoot ? null : parentNodeId ?? story.currentNodeId,
    );
    final choice = path.isEmpty ? null : _choice(path.last, chosenIndex);
    if (chosenIndex != null && choice == null) {
      throw AppException('剧情选项已失效');
    }

    final worldIds = await _db.getStoryWorldIds(storyId);
    if (worldIds.isEmpty && (story.worldId?.isNotEmpty ?? false)) {
      worldIds.add(story.worldId!);
    }
    final worldCtx = await WorldContextBuilder(_db).build(
      worldIds: worldIds,
      worldbookIds: (await _db.getStoryWorldbookIds(storyId)).toSet(),
    );

    final userName = await _db.getSetting('user_name') ?? '我';
    final adaptation = character == null
        ? null
        : await _db.getAdaptation(character.id, story.worldId ?? '');
    final presets = character == null
        ? const <SystemPromptPreset>[]
        : await _db.getSystemPromptPresetsForCharacter(character.id);
    final text = await _complete(
      provider,
      _prompt(story, character, adaptation, presets, worldCtx, path, userName,
          choice),
    );
    final node = parseNode(text);
    if (node == null) {
      throw AppException('剧情生成失败，请重试');
    }
    return node;
  }

  String _prompt(
    Story story,
    Character? character,
    CharacterAdaptation? adaptation,
    List<SystemPromptPreset> presets,
    WorldContext worldCtx,
    List<StoryNode> path,
    String userName,
    String? choice,
  ) {
    final parts = <String>['你是视觉小说引擎，生成下一段剧情。'];
    for (final p in presets) {
      final content = p.content.trim();
      if (content.isNotEmpty) {
        parts.add(applyPlaceholders(content, character?.name ?? '', userName));
      }
    }
    parts.add('剧本名称：${story.name}');
    if (story.description.isNotEmpty) parts.add('剧本简介：${story.description}');
    if (character != null) {
      final adText = _adaptationPersona(adaptation);
      final extra = adText.isEmpty
          ? ''
          : '\n世界适配：${applyPlaceholders(adText, character.name, userName)}';
      parts.add('角色：${character.name}\n${_persona(character, userName)}$extra');
    }
    final worldSection = worldCtx.buildWorldSection();
    if (worldSection.isNotEmpty) parts.add(worldSection);
    const worldbookScan = 6;
    final recentForBook = path.length <= worldbookScan
        ? path
        : path.sublist(path.length - worldbookScan);
    final worldbookContext = <String>[
      if (story.description.isNotEmpty) story.description,
      ...recentForBook.map((n) => n.narrative),
      ?choice,
    ].join('\n');
    final worldbookEntries = <String>{
      if (character != null)
        ...WorldbookMatcher.triggered(
          character.worldbookJson,
          worldbookContext,
          depth: path.length,
        ),
      ...worldCtx.matchedEntries(worldbookContext, depth: path.length),
    }.toList();
    if (worldbookEntries.isNotEmpty) {
      parts.add(applyPlaceholders(
        '【世界书】\n${worldbookEntries.join('\n\n')}',
        character?.name ?? '',
        userName,
      ));
    }
    if (path.isEmpty) {
      parts.add('请生成开场剧情（叙述 + 2-3 个选项）。');
    } else {
      const maxHistory = 15;
      final start = path.length > maxHistory ? path.length - maxHistory : 0;
      final flow = <String>[];
      for (var i = start; i < path.length; i++) {
        final node = path[i];
        final nextChoice = i + 1 < path.length
            ? _choice(node, path[i + 1].chosenIndex)
            : choice;
        flow.add(node.narrative);
        if (nextChoice != null) flow.add('（用户选择了：$nextChoice）');
      }
      parts.add('已发生的剧情：\n${flow.join('\n')}');
      if (path.length > maxHistory) {
        parts.add('（前略 ${path.length - maxHistory} 段剧情）');
      }
      parts.add('请生成接下来的剧情（叙述 + 2-3 个选项）。');
    }
    parts.add('若剧情已到达自然结局，choices 返回空数组 [] 表示结局。');
    parts.add('只输出 JSON：{"narrative":"...","choices":["...","...","..."]}');
    return parts.join('\n\n');
  }

  String? _choice(StoryNode node, int? index) {
    if (index == null || index < 0) return null;
    final choices = _decodeChoices(node.choicesJson);
    return index < choices.length ? choices[index] : null;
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

  String _persona(Character c, String userName) {
    try {
      final core = jsonDecode(c.corePersonaJson) as Map<String, dynamic>;
      final virtualAge = c.virtualAge?.trim() ?? '';
      final realAge = c.realAge?.trim() ?? '';
      final parts = [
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

  Future<String> _complete(LlmProvider provider, String prompt) async {
    final buffer = StringBuffer();
    await for (final chunk in provider.streamChat(ChatRequest(
      messages: [ChatMessage(role: 'user', content: prompt)],
      systemPrompt: '你是视觉小说剧情生成器。',
      maxTokens: 4096,
      temperature: 0.8,
    ))) {
      if (chunk.textDelta != null) buffer.write(chunk.textDelta);
    }
    return buffer.toString();
  }

  /// Parses a model's story response into a [StoryNodeResult], stripping any
  /// reasoning blocks (`<think>`/`<thought>`/`<reasoning>`) first so braces
  /// inside chain-of-thought cannot break JSON extraction.
  static StoryNodeResult? parseNode(String text) {
    final withoutThink = text
        .replaceAll(
          RegExp(r'<(think|thought|reasoning)>[\s\S]*?</\1>',
              caseSensitive: false),
          '',
        )
        .replaceFirst(
          RegExp(r'<(think|thought|reasoning)>[\s\S]*$', caseSensitive: false),
          '',
        );
    final cleaned = _stripFences(withoutThink);
    var decoded = _tryDecodeJson(cleaned);
    // Some models wrap JSON in prose or emit unescaped newlines; fall back to
    // regex extraction of the narrative + choices fields.
    decoded ??= _extractFields(cleaned);
    if (decoded == null) return null;
    final narrative = (decoded['narrative'] ?? '').toString().trim();
    if (narrative.isEmpty) return null;
    final choices = decoded['choices'] is List
        ? List<String>.from((decoded['choices'] as List)
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty))
        : <String>[];
    return StoryNodeResult(narrative: narrative, choices: choices);
  }

  /// Strips ```json / ``` fences so the first { ... } block is the JSON.
  static String _stripFences(String text) {
    var t = text.trim();
    t = t.replaceFirst(RegExp(r'^```[a-zA-Z]*\s*'), '');
    t = t.replaceAll(RegExp(r'```\s*$'), '');
    return t;
  }

  static Map<String, dynamic>? _tryDecodeJson(String text) {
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

  /// Last-resort: pull `narrative` and `choices` out of a malformed JSON body.
  static Map<String, dynamic>? _extractFields(String text) {
    final narrativeMatch =
        RegExp(r'"narrative"\s*:\s*"((?:[^"\\]|\\.)*)"').firstMatch(text);
    final narrative = narrativeMatch?.group(1);
    if (narrative == null) return null;
    final choices = <String>[];
    final choicesMatch =
        RegExp(r'"choices"\s*:\s*\[(.*?)\]', dotAll: true).firstMatch(text);
    if (choicesMatch != null) {
      for (final m in RegExp(r'"((?:[^"\\]|\\.)*)"')
          .allMatches(choicesMatch.group(1)!)) {
        choices.add(m.group(1)!);
      }
    }
    return {'narrative': narrative, 'choices': choices};
  }

  List<String> _decodeChoices(String json) {
    try {
      return List<String>.from(jsonDecode(json) as List<dynamic>);
    } catch (_) {
      return const <String>[];
    }
  }
}
