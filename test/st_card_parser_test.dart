import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/import/st_card_parser.dart';
import 'package:paracosm/core/import/character_exporter.dart';

void main() {
  test('wrapped envelope and declared version survive editing', () {
    final imported = StCardParser().parseMap({
      'spec': 'chara_card_v3', 'spec_version': '3.0.7',
      'vendor_envelope': {'revision': 42},
      'data': {'name': 'Before', 'extensions': {'vendor': {'value': null}}},
    });
    final result = jsonDecode(CharacterExporter().exportToJson(
      name: 'After', core: imported.core,
    )) as Map;
    expect(result['spec_version'], '3.0.7');
    expect(result['vendor_envelope'], {'revision': 42});
    expect(result['data']['name'], 'After');
    expect(result['data']['extensions']['vendor'], {'value': null});
  });
  test('preserves flat V1 and wrapped V3 formats with asset declarations', () {
    for (final wrapped in [false, true]) {
      final data = {
        'name': 'Example',
        'assets': [
          {'type': 'icon', 'uri': 'https://example.invalid/image.png', 'name': 'main'},
        ],
      };
      final imported = StCardParser().parseMap(wrapped
          ? {'spec': 'chara_card_v3', 'spec_version': '3.0', 'data': data}
          : data);
      final output = jsonDecode(CharacterExporter().exportToJson(
        name: 'Edited', core: imported.core,
      ));
      final result = wrapped ? output['data'] : output;
      expect(result['name'], 'Edited');
      expect(result['assets'], data['assets']);
      if (wrapped) expect(output['spec'], 'chara_card_v3');
      expect(result.containsKey('_mj_card_format'), isFalse);
    }
  });

  test('unknown card fields survive a core edit and V2 export', () {
    final imported = StCardParser().parseMap({
      'spec': 'chara_card_v3',
      'data': {
        'name': 'Original',
        'custom': {'nested': [1, null, 'value']},
        'extensions': {'vendor': {'enabled': true}},
      },
    });
    final core = Map<String, dynamic>.from(imported.core);
    core['description'] = 'Edited';
    final output = jsonDecode(CharacterExporter().exportToJson(
      name: 'Renamed',
      core: core,
    ))['data'];
    expect(output['name'], 'Renamed');
    expect(output['description'], 'Edited');
    expect(output['custom'], {'nested': [1, null, 'value']});
    expect(output['extensions']['vendor']['enabled'], isTrue);
  });

  test('parses a V2 card into core + adaptation + worldbook', () {
    final card = {
      'spec': 'chara_card_v2',
      'spec_version': '2.0',
      'data': {
        'name': '测试角色',
        'description': '一个测试角色',
        'personality': '温柔',
        'scenario': '校园',
        'first_mes': '你好呀',
        'tags': ['测试', '女性'],
        'character_book': {
          'name': '世界书',
          'entries': [
            {'keys': ['学校'], 'content': '一所普通的学校'},
          ],
        },
      },
    };

    final imported = StCardParser().parse(jsonEncode(card));

    expect(imported.name, '测试角色');
    expect(imported.core['description'], '一个测试角色');
    expect(imported.core['personality'], '温柔');
    // Default adaptation must start empty (no duplicated personality, no
    // stray `worldId` key inside the JSON).
    expect(imported.adaptation['persona'], '');
    expect(imported.adaptation.containsKey('worldId'), isFalse);
    expect(imported.tags, containsAll(['测试', '女性']));
    expect(imported.worldbook, isNotNull);
    expect(imported.worldbook!['entries'], hasLength(1));
  });

  test('parses flat V1 card', () {
    final imported = StCardParser().parse(
      jsonEncode({'name': '旧卡', 'description': 'V1 格式'}),
    );
    expect(imported.name, '旧卡');
    expect(imported.core['description'], 'V1 格式');
  });

  test('rejects a card without a name', () {
    expect(
      () => StCardParser().parse('{"data":{"description":"无名字"}}'),
      throwsA(anything),
    );
  });

  test('preserves promptOnly/disabled regex_scripts and syncs V1 mirrors on export', () {
    final card = {
      'name': '原名',
      'description': '原描述',
      'spec': 'chara_card_v2',
      'spec_version': '2.0',
      'data': {
        'name': '原名',
        'description': '原描述',
        'extensions': {
          'regex_scripts': [
            {'findRegex': '/a/g', 'replaceString': 'b', 'promptOnly': true, 'markdownOnly': false},
            {'findRegex': '/c/g', 'replaceString': 'd', 'disabled': true},
          ],
        },
      },
    };
    final imported = StCardParser().parse(jsonEncode(card));
    final scripts = imported.regexScripts;
    expect(scripts, hasLength(2));
    expect(scripts[0]['promptOnly'], isTrue);
    expect(scripts[1]['disabled'], isTrue);

    final updatedCore = Map<String, dynamic>.from(imported.core)
      ..['description'] = '新描述'
      ..['regex_scripts'] = <dynamic>[];
    final exported = jsonDecode(CharacterExporter().exportToJson(
      name: '新名',
      core: updatedCore,
    )) as Map<String, dynamic>;
    expect(exported['name'], '新名');
    expect(exported['description'], '新描述');
    expect((exported['data'] as Map)['name'], '新名');
    expect(((exported['data'] as Map)['extensions'] as Map).containsKey('regex_scripts'), isFalse);
  });
}
