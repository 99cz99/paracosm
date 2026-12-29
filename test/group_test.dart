import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/network/llm/llm_provider.dart';
import 'package:paracosm/core/utils/app_exception.dart';
import 'package:paracosm/features/group_chat/data/group_repository.dart';
import 'package:paracosm/features/group_chat/data/group_service.dart';
import 'package:paracosm/features/group_chat/data/group_speaker.dart';

const _members = [
  (id: 'c1', name: '小明', joinOrder: 0),
  (id: 'c2', name: '小红', joinOrder: 1),
  (id: 'c3', name: '小刚', joinOrder: 2),
];

void main() {
  group('GroupSpeaker', () {
    test('turn mode round-robins by join order', () {
      expect(GroupSpeaker.determine(mode: 'turn', members: _members), 'c1');
      expect(GroupSpeaker.determine(mode: 'turn', members: _members, lastSpeakerId: 'c1'), 'c2');
      expect(GroupSpeaker.determine(mode: 'turn', members: _members, lastSpeakerId: 'c3'), 'c1');
    });

    test('call mode matches @name', () {
      expect(
        GroupSpeaker.determine(
          mode: 'call',
          members: _members,
          userText: '@小红 你怎么看',
        ),
        'c2',
      );
    });

    test('call mode without mention returns null (falls back to auto)', () {
      expect(
        GroupSpeaker.determine(mode: 'call', members: _members, userText: '大家好'),
        isNull,
      );
    });

    test('auto mode returns null', () {
      expect(GroupSpeaker.determine(mode: 'auto', members: _members), isNull);
    });
  });

  test('create group binds multiple characters', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    for (final m in _members) {
      await db.insertCharacter(CharactersCompanion.insert(
        id: m.id,
        name: m.name,
        corePersonaJson: '{}',
        sourceType: 'manual',
        createdAt: 1,
        updatedAt: 1,
      ));
    }

    final groupId = await GroupRepository(db).createGroup(
      name: '测试群',
      characterIds: ['c1', 'c2', 'c3'],
      speakMode: 'turn',
    );

    final group = await db.getGroup(groupId);
    expect(group!.name, '测试群');
    expect(group.speakMode, 'turn');

    final members = await db.watchMembersFor(groupId).first;
    expect(members.length, 3);
    expect(members.map((m) => m.character.name), containsAll(['小明', '小红', '小刚']));

    await db.close();
  });

  test('extractPairRelations updates character pair relations', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    for (final m in _members) {
      await db.insertCharacter(CharactersCompanion.insert(
        id: m.id,
        name: m.name,
        corePersonaJson: '{}',
        sourceType: 'manual',
        createdAt: 1,
        updatedAt: 1,
      ));
    }
    final groupId = await GroupRepository(db).createGroup(
      name: '测试群',
      characterIds: ['c1', 'c2', 'c3'],
    );
    await db.insertGroupMessage(GroupMessagesCompanion.insert(
      id: 'g1',
      groupId: groupId,
      role: 'user',
      content: '大家好',
      orderIndex: 0,
      timestamp: 1,
    ));

    await GroupService(db).extractPairRelations(groupId, _FakePairProvider());

    final pairs = await db.getPairRelations(groupId);
    expect(pairs.length, 3);
    expect(pairs.every((p) => p.relationJson.contains('affinity')), isTrue);

    await GroupService(db).extractPairRelations(groupId, _FakePairProvider(
      affinity: 90, firstKey: 'c2|c1',
    ));
    final updated = await db.getPairRelation(groupId, 'c1', 'c2');
    expect(updated!.id, pairs.singleWhere((p) => p.charA == 'c1' && p.charB == 'c2').id);
    expect(updated.relationJson, contains('"affinity":90'));
    expect(await db.getPairRelations(groupId), hasLength(3));
    await GroupService(db).extractPairRelations(
      groupId, _FakePairProvider(affinity: 10), isLatest: () => false,
    );
    expect((await db.getPairRelation(groupId, 'c1', 'c2'))!.relationJson,
        contains('"affinity":90'));

    await db.close();
  });

  test('member memory uses the primary world and leaves group memory independent',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1', name: '小明', corePersonaJson: '{"description":"成员设定"}',
      sourceType: 'manual', createdAt: 1, updatedAt: 1,
    ));
    await db.insertWorld(WorldsCompanion.insert(
      id: 'w1', name: '主世界', createdAt: 1, updatedAt: 1,
    ));
    final groupId = await GroupRepository(db).createGroup(
      name: '测试群', characterIds: ['c1'], worldIds: ['w1'],
    );
    await db.upsertCharacterMemory(CharacterMemoriesCompanion.insert(
      characterId: 'c1', worldId: const Value('w1'),
      stateJson: const Value('{"place":"码头"}'),
      summaryText: const Value('单聊中交过钥匙'), updatedAt: 1,
    ));
    await db.upsertCharacterMemory(CharacterMemoriesCompanion.insert(
      characterId: 'c1', summaryText: const Value('默认世界的信息'), updatedAt: 1,
    ));
    await db.upsertCharacterRelation(CharacterRelationsCompanion.insert(
      characterId: 'c1', worldId: const Value('w1'),
      relationJson: const Value('{"notes":"有共同承诺"}'), updatedAt: 1,
    ));
    await db.upsertGroupMemory(GroupMemoriesCompanion.insert(
      groupId: groupId, summaryText: const Value('群里一起出发'), updatedAt: 1,
    ));

    final service = GroupService(db);
    final enabled = await service.buildRequest(groupId);
    expect(enabled.systemPrompt, allOf(
      contains('成员设定'), contains('单聊中交过钥匙'), contains('码头'),
      contains('有共同承诺'), contains('群里一起出发'),
      isNot(contains('默认世界的信息')),
    ));
    await db.updateGroup(groupId, const GroupsCompanion(memoryEnabled: Value(false)));
    final disabled = await service.buildRequest(groupId);
    expect(disabled.systemPrompt, allOf(
      contains('成员设定'), contains('群里一起出发'),
      isNot(contains('单聊中交过钥匙')), isNot(contains('有共同承诺')),
    ));
  });

  test('group context budget keeps the latest exchange and drops older history', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1', name: '小明', corePersonaJson: '{}', sourceType: 'manual',
      createdAt: 1, updatedAt: 1,
    ));
    final groupId = await GroupRepository(db).createGroup(
      name: '测试群', characterIds: ['c1'],
    );
    await db.updateGroup(groupId, const GroupsCompanion(maxTokens: Value(40)));
    for (final (index, role, content) in [
      (0, 'user', List.filled(500, '旧').join()),
      (1, 'assistant', '旧回复'),
      (2, 'user', '现在去哪里？'),
      (3, 'assistant', '北门'),
    ]) {
      await db.insertGroupMessage(GroupMessagesCompanion.insert(
        id: 'm$index', groupId: groupId, role: role, content: content,
        orderIndex: index, timestamp: index,
        speakerCharacterId: Value(role == 'assistant' ? 'c1' : null),
      ));
    }
    final service = GroupService(db);
    final request = await service.buildRequest(groupId, contextWindowLimit: 300);
    expect(request.messages.map((m) => m.content), ['现在去哪里？', '小明：北门']);
    expect(request.maxTokens, 40);
    await expectLater(
      service.buildRequest(groupId, contextWindowLimit: 42),
      throwsA(isA<AppException>().having((e) => e.message, 'message', contains('上下文'))),
    );
    await db.upsertGroupMemory(GroupMemoriesCompanion.insert(
      groupId: groupId, summaryIndex: const Value(3), updatedAt: 1,
    ));
    final summarized = await service.buildRequest(groupId, contextWindowLimit: 300);
    expect(summarized.messages.first.content, '现在去哪里？');
  });
}

class _FakePairProvider implements LlmProvider {
  _FakePairProvider({this.affinity = 60, this.firstKey = '小明|小红'});

  final int affinity;
  final String firstKey;
  @override
  String get id => 'fake-pair';

  @override
  ProviderType get type => ProviderType.openaiCompatible;

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    yield ChatChunk(textDelta: '{"$firstKey":{"relation":"朋友","affinity":$affinity,"notes":""},'
        '"小明|小刚":{"relation":"同学","affinity":30,"notes":""},'
        '"小红|小刚":{"relation":"朋友","affinity":50,"notes":""}}');
    yield ChatChunk(finishReason: 'stop');
  }

  @override
  Future<void> cancel() async {}

  @override
  bool get supportsEmbeddings => false;

  @override
  Future<List<double>> embed(String text) async =>
      throw UnsupportedError('no embeddings');
}
