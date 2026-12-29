import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:uuid/uuid.dart';

import '../commands/script_variables.dart';
import '../config/app_config.dart';
import '../utils/app_exception.dart';
import 'tables.dart';

part 'database.g.dart';

@DriftDatabase(
  tables: [
    Characters,
    CharacterAdaptations,
    Worlds,
    Sessions,
    Messages,
    SessionStates,
    CharacterRelations,
    CharacterAffinities,
    CharacterMemories,
    ProviderConfigs,
    Presets,
    Settings,
    Groups,
    GroupMembers,
    GroupMessages,
    PairRelations,
    GroupMemories,
    MemoryVectors,
    Stories,
    StoryNodes,
    StorySaves,
    Worldbooks,
    CharacterWorldbooks,
    SystemPromptPresets,
    CharacterSystemPrompts,
    WorldWorldbooks,
    GroupWorldbooks,
    StoryWorldbooks,
    GroupWorlds,
    StoryWorlds,
  ],
)
class AppDatabase extends _$AppDatabase {
  /// Production: sqlite file in the app's documents directory.
  AppDatabase() : super(driftDatabase(name: 'mj'));

  /// Tests: inject an in-memory / temp executor.
  AppDatabase.forTesting(super.e);

  int _dataRevision = 0;
  int get dataRevision => _dataRevision;

  /// Invalidates pending work for rows that a restore may replace under the
  /// same ID. Called inside the restore transaction before it releases SQLite.
  void invalidatePendingWrites() => _dataRevision++;

  @override
  int get schemaVersion => AppConfig.schemaVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          await _createDefaultProviderIndex();
        },
        onUpgrade: (m, from, to) async {
          if (from > to) {
            throw AppException(
              '数据库版本 $from 高于此版本支持的 $to。请使用较新的 Paracosm，'
              '或在旧版本中恢复升级前的兼容备份。',
            );
          }
          if (from < 2) {
            // character_relations gained a world_id column and a composite
            // (character_id, world_id) primary key. Recreate the table — the
            // relation memory is re-extractable, so dropping is acceptable.
            await m.deleteTable('character_relations');
            await m.createTable(characterRelations);
          }
          if (from < 3) {
            // Skill growth moved out of core['affinity'] into a per-world
            // table; the core value stays as the seed.
            await m.createTable(characterAffinities);
          }
          if (from < 4) {
            // World-scoped memory (state + rolling summary) so it survives
            // session deletion and is shared across sessions of a world.
            await m.createTable(characterMemories);
          }
          if (from < 5) {
            // Per-session API + sampling params; group memory toggle; presets.
            await m.addColumn(sessions, sessions.providerId);
            await m.addColumn(sessions, sessions.temperature);
            await m.addColumn(sessions, sessions.topP);
            await m.addColumn(sessions, sessions.maxTokens);
            await m.addColumn(sessions, sessions.presencePenalty);
            await m.addColumn(sessions, sessions.frequencyPenalty);
            await m.addColumn(groups, groups.memoryEnabled);
            await m.createTable(presets);
          }
          if (from < 6) {
            // Worldbooks become a first-class library; group/story gain
            // multi-world + worldbook bindings. Legacy embedded JSON is moved
            // verbatim into Worldbooks rows and bound back to its owner.
            await m.createTable(worldbooks);
            await m.createTable(characterWorldbooks);
            await m.createTable(worldWorldbooks);
            await m.createTable(groupWorldbooks);
            await m.createTable(storyWorldbooks);
            await m.createTable(groupWorlds);
            await m.createTable(storyWorlds);

            final db = m.database;
            final nonEmptyWorldbook = '''
worldbook_json IS NOT NULL AND worldbook_json != ''
  AND worldbook_json != '{}' AND worldbook_json != 'null' ''';

            // Worlds.worldbookJson -> Worldbooks + WorldWorldbooks (mostly '{}',
            // handled defensively in case future data lands here).
            await db.customStatement('''
              INSERT INTO worldbooks
                (id, name, description, book_json, source_type, source_path,
                 created_at, updated_at)
              SELECT 'wwb_' || id, name || ' 世界书', '',
                     worldbook_json, 'manual', NULL, created_at, updated_at
              FROM worlds WHERE $nonEmptyWorldbook
            ''');
            await db.customStatement('''
              INSERT INTO world_worldbooks (world_id, worldbook_id, created_at)
              SELECT id, 'wwb_' || id, created_at
              FROM worlds WHERE $nonEmptyWorldbook
            ''');

            // Groups.worldId -> GroupWorlds (keep the column as primary world).
            await db.customStatement('''
              INSERT INTO group_worlds (group_id, world_id, created_at)
              SELECT id, world_id, created_at FROM groups
              WHERE world_id IS NOT NULL AND world_id != ''
            ''');

            // Stories.worldId -> StoryWorlds.
            await db.customStatement('''
              INSERT INTO story_worlds (story_id, world_id, created_at)
              SELECT id, world_id, created_at FROM stories
              WHERE world_id IS NOT NULL AND world_id != ''
            ''');
          }
          if (from < 7) {
            // Undo the v6 auto-extraction of characters' built-in worldbooks:
            // move any `wb_<charId>` library rows back onto the character and
            // drop them from the shared library.
            final db = m.database;
            await db.customStatement('''
              UPDATE characters SET worldbook_json = (
                SELECT book_json FROM worldbooks
                WHERE worldbooks.id = 'wb_' || characters.id
              )
              WHERE EXISTS (
                SELECT 1 FROM worldbooks WHERE worldbooks.id = 'wb_' || characters.id
              )
            ''');
            await db.customStatement('''
              DELETE FROM character_worldbooks WHERE worldbook_id LIKE 'wb_%'
            ''');
            await db.customStatement('''
              DELETE FROM worldbooks WHERE id LIKE 'wb_%'
            ''');
          }
          if (from < 8) {
            // Character pin-to-top for the contacts list.
            await m.addColumn(characters, characters.pinnedAt);
          }
          if (from < 9) {
            // Group-scoped independent memory (state + rolling summary),
            // separate from single-chat memory.
            await m.createTable(groupMemories);
          }
          if (from < 10) {
            // Per-group API + sampling params (mirrors Sessions).
            await m.addColumn(groups, groups.providerId);
            await m.addColumn(groups, groups.temperature);
            await m.addColumn(groups, groups.topP);
            await m.addColumn(groups, groups.maxTokens);
            await m.addColumn(groups, groups.presencePenalty);
            await m.addColumn(groups, groups.frequencyPenalty);
          }
          if (from < 11) {
            // Slash-command messages: type tag + AI-visibility flag.
            await m.addColumn(messages, messages.type);
            await m.addColumn(messages, messages.visibleToAi);
          }
          if (from < 12) {
            // Same slash-command markers on group messages (for /mode).
            await m.addColumn(groupMessages, groupMessages.type);
            await m.addColumn(groupMessages, groupMessages.visibleToAi);
          }
          if (from < 13) {
            // Per-provider model context window, for the realtime token display.
            await m.addColumn(providerConfigs, providerConfigs.contextWindowLimit);
          }
          if (from < 14) {
            // Session-level worldbook selection (overrides character binding).
            await m.addColumn(sessions, sessions.worldbookIdsJson);
          }
          if (from < 15) {
            // Per-session cumulative token accounting (summed each turn).
            await m.addColumn(sessions, sessions.totalPromptTokens);
            await m.addColumn(sessions, sessions.totalCompletionTokens);
          }
          if (from < 16) {
            // Built-in assistant characters (角色/世界/世界书/使用助手).
            await m.addColumn(characters, characters.builtInKey);
          }
          if (from < 17) {
            // Character age fields (虚拟年龄 / 真实年龄), informational only.
            await m.addColumn(characters, characters.virtualAge);
            await m.addColumn(characters, characters.realAge);
          }
          if (from < 18) {
            // Group auto-speak rules (regex / delay / probability).
            await m.addColumn(groups, groups.autoSpeakJson);
          }
          if (from < 19) {
            // Character image gallery (expressions/backgrounds, JSON manifest).
            await m.addColumn(characters, characters.imageGalleryJson);
          }
          if (from < 21) {
            // A previous upgrader could add the colors before failing on a
            // duplicate column. Also handle v20, which had the bubble colors.
            final rows = await customSelect('PRAGMA table_info(sessions)').get();
            final columns = rows.map((row) => row.read<String>('name')).toSet();
            for (final column in [
              sessions.bubbleUserColor,
              sessions.bubbleAssistantColor,
              sessions.userTextColor,
              sessions.assistantTextColor,
            ]) {
              if (!columns.contains(column.$name)) {
                await m.addColumn(sessions, column);
              }
            }
          }
          if (from < 22) {
            // Embedding model per provider + vector-recall cache table.
            await m.addColumn(providerConfigs, providerConfigs.embeddingModel);
            await m.createTable(memoryVectors);
          }
          if (from < 23) {
            // System-prompt preset library + character binding.
            await m.createTable(systemPromptPresets);
            await m.createTable(characterSystemPrompts);
          }
          if (from < 24) {
            await transaction(() async {
              await _ensureDefaultProvider();
              await _createDefaultProviderIndex();
            });
          }
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );

  // ---------------------------------------------------------------------
  // Characters
  // ---------------------------------------------------------------------
  Stream<List<Character>> watchCharacters() =>
      (select(characters)..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
          .watch();

  Future<Character?> getCharacter(String id) =>
      (select(characters)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// Returns an import target only if exactly one user character matches.
  Future<Character?> getCharacterByName(String name) async {
    final matches = await (select(characters)
          ..where((t) =>
              t.name.equals(name) &
              t.builtInKey.isNull() &
              t.sourceType.equals('assistant').not())
          ..limit(2))
        .get();
    return matches.length == 1 ? matches.single : null;
  }

  Future<Character?> getCharacterByBuiltInKey(String key) =>
      (select(characters)..where((t) => t.builtInKey.equals(key)))
          .getSingleOrNull();

  /// Built-in assistant characters (non-null `builtInKey`), for the 助手 tab.
  Future<List<Character>> getAssistants() => (select(characters)
        ..where((t) => t.builtInKey.isNotNull())
        ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
      .get();

  Stream<Character?> watchCharacter(String id) =>
      (select(characters)..where((t) => t.id.equals(id))).watchSingleOrNull();

  Future<void> insertCharacter(CharactersCompanion entry) =>
      into(characters).insert(entry);

  Future<void> deleteCharacter(String id) async {
    // PairRelations.charA/charB have no FK, so clean up orphans manually.
    await (delete(pairRelations)
          ..where((t) => t.charA.equals(id) | t.charB.equals(id)))
        .go();
    await (delete(characters)..where((t) => t.id.equals(id))).go();
  }

  Future<void> updateCharacter(String id, CharactersCompanion entry) =>
      (update(characters)..where((t) => t.id.equals(id))).write(entry);

  /// Pins a character to the top of the contacts list (or unpins when false).
  Future<void> setCharacterPinned(String id, bool pinned) =>
      (update(characters)..where((t) => t.id.equals(id))).write(
        CharactersCompanion(
          pinnedAt: Value(
            pinned ? DateTime.now().millisecondsSinceEpoch : null,
          ),
        ),
      );

  // ---------------------------------------------------------------------
  // Adaptations
  // ---------------------------------------------------------------------
  Future<CharacterAdaptation?> getAdaptation(
    String characterId,
    String worldId,
  ) =>
      (select(characterAdaptations)
            ..where((t) =>
                t.characterId.equals(characterId) & t.worldId.equals(worldId)))
          .getSingleOrNull();

  Future<void> insertAdaptation(CharacterAdaptationsCompanion entry) =>
      into(characterAdaptations).insert(entry);

  Future<void> upsertAdaptation(CharacterAdaptationsCompanion entry) =>
      into(characterAdaptations).insert(
        entry,
        onConflict: DoUpdate(
          (_) => CharacterAdaptationsCompanion(
            adaptationJson: entry.adaptationJson,
            updatedAt: entry.updatedAt,
          ),
          target: [characterAdaptations.characterId, characterAdaptations.worldId],
        ),
      );

  Future<void> deleteAdaptation(String id) => transaction(() async {
        await (update(sessions)..where((t) => t.adaptationId.equals(id)))
            .write(const SessionsCompanion(adaptationId: Value(null)));
        await (delete(characterAdaptations)..where((t) => t.id.equals(id)))
            .go();
      });

  Stream<List<AdaptationWithWorld>> watchAdaptationsFor(String characterId) {
    final query = select(characterAdaptations).join([
      leftOuterJoin(worlds, worlds.id.equalsExp(characterAdaptations.worldId)),
    ]);
    query.where(characterAdaptations.characterId.equals(characterId));
    return query.watch().map((rows) => rows.map((row) {
          final adaptation = row.readTable(characterAdaptations);
          final world = row.readTableOrNull(worlds);
          return AdaptationWithWorld(
            adaptation: adaptation,
            worldName: world?.name,
          );
        }).toList());
  }

  // ---------------------------------------------------------------------
  // Worlds
  // ---------------------------------------------------------------------
  Stream<List<World>> watchWorlds() =>
      (select(worlds)..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
          .watch();

  Future<World?> getWorld(String id) =>
      (select(worlds)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> insertWorld(WorldsCompanion entry) => into(worlds).insert(entry);

  Future<void> updateWorld(String id, WorldsCompanion entry) =>
      (update(worlds)..where((t) => t.id.equals(id))).write(entry);

  /// Deletes a world and every row bound to it (adaptations, sessions,
  /// relations, skill growth, world memory, vectors, and session variables),
  /// and reassigns any Group/Story primary `worldId` pointing to this world.
  Future<void> deleteWorld(String id) async {
    await transaction(() async {
      final affectedSessions = await (select(sessions)
            ..where((t) => t.worldId.equals(id)))
          .get();
      for (final s in affectedSessions) {
        await ScriptVariables.deleteScope(this, s.id);
      }
      await (delete(memoryVectors)..where((t) => t.worldId.equals(id))).go();
      await (delete(characterAdaptations)
            ..where((t) => t.worldId.equals(id)))
          .go();
      await (delete(sessions)..where((t) => t.worldId.equals(id))).go();
      await (delete(characterRelations)
            ..where((t) => t.worldId.equals(id)))
          .go();
      await (delete(characterAffinities)
            ..where((t) => t.worldId.equals(id)))
          .go();
      await (delete(characterMemories)
            ..where((t) => t.worldId.equals(id)))
          .go();
      await (delete(worlds)..where((t) => t.id.equals(id))).go();

      // Reassign Groups / Stories whose primary worldId pointed to the deleted
      // world (GroupWorlds / StoryWorlds rows already cascaded).
      final affectedGroups = await (select(groups)
            ..where((t) => t.worldId.equals(id)))
          .get();
      for (final g in affectedGroups) {
        final remaining = await getGroupWorldIds(g.id);
        await (update(groups)..where((t) => t.id.equals(g.id))).write(
          GroupsCompanion(
            worldId: Value(remaining.isEmpty ? null : remaining.first),
          ),
        );
      }
      final affectedStories = await (select(stories)
            ..where((t) => t.worldId.equals(id)))
          .get();
      for (final st in affectedStories) {
        final remaining = await getStoryWorldIds(st.id);
        await (update(stories)..where((t) => t.id.equals(st.id))).write(
          StoriesCompanion(
            worldId: Value(remaining.isEmpty ? null : remaining.first),
          ),
        );
      }
    });
  }

  // ---------------------------------------------------------------------
  // Groups (group chat)
  // ---------------------------------------------------------------------
  Stream<List<Group>> watchGroups() =>
      (select(groups)..orderBy([(t) => OrderingTerm.desc(t.lastMessageAt)]))
          .watch();

  Future<Group?> getGroup(String id) =>
      (select(groups)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> insertGroup(GroupsCompanion entry) => into(groups).insert(entry);

  Future<void> updateGroup(String id, GroupsCompanion entry) =>
      (update(groups)..where((t) => t.id.equals(id))).write(entry);

  Future<void> deleteGroup(String id) =>
      (delete(groups)..where((t) => t.id.equals(id))).go();

  Future<void> touchGroup(String id, int ts) => (update(groups)
        ..where((t) => t.id.equals(id)))
      .write(GroupsCompanion(updatedAt: Value(ts), lastMessageAt: Value(ts)));

  Stream<List<GroupMemberWithCharacter>> watchMembersFor(String groupId) {
    final query = select(groupMembers).join([
      innerJoin(characters, characters.id.equalsExp(groupMembers.characterId)),
    ]);
    query.where(groupMembers.groupId.equals(groupId));
    query.orderBy([OrderingTerm.asc(groupMembers.joinOrder)]);
    return query.watch().map((rows) => rows.map((row) {
          final member = row.readTable(groupMembers);
          final character = row.readTable(characters);
          return GroupMemberWithCharacter(member: member, character: character);
        }).toList());
  }

  Future<List<GroupMember>> getMembers(String groupId) =>
      (select(groupMembers)
            ..where((t) => t.groupId.equals(groupId))
            ..orderBy([(t) => OrderingTerm.asc(t.joinOrder)]))
          .get();

  Future<void> insertMember(GroupMembersCompanion entry) =>
      into(groupMembers).insert(entry);

  Future<void> deleteMember(String groupId, String characterId) =>
      (delete(groupMembers)
            ..where((t) =>
                t.groupId.equals(groupId) & t.characterId.equals(characterId)))
          .go();

  Stream<List<GroupMessage>> watchGroupMessages(String groupId) =>
      (select(groupMessages)
            ..where((t) => t.groupId.equals(groupId))
            ..orderBy([(t) => OrderingTerm.asc(t.orderIndex)]))
          .watch();

  Future<List<GroupMessage>> getGroupMessages(String groupId) =>
      (select(groupMessages)
            ..where((t) => t.groupId.equals(groupId))
            ..orderBy([(t) => OrderingTerm.asc(t.orderIndex)]))
          .get();

  Future<int> nextGroupOrderIndex(String groupId) async {
    // Max+1 (not count) so a recalled message leaves no gap that would make the
    // next insert collide with an existing orderIndex.
    final maxExpr = groupMessages.orderIndex.max();
    final query = selectOnly(groupMessages)
      ..addColumns([maxExpr])
      ..where(groupMessages.groupId.equals(groupId));
    final row = await query.getSingle();
    return (row.read(maxExpr) ?? -1) + 1;
  }

  Future<void> insertGroupMessage(GroupMessagesCompanion entry) =>
      into(groupMessages).insert(entry);

  Future<PairRelation?> getPairRelation(String groupId, String a, String b) {
    final charA = a.compareTo(b) <= 0 ? a : b;
    final charB = a.compareTo(b) <= 0 ? b : a;
    return (select(pairRelations)
          ..where((t) =>
              t.groupId.equals(groupId) &
              t.charA.equals(charA) &
              t.charB.equals(charB)))
        .getSingleOrNull();
  }

  Future<void> upsertPairRelation(PairRelationsCompanion entry) =>
      into(pairRelations).insert(
        entry,
        onConflict: DoUpdate(
          (_) => PairRelationsCompanion(
            relationJson: entry.relationJson,
            updatedAt: entry.updatedAt,
          ),
          target: [pairRelations.groupId, pairRelations.charA, pairRelations.charB],
        ),
      );

  Future<List<PairRelation>> getPairRelations(String groupId) =>
      (select(pairRelations)..where((t) => t.groupId.equals(groupId))).get();

  Future<List<GroupMember>> getAllGroupMembers() => select(groupMembers).get();

  Future<List<GroupWorld>> getAllGroupWorlds() => select(groupWorlds).get();

  Future<List<GroupWorldbook>> getAllGroupWorldbooks() =>
      select(groupWorldbooks).get();

  // ---------------------------------------------------------------------
  // Group memory (group-scoped state + rolling summary, isolated from chat)
  // ---------------------------------------------------------------------
  Future<GroupMemory?> getGroupMemory(String groupId) =>
      (select(groupMemories)..where((t) => t.groupId.equals(groupId)))
          .getSingleOrNull();

  Future<void> upsertGroupMemory(GroupMemoriesCompanion entry) =>
      into(groupMemories).insertOnConflictUpdate(entry);

  // ---------------------------------------------------------------------
  // Stories (visual novel)
  // ---------------------------------------------------------------------
  Stream<List<Story>> watchStories() =>
      (select(stories)..orderBy([(t) => OrderingTerm.desc(t.updatedAt)])).watch();

  Future<Story?> getStory(String id) =>
      (select(stories)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> insertStory(StoriesCompanion entry) => into(stories).insert(entry);

  Future<void> updateStory(String id, StoriesCompanion entry) =>
      (update(stories)..where((t) => t.id.equals(id))).write(entry);

  Future<void> deleteStory(String id) =>
      (delete(stories)..where((t) => t.id.equals(id))).go();

  Future<List<StoryNode>> getStoryNodes(String storyId) =>
      (select(storyNodes)
            ..where((t) => t.storyId.equals(storyId))
            ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
          .get();

  Future<StoryNode?> getStoryNode(String id) =>
      (select(storyNodes)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> insertStoryNode(StoryNodesCompanion entry) =>
      into(storyNodes).insert(entry);

  /// Path from root to [nodeId] (root-first).
  Future<List<StoryNode>> getStoryPath(String storyId, String? nodeId) async {
    final result = <StoryNode>[];
    var current = nodeId;
    while (current != null) {
      final node = await (select(storyNodes)..where((t) => t.id.equals(current!)))
          .getSingleOrNull();
      if (node == null || node.storyId != storyId) break;
      result.insert(0, node);
      current = node.parentId;
    }
    return result;
  }

  Future<List<StoryNode>> getChildren(String storyId, String? parentId) {
    final query = select(storyNodes)
      ..where((t) => t.storyId.equals(storyId));
    if (parentId == null) {
      query.where((t) => t.parentId.isNull());
    } else {
      query.where((t) => t.parentId.equals(parentId));
    }
    query.orderBy([(t) => OrderingTerm.asc(t.createdAt)]);
    return query.get();
  }

  /// The existing child produced by choosing [chosenIndex] on [parentId].
  Future<StoryNode?> getChildByChosenIndex(
    String storyId,
    String parentId,
    int chosenIndex,
  ) =>
      (select(storyNodes)
            ..where((t) =>
                t.storyId.equals(storyId) &
                t.parentId.equals(parentId) &
                t.chosenIndex.equals(chosenIndex)))
          .getSingleOrNull();

  Future<void> updateStoryNode(
    String id, {
    required String narrative,
    required String choicesJson,
  }) =>
      (update(storyNodes)..where((t) => t.id.equals(id))).write(
        StoryNodesCompanion(
          narrative: Value(narrative),
          choicesJson: Value(choicesJson),
        ),
      );

  /// Deletes a node and its entire subtree (recursive).
  Future<void> deleteStoryNodeSubtree(String id) async {
    final ids = <String>[id];
    final queue = <String>[id];
    while (queue.isNotEmpty) {
      final current = queue.removeLast();
      final children = await (select(storyNodes)
            ..where((t) => t.parentId.equals(current)))
          .get();
      for (final c in children) {
        ids.add(c.id);
        queue.add(c.id);
      }
    }
    await (delete(storyNodes)..where((t) => t.id.isIn(ids))).go();
  }

  Future<void> insertStorySave(StorySavesCompanion entry) =>
      into(storySaves).insert(entry);

  Future<void> deleteStorySave(String id) =>
      (delete(storySaves)..where((t) => t.id.equals(id))).go();

  Future<void> renameStorySave(String id, String label) =>
      (update(storySaves)..where((t) => t.id.equals(id)))
          .write(StorySavesCompanion(label: Value(label)));

  Future<List<StorySave>> getStorySaves(String storyId) =>
      (select(storySaves)
            ..where((t) => t.storyId.equals(storyId))
            ..orderBy([(t) => OrderingTerm.desc(t.savedAt)]))
          .get();

  Future<StorySave?> getQuickSave(String storyId) =>
      (select(storySaves)
            ..where((t) => t.storyId.equals(storyId) & t.isQuick.equals(true)))
          .getSingleOrNull();

  // ---------------------------------------------------------------------
  // Worldbooks (independent library)
  // ---------------------------------------------------------------------
  Stream<List<Worldbook>> watchWorldbooks() =>
      (select(worldbooks)..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
          .watch();

  Future<Worldbook?> getWorldbook(String id) =>
      (select(worldbooks)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> insertWorldbook(WorldbooksCompanion entry) =>
      into(worldbooks).insert(entry);

  Future<void> updateWorldbook(String id, WorldbooksCompanion entry) =>
      (update(worldbooks)..where((t) => t.id.equals(id))).write(entry);

  /// Deletes a worldbook; its join-table bindings cascade via FK, and any
  /// session-level `worldbookIdsJson` override referencing it is pruned.
  Future<void> deleteWorldbook(String id) => transaction(() async {
        await (delete(worldbooks)..where((t) => t.id.equals(id))).go();
        final allSessions = await (select(sessions)
              ..where((t) => t.worldbookIdsJson.isNotNull()))
            .get();
        for (final s in allSessions) {
          final raw = s.worldbookIdsJson;
          if (raw == null || !raw.contains(id)) continue;
          try {
            final decoded = jsonDecode(raw);
            if (decoded is List) {
              final next = decoded
                  .map((e) => e.toString())
                  .where((e) => e != id)
                  .toList();
              await (update(sessions)..where((t) => t.id.equals(s.id))).write(
                SessionsCompanion(worldbookIdsJson: Value(jsonEncode(next))),
              );
            }
          } catch (_) {}
        }
      });

  Future<List<Worldbook>> getWorldbooksByIds(Set<String> ids) => ids.isEmpty
      ? Future.value(const [])
      : (select(worldbooks)..where((t) => t.id.isIn(ids))).get();

  Future<List<World>> getWorldsByIds(Set<String> ids) => ids.isEmpty
      ? Future.value(const [])
      : (select(worlds)..where((t) => t.id.isIn(ids))).get();

  // --- CharacterWorldbooks -------------------------------------------------
  Stream<List<Worldbook>> watchWorldbooksForCharacter(String characterId) {
    final query = select(characterWorldbooks).join([
      innerJoin(worldbooks, worldbooks.id.equalsExp(characterWorldbooks.worldbookId)),
    ]);
    query.where(characterWorldbooks.characterId.equals(characterId));
    return query.watch().map(
        (rows) => rows.map((row) => row.readTable(worldbooks)).toList());
  }

  /// All character→worldbook bindings as a `characterId → worldbook names` map,
  /// so list UIs can show a character's bound worldbooks without N queries.
  Stream<Map<String, List<String>>> watchCharacterWorldbookNames() {
    final query = select(characterWorldbooks).join([
      innerJoin(worldbooks, worldbooks.id.equalsExp(characterWorldbooks.worldbookId)),
    ]);
    return query.watch().map((rows) {
      final map = <String, List<String>>{};
      for (final row in rows) {
        final cw = row.readTable(characterWorldbooks);
        final wb = row.readTable(worldbooks);
        map.putIfAbsent(cw.characterId, () => []).add(wb.name);
      }
      return map;
    });
  }

  Future<List<String>> getCharacterWorldbookIds(String characterId) async {
    final rows = await (select(characterWorldbooks)
          ..where((t) => t.characterId.equals(characterId)))
        .get();
    return rows.map((r) => r.worldbookId).toList();
  }

  Future<void> bindCharacterWorldbook(
    String characterId,
    String worldbookId,
    int createdAt,
  ) =>
      into(characterWorldbooks).insert(
        CharacterWorldbooksCompanion.insert(
          characterId: characterId,
          worldbookId: worldbookId,
          createdAt: createdAt,
        ),
        mode: InsertMode.insertOrIgnore,
      );

  Future<void> unbindCharacterWorldbook(
    String characterId,
    String worldbookId,
  ) =>
      (delete(characterWorldbooks)
            ..where((t) =>
                t.characterId.equals(characterId) &
                t.worldbookId.equals(worldbookId)))
          .go();

  Future<void> setCharacterWorldbooks(
    String characterId,
    Set<String> worldbookIds,
    int createdAt,
  ) async {
    await transaction(() async {
      await (delete(characterWorldbooks)
            ..where((t) => t.characterId.equals(characterId)))
          .go();
      for (final wid in worldbookIds) {
        await into(characterWorldbooks).insert(
          CharacterWorldbooksCompanion.insert(
            characterId: characterId,
            worldbookId: wid,
            createdAt: createdAt,
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }
    });
  }

  // --- System prompt presets ----------------------------------------------
  Stream<List<SystemPromptPreset>> watchSystemPromptPresets() =>
      (select(systemPromptPresets)
            ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
          .watch();

  Future<SystemPromptPreset?> getSystemPromptPreset(String id) =>
      (select(systemPromptPresets)..where((t) => t.id.equals(id)))
          .getSingleOrNull();

  Future<void> insertSystemPromptPreset(SystemPromptPresetsCompanion entry) =>
      into(systemPromptPresets).insert(entry);

  Future<void> updateSystemPromptPreset(
          String id, SystemPromptPresetsCompanion entry) =>
      (update(systemPromptPresets)..where((t) => t.id.equals(id))).write(entry);

  Future<void> deleteSystemPromptPreset(String id) =>
      (delete(systemPromptPresets)..where((t) => t.id.equals(id))).go();

  Future<List<SystemPromptPreset>> getSystemPromptPresetsByIds(Set<String> ids) =>
      ids.isEmpty
          ? Future.value(const [])
          : (select(systemPromptPresets)..where((t) => t.id.isIn(ids))).get();

  Future<List<SystemPromptPreset>> getSystemPromptPresetsForCharacter(
      String characterId) async {
    final query = select(characterSystemPrompts).join([
      innerJoin(systemPromptPresets,
          systemPromptPresets.id.equalsExp(characterSystemPrompts.presetId)),
    ]);
    query.where(characterSystemPrompts.characterId.equals(characterId));
    final rows = await query.get();
    return rows.map((row) => row.readTable(systemPromptPresets)).toList();
  }

  Stream<List<SystemPromptPreset>> watchSystemPromptPresetsForCharacter(
      String characterId) {
    final query = select(characterSystemPrompts).join([
      innerJoin(systemPromptPresets,
          systemPromptPresets.id.equalsExp(characterSystemPrompts.presetId)),
    ]);
    query.where(characterSystemPrompts.characterId.equals(characterId));
    return query.watch().map((rows) =>
        rows.map((row) => row.readTable(systemPromptPresets)).toList());
  }

  Future<List<String>> getCharacterSystemPromptIds(String characterId) async {
    final rows = await (select(characterSystemPrompts)
          ..where((t) => t.characterId.equals(characterId)))
        .get();
    return rows.map((r) => r.presetId).toList();
  }

  Future<void> bindCharacterSystemPrompt(
    String characterId,
    String presetId,
    int createdAt,
  ) =>
      into(characterSystemPrompts).insert(
        CharacterSystemPromptsCompanion.insert(
          characterId: characterId,
          presetId: presetId,
          createdAt: createdAt,
        ),
        mode: InsertMode.insertOrIgnore,
      );

  Future<void> unbindCharacterSystemPrompt(
    String characterId,
    String presetId,
  ) =>
      (delete(characterSystemPrompts)
            ..where((t) =>
                t.characterId.equals(characterId) & t.presetId.equals(presetId)))
          .go();

  Future<void> setCharacterSystemPrompts(
    String characterId,
    Set<String> presetIds,
    int createdAt,
  ) async {
    await transaction(() async {
      await (delete(characterSystemPrompts)
            ..where((t) => t.characterId.equals(characterId)))
          .go();
      for (final pid in presetIds) {
        await into(characterSystemPrompts).insert(
          CharacterSystemPromptsCompanion.insert(
            characterId: characterId,
            presetId: pid,
            createdAt: createdAt,
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }
    });
  }

  // --- WorldWorldbooks -----------------------------------------------------
  Stream<List<Worldbook>> watchWorldbooksForWorld(String worldId) {
    final query = select(worldWorldbooks).join([
      innerJoin(worldbooks, worldbooks.id.equalsExp(worldWorldbooks.worldbookId)),
    ]);
    query.where(worldWorldbooks.worldId.equals(worldId));
    return query.watch().map(
        (rows) => rows.map((row) => row.readTable(worldbooks)).toList());
  }

  Future<List<String>> getWorldWorldbookIds(String worldId) async {
    final rows = await (select(worldWorldbooks)
          ..where((t) => t.worldId.equals(worldId)))
        .get();
    return rows.map((r) => r.worldbookId).toList();
  }

  Future<void> bindWorldWorldbook(
    String worldId,
    String worldbookId,
    int createdAt,
  ) =>
      into(worldWorldbooks).insert(
        WorldWorldbooksCompanion.insert(
          worldId: worldId,
          worldbookId: worldbookId,
          createdAt: createdAt,
        ),
        mode: InsertMode.insertOrIgnore,
      );

  Future<void> unbindWorldWorldbook(String worldId, String worldbookId) =>
      (delete(worldWorldbooks)
            ..where((t) =>
                t.worldId.equals(worldId) & t.worldbookId.equals(worldbookId)))
          .go();

  Future<void> setWorldWorldbooks(
    String worldId,
    Set<String> worldbookIds,
    int createdAt,
  ) async {
    await transaction(() async {
      await (delete(worldWorldbooks)..where((t) => t.worldId.equals(worldId)))
          .go();
      for (final wid in worldbookIds) {
        await into(worldWorldbooks).insert(
          WorldWorldbooksCompanion.insert(
            worldId: worldId,
            worldbookId: wid,
            createdAt: createdAt,
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }
    });
  }

  // --- GroupWorldbooks -----------------------------------------------------
  Stream<List<Worldbook>> watchWorldbooksForGroup(String groupId) {
    final query = select(groupWorldbooks).join([
      innerJoin(worldbooks, worldbooks.id.equalsExp(groupWorldbooks.worldbookId)),
    ]);
    query.where(groupWorldbooks.groupId.equals(groupId));
    return query.watch().map(
        (rows) => rows.map((row) => row.readTable(worldbooks)).toList());
  }

  Future<List<String>> getGroupWorldbookIds(String groupId) async {
    final rows = await (select(groupWorldbooks)
          ..where((t) => t.groupId.equals(groupId)))
        .get();
    return rows.map((r) => r.worldbookId).toList();
  }

  Future<void> bindGroupWorldbook(
    String groupId,
    String worldbookId,
    int createdAt,
  ) =>
      into(groupWorldbooks).insert(
        GroupWorldbooksCompanion.insert(
          groupId: groupId,
          worldbookId: worldbookId,
          createdAt: createdAt,
        ),
        mode: InsertMode.insertOrIgnore,
      );

  Future<void> unbindGroupWorldbook(String groupId, String worldbookId) =>
      (delete(groupWorldbooks)
            ..where((t) =>
                t.groupId.equals(groupId) & t.worldbookId.equals(worldbookId)))
          .go();

  Future<void> setGroupWorldbooks(
    String groupId,
    Set<String> worldbookIds,
    int createdAt,
  ) async {
    await transaction(() async {
      await (delete(groupWorldbooks)..where((t) => t.groupId.equals(groupId)))
          .go();
      for (final wid in worldbookIds) {
        await into(groupWorldbooks).insert(
          GroupWorldbooksCompanion.insert(
            groupId: groupId,
            worldbookId: wid,
            createdAt: createdAt,
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }
    });
  }

  // --- StoryWorldbooks -----------------------------------------------------
  Stream<List<Worldbook>> watchWorldbooksForStory(String storyId) {
    final query = select(storyWorldbooks).join([
      innerJoin(worldbooks, worldbooks.id.equalsExp(storyWorldbooks.worldbookId)),
    ]);
    query.where(storyWorldbooks.storyId.equals(storyId));
    return query.watch().map(
        (rows) => rows.map((row) => row.readTable(worldbooks)).toList());
  }

  Future<List<String>> getStoryWorldbookIds(String storyId) async {
    final rows = await (select(storyWorldbooks)
          ..where((t) => t.storyId.equals(storyId)))
        .get();
    return rows.map((r) => r.worldbookId).toList();
  }

  Future<void> bindStoryWorldbook(
    String storyId,
    String worldbookId,
    int createdAt,
  ) =>
      into(storyWorldbooks).insert(
        StoryWorldbooksCompanion.insert(
          storyId: storyId,
          worldbookId: worldbookId,
          createdAt: createdAt,
        ),
        mode: InsertMode.insertOrIgnore,
      );

  Future<void> unbindStoryWorldbook(String storyId, String worldbookId) =>
      (delete(storyWorldbooks)
            ..where((t) =>
                t.storyId.equals(storyId) & t.worldbookId.equals(worldbookId)))
          .go();

  Future<void> setStoryWorldbooks(
    String storyId,
    Set<String> worldbookIds,
    int createdAt,
  ) async {
    await transaction(() async {
      await (delete(storyWorldbooks)..where((t) => t.storyId.equals(storyId)))
          .go();
      for (final wid in worldbookIds) {
        await into(storyWorldbooks).insert(
          StoryWorldbooksCompanion.insert(
            storyId: storyId,
            worldbookId: wid,
            createdAt: createdAt,
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }
    });
  }

  // --- GroupWorlds (multi-world) -------------------------------------------
  Stream<List<World>> watchWorldsForGroup(String groupId) {
    final query = select(groupWorlds).join([
      innerJoin(worlds, worlds.id.equalsExp(groupWorlds.worldId)),
    ]);
    query.where(groupWorlds.groupId.equals(groupId));
    return query.watch()
        .map((rows) => rows.map((row) => row.readTable(worlds)).toList());
  }

  Future<List<String>> getGroupWorldIds(String groupId) async {
    final rows = await (select(groupWorlds)
          ..where((t) => t.groupId.equals(groupId)))
        .get();
    return rows.map((r) => r.worldId).toList();
  }

  Future<void> bindGroupWorld(
    String groupId,
    String worldId,
    int createdAt,
  ) =>
      into(groupWorlds).insert(
        GroupWorldsCompanion.insert(
          groupId: groupId,
          worldId: worldId,
          createdAt: createdAt,
        ),
        mode: InsertMode.insertOrIgnore,
      );

  Future<void> unbindGroupWorld(String groupId, String worldId) =>
      (delete(groupWorlds)
            ..where((t) => t.groupId.equals(groupId) & t.worldId.equals(worldId)))
          .go();

  Future<void> setGroupWorlds(
    String groupId,
    Set<String> worldIds,
    int createdAt,
  ) async {
    await transaction(() async {
      await (delete(groupWorlds)..where((t) => t.groupId.equals(groupId))).go();
      for (final wid in worldIds) {
        await into(groupWorlds).insert(
          GroupWorldsCompanion.insert(
            groupId: groupId,
            worldId: wid,
            createdAt: createdAt,
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }
    });
  }

  // --- StoryWorlds (multi-world) -------------------------------------------
  Stream<List<World>> watchWorldsForStory(String storyId) {
    final query = select(storyWorlds).join([
      innerJoin(worlds, worlds.id.equalsExp(storyWorlds.worldId)),
    ]);
    query.where(storyWorlds.storyId.equals(storyId));
    return query.watch()
        .map((rows) => rows.map((row) => row.readTable(worlds)).toList());
  }

  Future<List<String>> getStoryWorldIds(String storyId) async {
    final rows = await (select(storyWorlds)
          ..where((t) => t.storyId.equals(storyId)))
        .get();
    return rows.map((r) => r.worldId).toList();
  }

  Future<void> bindStoryWorld(
    String storyId,
    String worldId,
    int createdAt,
  ) =>
      into(storyWorlds).insert(
        StoryWorldsCompanion.insert(
          storyId: storyId,
          worldId: worldId,
          createdAt: createdAt,
        ),
        mode: InsertMode.insertOrIgnore,
      );

  Future<void> unbindStoryWorld(String storyId, String worldId) =>
      (delete(storyWorlds)
            ..where((t) => t.storyId.equals(storyId) & t.worldId.equals(worldId)))
          .go();

  Future<void> setStoryWorlds(
    String storyId,
    Set<String> worldIds,
    int createdAt,
  ) async {
    await transaction(() async {
      await (delete(storyWorlds)..where((t) => t.storyId.equals(storyId))).go();
      for (final wid in worldIds) {
        await into(storyWorlds).insert(
          StoryWorldsCompanion.insert(
            storyId: storyId,
            worldId: wid,
            createdAt: createdAt,
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }
    });
  }

  // ---------------------------------------------------------------------
  // Search (LIKE-based; FTS5 can be layered on for scale)
  // ---------------------------------------------------------------------
  Future<List<Character>> searchCharacters(String query) => (select(characters)
        ..where((t) => t.name.like('%$query%') | t.tags.like('%$query%')))
      .get();

  Future<List<Message>> searchMessages(String query) =>
      (select(messages)..where((t) => t.content.like('%$query%'))).get();

  /// Message search joined with the session's character name, so results can
  /// show which conversation each hit belongs to.
  Future<List<({Message message, String characterName})>>
      searchMessagesWithCharacter(String query) {
    final q = (select(messages).join([
      innerJoin(sessions, sessions.id.equalsExp(messages.sessionId)),
      innerJoin(characters, characters.id.equalsExp(sessions.characterId)),
    ]))
      ..where(messages.content.like('%$query%'))
      ..orderBy([OrderingTerm.desc(messages.timestamp)]);
    return q.get().then((rows) => rows
        .map((row) => (
              message: row.readTable(messages),
              characterName: row.readTable(characters).name,
            ))
        .toList());
  }

  // ---------------------------------------------------------------------
  // Sessions
  // ---------------------------------------------------------------------
  Stream<List<SessionWithCharacter>> watchSessionsWithCharacter() {
    final query = select(sessions).join([
      leftOuterJoin(characters, characters.id.equalsExp(sessions.characterId)),
      leftOuterJoin(worlds, worlds.id.equalsExp(sessions.worldId)),
    ]);
    query.orderBy([OrderingTerm.desc(sessions.lastMessageAt)]);
    return query.watch().map((rows) => rows.map((row) {
          final session = row.readTable(sessions);
          final character = row.readTableOrNull(characters);
          final world = row.readTableOrNull(worlds);
          return SessionWithCharacter(
            session: session,
            characterName: character?.name ?? '',
            avatarPath: character?.avatarPath,
            worldName: world?.name,
          );
        }).toList());
  }

  Future<Session?> getSession(String id) =>
      (select(sessions)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// Most recent session for a character in a world. `worldId` null/empty means
  /// the default (no-world) session — matches both NULL and '' rows so the
  /// two historical spellings of "default" never diverge.
  Future<Session?> getSessionForCharacter(String characterId, String? worldId) {
    final query = select(sessions)
      ..where((t) => t.characterId.equals(characterId));
    if (worldId == null || worldId.isEmpty) {
      query.where((t) => t.worldId.isNull() | t.worldId.equals(''));
    } else {
      query.where((t) => t.worldId.equals(worldId));
    }
    query
      ..orderBy([(t) => OrderingTerm.desc(t.lastMessageAt)])
      ..limit(1);
    return query.getSingleOrNull();
  }

  Future<void> insertSession(SessionsCompanion entry) =>
      into(sessions).insert(entry);

  Future<void> touchSession(String id, int ts) => (update(sessions)
        ..where((t) => t.id.equals(id)))
      .write(SessionsCompanion(updatedAt: Value(ts), lastMessageAt: Value(ts)));

  Future<void> updateSession(String id, SessionsCompanion entry) =>
      (update(sessions)..where((t) => t.id.equals(id))).write(entry);

  /// Adds one turn's token usage to the session's cumulative totals.
  Future<void> addSessionTokens(
    String id,
    int promptTokens,
    int completionTokens,
  ) async {
    final row = await getSession(id);
    if (row == null) return;
    await (update(sessions)..where((t) => t.id.equals(id)))
        .write(SessionsCompanion(
      totalPromptTokens: Value((row.totalPromptTokens ?? 0) + promptTokens),
      totalCompletionTokens:
          Value((row.totalCompletionTokens ?? 0) + completionTokens),
    ));
  }

  Future<void> deleteSession(String id) => transaction(() async {
        final session = await getSession(id);
        if (session == null) return;
        final characterId = session.characterId;
        final worldId = session.worldId ?? '';
        final messageIds = (await getMessages(id)).map((m) => m.id).toList();
        await (delete(sessions)..where((t) => t.id.equals(id))).go();
        if (session.memoryEnabled) {
          await resetCharacterMemory(characterId, worldId);
          await resetCharacterRelation(characterId, worldId);
          await resetCharacterAffinity(characterId, worldId);
        }
        await deleteMemoryVectorsByIds(messageIds);
        await ScriptVariables.deleteScope(this, id);
      });

  // ---------------------------------------------------------------------
  // Messages
  // ---------------------------------------------------------------------
  Stream<List<Message>> watchMessages(String sessionId) =>
      (select(messages)
            ..where((t) => t.sessionId.equals(sessionId))
            ..orderBy([(t) => OrderingTerm.asc(t.orderIndex)]))
          .watch();

  Future<List<Message>> getMessages(String sessionId) =>
      (select(messages)
            ..where((t) => t.sessionId.equals(sessionId))
            ..orderBy([(t) => OrderingTerm.asc(t.orderIndex)]))
          .get();

  Future<int> nextOrderIndex(String sessionId) async {
    // Do not reuse existing indexes or place new messages behind the summary
    // cursor if the most recent messages were recalled.
    final maxExpr = messages.orderIndex.max();
    final query = selectOnly(messages)
      ..addColumns([maxExpr])
      ..where(messages.sessionId.equals(sessionId));
    final row = await query.getSingle();
    final next = (row.read(maxExpr) ?? -1) + 1;
    final cursor = (await getSessionState(sessionId))?.summaryIndex ?? 0;
    return next < cursor ? cursor : next;
  }

  Future<void> insertMessage(MessagesCompanion entry) =>
      into(messages).insert(entry);

  Future<Message?> getMessage(String id) =>
      (select(messages)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// Recalls the message and removes it from semantic recall in one transaction.
  Future<void> deleteMessage(String id) => transaction(() async {
        await (delete(messages)..where((t) => t.id.equals(id))).go();
        await deleteMemoryVectorsByIds([id]);
      });

  /// Replaces the opening (orderIndex 0) assistant message, or inserts one when
  /// the session has no opening message yet.
  Future<void> replaceOpeningMessage(String sessionId, String content) async {
    final existing = await (select(messages)
          ..where((t) => t.sessionId.equals(sessionId) & t.orderIndex.equals(0)))
        .getSingleOrNull();
    if (existing != null) {
      await (update(messages)..where((t) => t.id.equals(existing.id)))
          .write(MessagesCompanion(content: Value(content)));
    } else {
      await insertMessage(MessagesCompanion.insert(
        id: const Uuid().v4(),
        sessionId: sessionId,
        role: 'assistant',
        content: content,
        orderIndex: 0,
        timestamp: DateTime.now().millisecondsSinceEpoch,
      ));
    }
  }

  // ---------------------------------------------------------------------
  // Memory: session state + character relation
  // ---------------------------------------------------------------------
  Future<SessionState?> getSessionState(String sessionId) =>
      (select(sessionStates)..where((t) => t.sessionId.equals(sessionId)))
          .getSingleOrNull();

  Future<void> upsertSessionState(SessionStatesCompanion entry) =>
      into(sessionStates).insertOnConflictUpdate(entry);

  Future<CharacterRelation?> getCharacterRelation(
    String characterId,
    String worldId,
  ) =>
      (select(characterRelations)
            ..where((t) =>
                t.characterId.equals(characterId) & t.worldId.equals(worldId)))
          .getSingleOrNull();

  Future<void> upsertCharacterRelation(CharacterRelationsCompanion entry) =>
      into(characterRelations).insertOnConflictUpdate(entry);

  /// Clears the relationship memory for a character in a world so a fresh
  /// session starts from the initial state again.
  Future<void> resetCharacterRelation(String characterId, String worldId) =>
      (delete(characterRelations)
            ..where((t) =>
                t.characterId.equals(characterId) & t.worldId.equals(worldId)))
          .go();

  // ---------------------------------------------------------------------
  // Skill growth (per character × world)
  // ---------------------------------------------------------------------
  Future<CharacterAffinity?> getCharacterAffinity(
    String characterId,
    String worldId,
  ) =>
      (select(characterAffinities)
            ..where((t) =>
                t.characterId.equals(characterId) & t.worldId.equals(worldId)))
          .getSingleOrNull();

  Future<void> upsertCharacterAffinity(CharacterAffinitiesCompanion entry) =>
      into(characterAffinities).insertOnConflictUpdate(entry);

  Future<void> resetCharacterAffinity(String characterId, String worldId) =>
      (delete(characterAffinities)
            ..where((t) =>
                t.characterId.equals(characterId) & t.worldId.equals(worldId)))
          .go();

  // ---------------------------------------------------------------------
  // World-scoped memory (state + rolling summary), keyed by character × world
  // ---------------------------------------------------------------------
  Future<CharacterMemory?> getCharacterMemory(
    String characterId,
    String worldId,
  ) =>
      (select(characterMemories)
            ..where((t) =>
                t.characterId.equals(characterId) & t.worldId.equals(worldId)))
          .getSingleOrNull();

  Future<void> upsertCharacterMemory(CharacterMemoriesCompanion entry) =>
      into(characterMemories).insertOnConflictUpdate(entry);

  Future<void> resetCharacterMemory(String characterId, String worldId) =>
      (delete(characterMemories)
            ..where((t) =>
                t.characterId.equals(characterId) & t.worldId.equals(worldId)))
          .go();

  /// True when any world-scoped memory exists for a character×world (relation,
  /// state/summary, or skill growth) — drives the "继续 / 全新开始" prompt.
  Future<bool> hasCharacterMemory(String characterId, String worldId) async {
    final relation = await getCharacterRelation(characterId, worldId);
    if (relation != null &&
        relation.relationJson.isNotEmpty &&
        relation.relationJson != '{}') {
      return true;
    }
    final memory = await getCharacterMemory(characterId, worldId);
    if (memory != null &&
        ((memory.stateJson.isNotEmpty && memory.stateJson != '{}') ||
            memory.summaryText.isNotEmpty)) {
      return true;
    }
    final affinity = await getCharacterAffinity(characterId, worldId);
    if (affinity != null &&
        affinity.affinityJson.isNotEmpty &&
        affinity.affinityJson != '{}') {
      return true;
    }
    return false;
  }

  // ---------------------------------------------------------------------
  // Provider configs
  // ---------------------------------------------------------------------
  Stream<List<ProviderConfig>> watchProviderConfigs() => select(providerConfigs).watch();

  Future<ProviderConfig?> getDefaultProviderConfig() =>
      _providerPreference().getSingleOrNull();

  SimpleSelectStatement<$ProviderConfigsTable, ProviderConfig> _providerPreference({
    String? exceptId,
  }) {
    final query = select(providerConfigs)
      ..orderBy([
        (t) => OrderingTerm.desc(t.isDefault),
        (t) => OrderingTerm.desc(t.updatedAt),
        (t) => OrderingTerm.desc(t.createdAt),
        (t) => OrderingTerm.asc(t.id),
      ])
      ..limit(1);
    if (exceptId != null) query.where((t) => t.id.equals(exceptId).not());
    return query;
  }

  Future<ProviderConfig?> getProviderConfig(String id) =>
      (select(providerConfigs)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> insertProviderConfig(ProviderConfigsCompanion entry) =>
      transaction(() async {
        if (entry.isDefault.present && entry.isDefault.value) {
          await _clearOtherDefaultProviders(entry.id.value);
        }
        await into(providerConfigs).insert(entry);
        await _ensureDefaultProvider();
      });

  Future<void> updateProviderConfig(String id, ProviderConfigsCompanion entry) =>
      transaction(() async {
        final current = await getProviderConfig(id);
        if (current == null) throw StateError('API Provider 已不存在');
        if (entry.isDefault.present && entry.isDefault.value) {
          await _clearOtherDefaultProviders(id);
        }
        await (update(providerConfigs)..where((t) => t.id.equals(id))).write(entry);
        if (current.isDefault && entry.isDefault.present && !entry.isDefault.value) {
          final replacement = await _providerPreference(exceptId: id).getSingleOrNull();
          await _setDefaultProvider(replacement?.id ?? id);
        } else {
          await _ensureDefaultProvider();
        }
      });

  Future<void> deleteProviderConfig(String id) => transaction(() async {
        await (delete(providerConfigs)..where((t) => t.id.equals(id))).go();
        await _ensureDefaultProvider();
      });

  Future<void> setDefaultProvider(String id) => transaction(() async {
        if (await getProviderConfig(id) != null) await _setDefaultProvider(id);
      });

  Future<void> _ensureDefaultProvider() async {
    final row = await _providerPreference().getSingleOrNull();
    if (row != null) await _setDefaultProvider(row.id);
  }

  Future<void> _setDefaultProvider(String id) async {
    await _clearOtherDefaultProviders(id);
    await (update(providerConfigs)
          ..where((t) => t.id.equals(id) & t.isDefault.equals(false)))
        .write(const ProviderConfigsCompanion(isDefault: Value(true)));
  }

  Future<void> _clearOtherDefaultProviders(String id) => (update(providerConfigs)
        ..where((t) => t.id.equals(id).not() & t.isDefault.equals(true)))
      .write(const ProviderConfigsCompanion(isDefault: Value(false)));

  Future<void> _createDefaultProviderIndex() => customStatement(
        'CREATE UNIQUE INDEX IF NOT EXISTS provider_configs_one_default '
        'ON provider_configs (is_default) WHERE is_default = 1',
      );

  // ---------------------------------------------------------------------
  // Sampling presets
  // ---------------------------------------------------------------------
  Stream<List<Preset>> watchPresets() =>
      (select(presets)..orderBy([(t) => OrderingTerm.asc(t.name)])).watch();

  Future<Preset?> getPreset(String id) =>
      (select(presets)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> insertPreset(PresetsCompanion entry) =>
      into(presets).insert(entry);

  Future<void> updatePreset(String id, PresetsCompanion entry) =>
      (update(presets)..where((t) => t.id.equals(id))).write(entry);

  Future<void> deletePreset(String id) =>
      (delete(presets)..where((t) => t.id.equals(id))).go();

  // ---------------------------------------------------------------------
  // Memory vectors (semantic recall)
  // ---------------------------------------------------------------------
  Future<void> upsertMemoryVector(MemoryVectorsCompanion entry) =>
      into(memoryVectors).insertOnConflictUpdate(entry);

  Future<MemoryVector?> getMemoryVector(String id) =>
      (select(memoryVectors)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<List<MemoryVector>> getMemoryVectors(
    String? characterId,
    String worldId,
    String kind,
  ) {
    final query = select(memoryVectors)
      ..where((t) {
        final cid = characterId == null
            ? t.characterId.isNull()
            : t.characterId.equals(characterId);
        return cid & t.worldId.equals(worldId) & t.kind.equals(kind);
      });
    return query.get();
  }

  Future<void> deleteMemoryVectors(
    String? characterId,
    String worldId,
    String kind,
  ) {
    final query = delete(memoryVectors)
      ..where((t) {
        final cid = characterId == null
            ? t.characterId.isNull()
            : t.characterId.equals(characterId);
        return cid & t.worldId.equals(worldId) & t.kind.equals(kind);
      });
    return query.go();
  }

  Future<void> deleteMemoryVectorsByIds(List<String> ids) {
    if (ids.isEmpty) return Future.value();
    return (delete(memoryVectors)..where((t) => t.id.isIn(ids))).go();
  }

  // ---------------------------------------------------------------------
  // Settings
  // ---------------------------------------------------------------------
  Future<String?> getSetting(String key) async {
    final row = await (select(settings)..where((t) => t.key.equals(key)))
        .getSingleOrNull();
    return row?.value;
  }

  Future<void> setSetting(String key, String value) => into(settings)
      .insertOnConflictUpdate(SettingsCompanion.insert(key: key, value: value));

  Stream<String?> watchSetting(String key) => (select(settings)
        ..where((t) => t.key.equals(key)))
      .watchSingleOrNull()
      .map((s) => s?.value);

  Stream<Session?> watchSession(String id) =>
      (select(sessions)..where((t) => t.id.equals(id))).watchSingleOrNull();
}

/// Session joined with its character name for list display.
class SessionWithCharacter {
  SessionWithCharacter({
    required this.session,
    required this.characterName,
    this.avatarPath,
    this.worldName,
  });

  final Session session;
  final String characterName;
  final String? avatarPath;
  final String? worldName;
}

/// Adaptation joined with its world name (null = the default adaptation).
class AdaptationWithWorld {
  AdaptationWithWorld({required this.adaptation, this.worldName});

  final CharacterAdaptation adaptation;
  final String? worldName;
}

/// Group member joined with its character.
class GroupMemberWithCharacter {
  GroupMemberWithCharacter({required this.member, required this.character});

  final GroupMember member;
  final Character character;
}
