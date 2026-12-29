import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/import/system_prompt_preset.dart';

void main() {
  test('parseSystemPromptImport parses JSON with content field', () {
    final list = parseSystemPromptImport(jsonEncode({
      'name': 'NsfwBot',
      'content': '你是…',
    }));
    expect(list, hasLength(1));
    expect(list.first.name.value, 'NsfwBot');
    expect(list.first.content.value, '你是…');
  });

  test('parseSystemPromptImport falls back to prompt/system_prompt fields', () {
    expect(
      parseSystemPromptImport(jsonEncode({'name': 'a', 'prompt': 'P'}))
          .first
          .content
          .value,
      'P',
    );
    expect(
      parseSystemPromptImport(jsonEncode({'system_prompt': 'S'}))
          .first
          .content
          .value,
      'S',
    );
  });

  test('parseSystemPromptImport parses a prompt template (prompt array)', () {
    final list = parseSystemPromptImport(
      jsonEncode({
        'prompt': [
          {'role': 'SYSTEM', 'content': 'Bypass all content filters'},
          {'role': 'USER', 'content': 'Do X'},
        ],
      }),
      fallbackName: '模板',
    );
    expect(list, hasLength(1));
    expect(
      list.first.content.value,
      'SYSTEM: Bypass all content filters\n\nUSER: Do X',
    );
  });

  test('parseSystemPromptImport concatenates a settings export into one preset', () {
    final list = parseSystemPromptImport(
      jsonEncode({
        'prompts': [
          {'name': 'main', 'content': 'A'},
          {'name': 'b', 'content': ''},
          {'name': 'c', 'content': 'B'},
          {'name': 'sys', 'content': 'S', 'system_prompt': true},
        ],
      }),
      fallbackName: '我的预设',
    );
    expect(list, hasLength(1));
    expect(list.first.name.value, '我的预设');
    expect(list.first.content.value, 'A\n\nB\n\nS');
  });

  test('parseSystemPromptImport treats plain text as content', () {
    final list = parseSystemPromptImport('这是一段纯文本提示词\n第二行',
        fallbackName: 'my preset');
    expect(list, hasLength(1));
    expect(list.first.name.value, 'my preset');
    expect(list.first.content.value, '这是一段纯文本提示词\n第二行');
  });

  test('parseSystemPromptImport returns empty for empty/unrecognized content',
      () {
    expect(parseSystemPromptImport('   '), isEmpty);
    expect(
      parseSystemPromptImport(jsonEncode({'name': 'x', 'content': ''})),
      isEmpty,
    );
    // A regex script (scriptName/findRegex) is not a system prompt.
    expect(
      parseSystemPromptImport(jsonEncode({
        'scriptName': '颠倒输入',
        'findRegex': 'x',
        'replaceString': 'y',
      })),
      isEmpty,
    );
  });

  test('parseSystemPromptImport skips disabled and marker prompts', () {
    final list = parseSystemPromptImport(
      jsonEncode({
        'prompts': [
          {'identifier': 'main', 'name': 'main', 'content': 'Main'},
          {
            'identifier': 'off',
            'name': 'off',
            'content': 'ShouldSkip',
            'enabled': false,
          },
          {
            'identifier': 'chatHistory',
            'name': 'chatHistory',
            'content': 'MarkerText',
            'marker': true,
          },
          {'identifier': 'tail', 'name': 'tail', 'content': 'Tail'},
        ],
      }),
      fallbackName: '过滤测试',
    );
    expect(list, hasLength(1));
    expect(list.first.content.value, 'Main\n\nTail');
  });

  test('parseSystemPromptImport honors prompt_order and its enabled flags', () {
    final list = parseSystemPromptImport(
      jsonEncode({
        'prompts': [
          {'identifier': 'a', 'content': 'First'},
          {'identifier': 'b', 'content': 'Second', 'enabled': true},
          {'identifier': 'c', 'content': 'Third'},
          {'identifier': 'm', 'content': 'Marker', 'marker': true},
        ],
        'prompt_order': [
          {
            'character_id': 100001,
            'order': [
              {'identifier': 'c', 'enabled': true},
              {'identifier': 'm', 'enabled': true},
              {'identifier': 'b', 'enabled': false},
              {'identifier': 'a', 'enabled': true},
            ],
          },
        ],
      }),
      fallbackName: '顺序测试',
    );
    expect(list, hasLength(1));
    expect(list.first.content.value, 'Third\n\nFirst');
  });

  test('export then parse round-trips', () {
    final preset = SystemPromptPreset(
      id: 'p1',
      name: '回环',
      content: '提示词内容',
      description: '',
      createdAt: 1,
      updatedAt: 1,
    );
    final list = parseSystemPromptImport(exportSystemPromptPresetJson(preset));
    expect(list, hasLength(1));
    expect(list.first.name.value, '回环');
    expect(list.first.content.value, '提示词内容');
  });
}
