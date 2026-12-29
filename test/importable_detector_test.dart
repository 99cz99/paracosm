import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/features/assistant/data/importable_detector.dart';

void main() {
  test('detects a flat V1 character card', () {
    const json = '{"name":"猫娘","description":"傲娇系猫娘"}';
    final r = detectImportable(json);
    expect(r?.kind, ImportableKind.character);
  });

  test('detects a V2 character card wrapped in data', () {
    const json = '{"spec":"chara_card_v2","spec_version":"2.0",'
        '"data":{"name":"猫娘","description":"傲娇系猫娘"}}';
    final r = detectImportable(json);
    expect(r?.kind, ImportableKind.character);
  });

  test('detects a character card with name at top level beside data', () {
    const json = '{"spec":"chara_card_v2","name":"猫娘",'
        '"data":{"description":"傲娇"}}';
    final r = detectImportable(json);
    expect(r?.kind, ImportableKind.character);
  });

  test('detects a V2 card inside a code fence', () {
    const json = '```json\n'
        '{"spec":"chara_card_v2","spec_version":"2.0",'
        '"data":{"name":"猫娘","first_mes":"喵～"}}\n'
        '```';
    final r = detectImportable(json);
    expect(r?.kind, ImportableKind.character);
  });

  test('detects a world export', () {
    const json = '{"type":"paracosm_world","name":"异世界"}';
    final r = detectImportable(json);
    expect(r?.kind, ImportableKind.world);
  });

  test('detects a worldbook', () {
    const json = '{"name":"设定","entries":[{"keys":["a"],"content":"b"}]}';
    final r = detectImportable(json);
    expect(r?.kind, ImportableKind.worldbook);
  });

  test('returns null for non-card JSON', () {
    const json = '{"foo":"bar"}';
    expect(detectImportable(json), isNull);
  });

  test('returns null for a card with an empty name', () {
    const json = '{"name":"","description":"傲娇"}';
    expect(detectImportable(json), isNull);
  });

  test('extractImageNames pulls <img="名字"> refs in order, de-duplicated', () {
    const json = r'{"spec":"chara_card_v2","data":{"first_mes":'
        r'"看<img=\"立绘\">和<img=\"表情-开心\">，再看一次<img=\"立绘\">"}}';
    expect(extractImageNames(json), ['立绘', '表情-开心']);
  });

  test('extractImageNames ignores <img src="url"> network images', () {
    const json = r'{"first_mes":"<img=\"立绘\"> <img src=\"https://x/y.png\">"}';
    expect(extractImageNames(json), ['立绘']);
  });

  test('extractImageNames returns empty for no refs', () {
    const json = '{"description":"没有图"}';
    expect(extractImageNames(json), isEmpty);
  });

  test('detectImportable skips earlier non-importable JSON fence', () {
    const reply = '先给你一个状态示例：\n'
        '```json\n{"time":"黄昏","place":"图书馆"}\n```\n'
        '下面是完整角色卡：\n'
        '```json\n{"name":"艾琳","description":"图书管理员"}\n```';
    final r = detectImportable(reply);
    expect(r?.kind, ImportableKind.character);
    expect(r?.json, contains('艾琳'));
  });

  test('detectImportable recognizes ST worldbook with map-shaped entries', () {
    const json = '{"name":"魔法书","entries":{"0":{"key":["火球"],"content":"基础火系魔法"}}}';
    final r = detectImportable(json);
    expect(r?.kind, ImportableKind.worldbook);
  });
}
