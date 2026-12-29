import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../db/database.dart';
import '../storage/secure_storage.dart';
import '../utils/app_exception.dart';

/// Exports/imports all user data as a single JSON document, for backup and
/// restore. API keys live in secure storage and are intentionally excluded.
class BackupService {
  BackupService(this._db, {this._mediaRoot});

  final AppDatabase _db;
  final Directory? _mediaRoot;
  static const _format = 'paracosm-backup';
  static const _restoreMediaPrefix = 'restored_media_';
  static final _restoredFileName = RegExp(r'^\d+(\.[a-zA-Z0-9]{1,10})?$');

  Future<String> exportAll() async {
    final data = await _db.transaction(_snapshot);
    final media = <String, String>{};
    await _mapMediaPaths(data, (path) async {
      if (media.containsKey(path)) return path;
      final file = await _localMedia(path);
      if (file != null) media[path] = base64Encode(await file.readAsBytes());
      return path;
    });
    data['media'] = media;
    return jsonEncode(data);
  }

  Future<Map<String, dynamic>> _snapshot() async {
    final characters = await _db.select(_db.characters).get();
    final adaptations = await _db.select(_db.characterAdaptations).get();
    final worlds = await _db.select(_db.worlds).get();
    final sessions = await _db.select(_db.sessions).get();
    final messages = await _db.select(_db.messages).get();
    final stories = await _db.select(_db.stories).get();
    final storyNodes = await _db.select(_db.storyNodes).get();
    final storySaves = await _db.select(_db.storySaves).get();
    final groups = await _db.select(_db.groups).get();
    final groupMembers = await _db.select(_db.groupMembers).get();
    final groupMessages = await _db.select(_db.groupMessages).get();
    final pairRelations = await _db.select(_db.pairRelations).get();
    final sessionStates = await _db.select(_db.sessionStates).get();
    final characterRelations = await _db.select(_db.characterRelations).get();
    final characterAffinities = await _db.select(_db.characterAffinities).get();
    final characterMemories = await _db.select(_db.characterMemories).get();
    final providerConfigs = await _db.select(_db.providerConfigs).get();
    final worldbooks = await _db.select(_db.worldbooks).get();
    final characterWorldbooks = await _db.select(_db.characterWorldbooks).get();
    final worldWorldbooks = await _db.select(_db.worldWorldbooks).get();
    final groupWorldbooks = await _db.select(_db.groupWorldbooks).get();
    final storyWorldbooks = await _db.select(_db.storyWorldbooks).get();
    final groupWorlds = await _db.select(_db.groupWorlds).get();
    final storyWorlds = await _db.select(_db.storyWorlds).get();
    final presets = await _db.select(_db.presets).get();
    final settings = await _db.select(_db.settings).get();
    final groupMemories = await _db.select(_db.groupMemories).get();
    final systemPromptPresets = await _db.select(_db.systemPromptPresets).get();
    final characterSystemPrompts = await _db.select(_db.characterSystemPrompts).get();

    return {
      'format': _format,
      'version': 2,
      'characters': characters.map(_c).toList(),
      'adaptations': adaptations.map(_a).toList(),
      'worlds': worlds.map(_w).toList(),
      'sessions': sessions.map(_s).toList(),
      'messages': messages.map(_m).toList(),
      'stories': stories.map(_st).toList(),
      'storyNodes': storyNodes.map(_sn).toList(),
      'storySaves': storySaves.map(_ss).toList(),
      'groups': groups.map(_g).toList(),
      'groupMembers': groupMembers.map(_gm).toList(),
      'groupMessages': groupMessages.map(_gms).toList(),
      'pairRelations': pairRelations.map(_pr).toList(),
      'sessionStates': sessionStates.map(_sst).toList(),
      'characterRelations': characterRelations.map(_cr).toList(),
      'characterAffinities': characterAffinities.map(_ca).toList(),
      'characterMemories': characterMemories.map(_cm).toList(),
      'providerConfigs': providerConfigs.map(_pc).toList(),
      'worldbooks': worldbooks.map(_wb).toList(),
      'characterWorldbooks': characterWorldbooks.map(_cwb).toList(),
      'worldWorldbooks': worldWorldbooks.map(_wwb).toList(),
      'groupWorldbooks': groupWorldbooks.map(_gwb).toList(),
      'storyWorldbooks': storyWorldbooks.map(_swb).toList(),
      'groupWorlds': groupWorlds.map(_gw).toList(),
      'storyWorlds': storyWorlds.map(_sw).toList(),
      'presets': presets.map(_preset).toList(),
      'settings': settings.map(_setting).toList(),
      'groupMemories': groupMemories.map(_gmem).toList(),
      'systemPromptPresets': systemPromptPresets.map(_sp).toList(),
      'characterSystemPrompts': characterSystemPrompts.map(_csp).toList(),
    };
  }

  static const _legacyRequired = [
    'characters', 'adaptations', 'worlds', 'sessions', 'messages',
    'stories', 'storyNodes', 'storySaves', 'groups', 'groupMembers',
    'groupMessages', 'pairRelations', 'sessionStates', 'characterRelations',
    'characterAffinities', 'characterMemories', 'providerConfigs',
    'worldbooks', 'characterWorldbooks', 'worldWorldbooks', 'groupWorldbooks',
    'storyWorldbooks', 'groupWorlds', 'storyWorlds', 'presets', 'settings',
    'groupMemories',
  ];
  static const _presetTables = ['systemPromptPresets', 'characterSystemPrompts'];

  static Map<String, dynamic> _parseBackup(String json) {
    final Object? data;
    try {
      data = jsonDecode(json);
    } on FormatException {
      throw AppException('备份文件不是有效的 JSON');
    }
    if (data is! Map<String, dynamic>) throw AppException('备份文件格式无效');
    final version = data['version'];
    if (version is! int) throw AppException('无法识别备份格式或版本');
    final current = data['format'] == _format && version == 2;
    final legacy = !data.containsKey('format') && version == 1;
    if (!current && !legacy) throw AppException('无法识别备份格式或版本');
    for (final table in [..._legacyRequired, ..._presetTables]) {
      if (legacy && _presetTables.contains(table) && !data.containsKey(table)) {
        continue;
      }
      final rows = data[table];
      if (rows is! List || rows.any((row) => row is! Map<String, dynamic>)) {
        throw AppException('备份中的 $table 数据无效');
      }
    }
    final media = data['media'];
    if (current && (media is! Map<String, dynamic> ||
        media.values.any((value) => value is! String))) {
      throw AppException('备份中的媒体数据无效');
    }
    return data;
  }

  static void validate(String json) => _parseBackup(json);

  /// Runs before the app accepts restores or other media writes.
  Future<void> cleanupInterruptedRestoreMedia() async {
    final root = _mediaRoot;
    if (root == null || !await root.exists()) return;
    final resolvedRoot = Directory(await root.resolveSymbolicLinks());
    final candidates = <String, Directory>{};
    await for (final entry in resolvedRoot.list(followLinks: false)) {
      if (entry is Directory &&
          p.basename(entry.path).startsWith(_restoreMediaPrefix)) {
        candidates[entry.path] = entry;
      }
    }
    if (candidates.isEmpty) return;

    final livePaths = await _db.transaction(() async {
      final paths = await _db.customSelect('''
        SELECT avatar_path AS path FROM characters
        UNION ALL SELECT avatar_path FROM groups
        UNION ALL SELECT cover_path FROM stories
        UNION ALL SELECT content FROM messages WHERE type IN ('image', 'file')
      ''').get();
      final galleries = await _db.customSelect('''
        SELECT image_gallery_json FROM characters
        WHERE image_gallery_json IS NOT NULL AND image_gallery_json != ''
      ''').get();
      final live = <String>[
        for (final row in paths)
          if (row.readNullable<String>('path') case final String path) path,
      ];
      for (final row in galleries) {
        try {
          final decoded = jsonDecode(row.read<String>('image_gallery_json'));
          if (decoded is List) {
            for (final entry in decoded) {
              if (entry is Map && entry['path'] is String) {
                live.add(entry['path'] as String);
              }
            }
          }
        } catch (_) {
          // Ignore malformed legacy gallery JSON during startup cleanup.
        }
      }
      return live;
    });
    for (final path in livePaths) {
      if (!p.isAbsolute(path)) continue;
      final absolute = p.normalize(path);
      final relative = p.relative(absolute, from: root.absolute.path);
      if (p.isWithin(root.absolute.path, absolute)) {
        candidates.remove(p.join(resolvedRoot.path, p.split(relative).first));
      }
      if (p.isWithin(resolvedRoot.path, absolute)) {
        candidates.remove(p.join(
          resolvedRoot.path,
          p.split(p.relative(absolute, from: resolvedRoot.path)).first,
        ));
      }
      final file = File(absolute);
      if (await file.exists()) {
        final resolved = await file.resolveSymbolicLinks();
        if (p.isWithin(resolvedRoot.path, resolved)) {
          candidates.remove(p.join(
            resolvedRoot.path,
            p.split(p.relative(resolved, from: resolvedRoot.path)).first,
          ));
        }
      }
    }
    for (final directory in candidates.values) {
      final entries = await directory.list(followLinks: false).toList();
      if (!entries.every((entry) =>
          entry is File && _restoredFileName.hasMatch(p.basename(entry.path)))) {
        continue;
      }
      for (final entry in entries) {
        await entry.delete();
      }
      await directory.delete();
    }
  }

  Future<void> importAll(String json) async {
    final data = _parseBackup(json);
    final media = data['version'] == 2
        ? data['media'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final restored = <String, String?>{};
    Directory? staged;
    try {
      await _mapMediaPaths(data, (path) async {
        if (restored.containsKey(path)) return restored[path];
        final encoded = media[path];
        if (encoded != null && encoded is! String) {
          throw AppException('备份中的媒体数据无效');
        }
        final root = _mediaRoot;
        if (encoded is String && root != null) {
          await root.create(recursive: true);
          final dir = staged ??= await root.createTemp(_restoreMediaPrefix);
          final suffix = p.extension(path);
          final extension = RegExp(r'^\.[a-zA-Z0-9]{1,10}$').hasMatch(suffix)
              ? suffix
              : '';
          final dest = File(p.join(dir.path, '${restored.length}$extension'));
          final List<int> bytes;
          try {
            bytes = base64Decode(encoded);
          } on FormatException {
            throw AppException('备份中的媒体数据损坏');
          }
          await dest.writeAsBytes(bytes, flush: true);
          return restored[path] = dest.path;
        }
        return restored[path] = (await _localMedia(path))?.path;
      });
      await _replaceDatabase(data);
    } catch (_) {
      if (staged != null) {
        try {
          await staged!.delete(recursive: true);
        } on FileSystemException {
          // Preserve the restore error if staging cleanup also fails.
        }
      }
      rethrow;
    }
  }

  Future<void> _replaceDatabase(Map<String, dynamic> data) async {
    await _db.transaction(() async {
      final providers = {
        for (final row in await _db.select(_db.providerConfigs).get()) row.id: row,
      };
      // Delete children first (FK cascade would also work, but be explicit).
      await _db.delete(_db.groupWorlds).go();
      await _db.delete(_db.storyWorlds).go();
      await _db.delete(_db.groupWorldbooks).go();
      await _db.delete(_db.storyWorldbooks).go();
      await _db.delete(_db.worldWorldbooks).go();
      await _db.delete(_db.characterWorldbooks).go();
      await _db.delete(_db.worldbooks).go();
      await _db.delete(_db.characterSystemPrompts).go();
      await _db.delete(_db.systemPromptPresets).go();
      await _db.delete(_db.pairRelations).go();
      await _db.delete(_db.groupMessages).go();
      await _db.delete(_db.groupMembers).go();
      await _db.delete(_db.groupMemories).go();
      await _db.delete(_db.groups).go();
      await _db.delete(_db.storySaves).go();
      await _db.delete(_db.storyNodes).go();
      await _db.delete(_db.stories).go();
      await _db.delete(_db.messages).go();
      await _db.delete(_db.memoryVectors).go();
      await _db.delete(_db.sessionStates).go();
      await _db.delete(_db.sessions).go();
      await _db.delete(_db.characterRelations).go();
      await _db.delete(_db.characterAffinities).go();
      await _db.delete(_db.characterMemories).go();
      await _db.delete(_db.characterAdaptations).go();
      await _db.delete(_db.characters).go();
      await _db.delete(_db.worlds).go();
      await _db.delete(_db.presets).go();
      await _db.delete(_db.settings).go();
      await _db.delete(_db.providerConfigs).go();

      await _insertAll(data, providers);
      _db.invalidatePendingWrites();
    });
  }

  Future<void> _insertAll(
    Map<String, dynamic> data,
    Map<String, ProviderConfig> existingProviders,
  ) async {
    for (final e in _list(data, 'characters')) {
      await _db.into(_db.characters).insert(CharactersCompanion.insert(
        id: e['id'], name: e['name'], corePersonaJson: e['corePersonaJson'],
        worldbookJson: Value(e['worldbookJson'] as String?),
        avatarPath: Value(e['avatarPath'] as String?), tags: Value(e['tags']),
        sourceType: e['sourceType'], sourcePath: Value(e['sourcePath'] as String?),
        pinnedAt: Value(e['pinnedAt'] as int?), createdAt: e['createdAt'],
        builtInKey: Value(e['builtInKey'] as String?),
        virtualAge: Value(e['virtualAge'] as String?),
        realAge: Value(e['realAge'] as String?),
        imageGalleryJson: Value(e['imageGalleryJson'] as String?),
        updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'adaptations')) {
      await _db.into(_db.characterAdaptations).insert(CharacterAdaptationsCompanion.insert(
        id: e['id'], characterId: e['characterId'], worldId: Value(e['worldId']),
        adaptationJson: e['adaptationJson'], createdAt: e['createdAt'], updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'worlds')) {
      await _db.into(_db.worlds).insert(WorldsCompanion.insert(
        id: e['id'], name: e['name'], description: Value(e['description'] as String?),
        rulesJson: Value(e['rulesJson']), worldbookJson: Value(e['worldbookJson']),
        initialStateJson: Value(e['initialStateJson']), npcPoolJson: Value(e['npcPoolJson']),
        createdAt: e['createdAt'], updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'worldbooks')) {
      await _db.into(_db.worldbooks).insert(WorldbooksCompanion.insert(
        id: e['id'], name: e['name'], description: Value(e['description']),
        bookJson: Value(e['bookJson']), sourceType: Value(e['sourceType']),
        sourcePath: Value(e['sourcePath'] as String?),
        createdAt: e['createdAt'], updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'systemPromptPresets')) {
      await _db.into(_db.systemPromptPresets).insert(SystemPromptPresetsCompanion.insert(
        id: e['id'], name: e['name'], content: e['content'],
        description: Value(e['description']),
        createdAt: e['createdAt'], updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'sessions')) {
      await _db.into(_db.sessions).insert(SessionsCompanion.insert(
        id: e['id'], characterId: e['characterId'], worldId: Value(e['worldId'] as String?),
        adaptationId: Value(e['adaptationId'] as String?), title: Value(e['title'] as String?),
        persona: Value(e['persona'] as String?), memoryEnabled: Value(e['memoryEnabled']),
        contextWindowLimit: Value(e['contextWindowLimit'] as String?),
        providerId: Value(e['providerId'] as String?),
        temperature: Value((e['temperature'] as num?)?.toDouble()),
        topP: Value((e['topP'] as num?)?.toDouble()),
        maxTokens: Value(e['maxTokens'] as int?),
        presencePenalty: Value((e['presencePenalty'] as num?)?.toDouble()),
        frequencyPenalty: Value((e['frequencyPenalty'] as num?)?.toDouble()),
        worldbookIdsJson: Value(e['worldbookIdsJson'] as String?),
        totalPromptTokens: Value(e['totalPromptTokens'] as int?),
        totalCompletionTokens: Value(e['totalCompletionTokens'] as int?),
        bubbleUserColor: Value(e['bubbleUserColor'] as String?),
        bubbleAssistantColor: Value(e['bubbleAssistantColor'] as String?),
        userTextColor: Value(e['userTextColor'] as String?),
        assistantTextColor: Value(e['assistantTextColor'] as String?),
        createdAt: e['createdAt'], updatedAt: e['updatedAt'], lastMessageAt: e['lastMessageAt'],
      ));
    }
    for (final e in _list(data, 'messages')) {
      await _db.into(_db.messages).insert(MessagesCompanion.insert(
        id: e['id'], sessionId: e['sessionId'], role: e['role'], content: e['content'],
        orderIndex: e['orderIndex'], timestamp: e['timestamp'], metadata: Value(e['metadata']),
        type: Value(e['type'] as String?),
        visibleToAi: Value(e['visibleToAi'] as bool? ?? true),
      ));
    }
    for (final e in _list(data, 'sessionStates')) {
      await _db.into(_db.sessionStates).insert(SessionStatesCompanion.insert(
        sessionId: e['sessionId'], stateJson: Value(e['stateJson']), summaryText: Value(e['summaryText']),
        summaryIndex: Value(e['summaryIndex']), updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'characterRelations')) {
      await _db.into(_db.characterRelations).insert(CharacterRelationsCompanion.insert(
        characterId: e['characterId'], worldId: Value(e['worldId'] as String? ?? ''),
        relationJson: Value(e['relationJson']), updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'characterAffinities')) {
      await _db.into(_db.characterAffinities).insert(CharacterAffinitiesCompanion.insert(
        characterId: e['characterId'], worldId: Value(e['worldId'] as String? ?? ''),
        affinityJson: Value(e['affinityJson']), updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'characterMemories')) {
      await _db.into(_db.characterMemories).insert(CharacterMemoriesCompanion.insert(
        characterId: e['characterId'], worldId: Value(e['worldId'] as String? ?? ''),
        stateJson: Value(e['stateJson']), summaryText: Value(e['summaryText']),
        updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'stories')) {
      await _db.into(_db.stories).insert(StoriesCompanion.insert(
        id: e['id'], name: e['name'], description: Value(e['description']),
        characterId: Value(e['characterId'] as String?), worldId: Value(e['worldId'] as String?),
        coverPath: Value(e['coverPath'] as String?),
        currentNodeId: Value(e['currentNodeId'] as String?),
        createdAt: e['createdAt'], updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'storyNodes')) {
      await _db.into(_db.storyNodes).insert(StoryNodesCompanion.insert(
        id: e['id'], storyId: e['storyId'], parentId: Value(e['parentId'] as String?),
        narrative: e['narrative'], choicesJson: Value(e['choicesJson']),
        chosenIndex: Value(e['chosenIndex'] as int?), depth: Value(e['depth']), createdAt: e['createdAt'],
      ));
    }
    for (final e in _list(data, 'storySaves')) {
      await _db.into(_db.storySaves).insert(StorySavesCompanion.insert(
        id: e['id'], storyId: e['storyId'], label: e['label'],
        currentNodeId: Value(e['currentNodeId'] as String?),
        isQuick: Value(e['isQuick']), savedAt: e['savedAt'],
      ));
    }
    for (final e in _list(data, 'groups')) {
      await _db.into(_db.groups).insert(GroupsCompanion.insert(
        id: e['id'], name: e['name'], worldId: Value(e['worldId'] as String?),
        avatarPath: Value(e['avatarPath'] as String?),
        speakMode: Value(e['speakMode']), memoryEnabled: Value(e['memoryEnabled'] as bool? ?? true),
        autoSpeakJson: Value(e['autoSpeakJson'] as String?),
        providerId: Value(e['providerId'] as String?),
        temperature: Value((e['temperature'] as num?)?.toDouble()),
        topP: Value((e['topP'] as num?)?.toDouble()),
        maxTokens: Value(e['maxTokens'] as int?),
        presencePenalty: Value((e['presencePenalty'] as num?)?.toDouble()),
        frequencyPenalty: Value((e['frequencyPenalty'] as num?)?.toDouble()),
        createdAt: e['createdAt'], updatedAt: e['updatedAt'], lastMessageAt: e['lastMessageAt'],
      ));
    }
    for (final e in _list(data, 'groupMemories')) {
      await _db.into(_db.groupMemories).insert(GroupMemoriesCompanion.insert(
        groupId: e['groupId'], stateJson: Value(e['stateJson']),
        summaryText: Value(e['summaryText']), summaryIndex: Value(e['summaryIndex']),
        updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'groupMembers')) {
      await _db.into(_db.groupMembers).insert(GroupMembersCompanion.insert(
        id: e['id'], groupId: e['groupId'], characterId: e['characterId'], joinOrder: e['joinOrder'],
      ));
    }
    for (final e in _list(data, 'groupMessages')) {
      await _db.into(_db.groupMessages).insert(GroupMessagesCompanion.insert(
        id: e['id'], groupId: e['groupId'],
        speakerCharacterId: Value(e['speakerCharacterId'] as String?),
        role: e['role'], content: e['content'], orderIndex: e['orderIndex'], timestamp: e['timestamp'],
        type: Value(e['type'] as String?),
        visibleToAi: Value(e['visibleToAi'] as bool? ?? true),
      ));
    }
    for (final e in _list(data, 'pairRelations')) {
      await _db.into(_db.pairRelations).insert(PairRelationsCompanion.insert(
        id: e['id'], groupId: e['groupId'], charA: e['charA'], charB: e['charB'],
        relationJson: Value(e['relationJson']), updatedAt: e['updatedAt'],
      ));
    }
    final providers = _list(data, 'providerConfigs').toList();
    if (providers.any((provider) => provider['isDefault'] is! bool)) {
      throw AppException('备份中的默认 Provider 设置无效');
    }
    providers.sort((a, b) {
        final defaults = (a['isDefault'] as bool ? 0 : 1)
            .compareTo(b['isDefault'] as bool ? 0 : 1);
        if (defaults != 0) return defaults;
        final updated = (b['updatedAt'] as int).compareTo(a['updatedAt'] as int);
        if (updated != 0) return updated;
        final created = (b['createdAt'] as int).compareTo(a['createdAt'] as int);
        if (created != 0) return created;
        return (a['id'] as String).compareTo(b['id'] as String);
    });
    final defaultId = providers.isEmpty ? null : providers.first['id'];
    for (final e in providers) {
      final existing = existingProviders[e['id']];
      final keyRef = existing != null &&
          existing.baseUrl == e['baseUrl'] &&
          existing.type == e['type']
          ? SecureKeyStore.boundProviderKey(existing.id, existing.apiKeyRef)
          : null;
      await _db.into(_db.providerConfigs).insert(ProviderConfigsCompanion.insert(
        id: e['id'], name: e['name'], type: e['type'], baseUrl: e['baseUrl'],
        model: e['model'],
        apiKeyRef: Value(keyRef ?? SecureKeyStore.unboundProviderKey),
        extraParamsJson: Value(e['extraParamsJson']),
        memoryModel: Value(e['memoryModel'] as String?),
        embeddingModel: Value(e['embeddingModel'] as String?),
        contextWindowLimit: Value(e['contextWindowLimit'] as int?),
        isDefault: Value(e['id'] == defaultId),
        createdAt: e['createdAt'], updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'presets')) {
      await _db.into(_db.presets).insert(PresetsCompanion.insert(
        id: e['id'], name: e['name'], providerId: Value(e['providerId'] as String?),
        temperature: Value((e['temperature'] as num?)?.toDouble()),
        topP: Value((e['topP'] as num?)?.toDouble()),
        maxTokens: Value(e['maxTokens'] as int?),
        presencePenalty: Value((e['presencePenalty'] as num?)?.toDouble()),
        frequencyPenalty: Value((e['frequencyPenalty'] as num?)?.toDouble()),
        createdAt: e['createdAt'], updatedAt: e['updatedAt'],
      ));
    }
    for (final e in _list(data, 'settings')) {
      await _db.into(_db.settings).insert(SettingsCompanion.insert(
        key: e['key'], value: e['value'],
      ));
    }
    for (final e in _list(data, 'characterWorldbooks')) {
      await _db.into(_db.characterWorldbooks).insert(CharacterWorldbooksCompanion.insert(
        characterId: e['characterId'], worldbookId: e['worldbookId'], createdAt: e['createdAt'],
      ));
    }
    for (final e in _list(data, 'characterSystemPrompts')) {
      await _db.into(_db.characterSystemPrompts).insert(CharacterSystemPromptsCompanion.insert(
        characterId: e['characterId'], presetId: e['presetId'], createdAt: e['createdAt'],
      ));
    }
    for (final e in _list(data, 'worldWorldbooks')) {
      await _db.into(_db.worldWorldbooks).insert(WorldWorldbooksCompanion.insert(
        worldId: e['worldId'], worldbookId: e['worldbookId'], createdAt: e['createdAt'],
      ));
    }
    for (final e in _list(data, 'groupWorldbooks')) {
      await _db.into(_db.groupWorldbooks).insert(GroupWorldbooksCompanion.insert(
        groupId: e['groupId'], worldbookId: e['worldbookId'], createdAt: e['createdAt'],
      ));
    }
    for (final e in _list(data, 'storyWorldbooks')) {
      await _db.into(_db.storyWorldbooks).insert(StoryWorldbooksCompanion.insert(
        storyId: e['storyId'], worldbookId: e['worldbookId'], createdAt: e['createdAt'],
      ));
    }
    for (final e in _list(data, 'groupWorlds')) {
      await _db.into(_db.groupWorlds).insert(GroupWorldsCompanion.insert(
        groupId: e['groupId'], worldId: e['worldId'], createdAt: e['createdAt'],
      ));
    }
    for (final e in _list(data, 'storyWorlds')) {
      await _db.into(_db.storyWorlds).insert(StoryWorldsCompanion.insert(
        storyId: e['storyId'], worldId: e['worldId'], createdAt: e['createdAt'],
      ));
    }
  }

  List<Map<String, dynamic>> _list(Map<String, dynamic> data, String key) {
    final v = data[key];
    if (v is! List) return const [];
    return v.cast<Map<String, dynamic>>();
  }

  Future<File?> _localMedia(String path) async {
    final root = _mediaRoot;
    if (root == null || !p.isAbsolute(path)) return null;
    final file = File(path);
    if (!p.isWithin(root.absolute.path, file.absolute.path) ||
        !await file.exists()) {
      return null;
    }
    final resolved = await file.resolveSymbolicLinks();
    final resolvedRoot = await root.resolveSymbolicLinks();
    return p.isWithin(resolvedRoot, resolved) ? File(resolved) : null;
  }

  Future<void> _mapMediaPaths(
    Map<String, dynamic> data,
    Future<String?> Function(String path) convert,
  ) async {
    for (final (table, column) in [
      ('characters', 'avatarPath'), ('groups', 'avatarPath'),
      ('stories', 'coverPath'),
    ]) {
      for (final row in _list(data, table)) {
        final path = row[column] as String?;
        if (path != null && path.isNotEmpty) row[column] = await convert(path);
      }
    }
    for (final row in _list(data, 'characters')) {
      final gallery = row['imageGalleryJson'] as String?;
      if (gallery == null || gallery.isEmpty) continue;
      try {
        final decoded = jsonDecode(gallery);
        if (decoded is! List) continue;
        final entries = <Map<String, dynamic>>[];
        for (final item in decoded) {
          if (item is! Map) continue;
          final entry = Map<String, dynamic>.from(item);
          final path = entry['path'] as String?;
          if (path != null && path.isNotEmpty) {
            entry['path'] = await convert(path);
          }
          entries.add(entry);
        }
        row['imageGalleryJson'] = jsonEncode(entries);
      } catch (_) {
        // Ignore malformed legacy gallery JSON rather than aborting restore.
      }
    }
    for (final row in _list(data, 'messages')) {
      if (row['type'] == 'image' || row['type'] == 'file') {
        row['content'] = await convert(row['content'] as String) ?? '';
      }
    }
  }

  // --- serializers ---
  Map<String, dynamic> _c(Character c) => {
        'id': c.id, 'name': c.name, 'corePersonaJson': c.corePersonaJson,
        'worldbookJson': c.worldbookJson, 'avatarPath': c.avatarPath,
        'tags': c.tags, 'sourceType': c.sourceType, 'sourcePath': c.sourcePath,
        'createdAt': c.createdAt, 'updatedAt': c.updatedAt, 'pinnedAt': c.pinnedAt,
        'builtInKey': c.builtInKey, 'virtualAge': c.virtualAge, 'realAge': c.realAge,
        'imageGalleryJson': c.imageGalleryJson,
      };
  Map<String, dynamic> _a(CharacterAdaptation a) => {
        'id': a.id, 'characterId': a.characterId, 'worldId': a.worldId,
        'adaptationJson': a.adaptationJson, 'createdAt': a.createdAt, 'updatedAt': a.updatedAt,
      };
  Map<String, dynamic> _w(World w) => {
        'id': w.id, 'name': w.name, 'description': w.description,
        'rulesJson': w.rulesJson, 'worldbookJson': w.worldbookJson,
        'initialStateJson': w.initialStateJson, 'npcPoolJson': w.npcPoolJson,
        'createdAt': w.createdAt, 'updatedAt': w.updatedAt,
      };
  Map<String, dynamic> _s(Session s) => {
        'id': s.id, 'characterId': s.characterId, 'worldId': s.worldId,
        'adaptationId': s.adaptationId, 'title': s.title, 'persona': s.persona,
        'memoryEnabled': s.memoryEnabled, 'contextWindowLimit': s.contextWindowLimit,
        'providerId': s.providerId, 'temperature': s.temperature, 'topP': s.topP,
        'maxTokens': s.maxTokens, 'presencePenalty': s.presencePenalty,
        'frequencyPenalty': s.frequencyPenalty,
        'worldbookIdsJson': s.worldbookIdsJson,
        'totalPromptTokens': s.totalPromptTokens,
        'totalCompletionTokens': s.totalCompletionTokens,
        'bubbleUserColor': s.bubbleUserColor,
        'bubbleAssistantColor': s.bubbleAssistantColor,
        'userTextColor': s.userTextColor,
        'assistantTextColor': s.assistantTextColor,
        'createdAt': s.createdAt, 'updatedAt': s.updatedAt, 'lastMessageAt': s.lastMessageAt,
      };
  Map<String, dynamic> _m(Message m) => {
        'id': m.id, 'sessionId': m.sessionId, 'role': m.role, 'content': m.content,
        'orderIndex': m.orderIndex, 'timestamp': m.timestamp, 'metadata': m.metadata,
        'type': m.type, 'visibleToAi': m.visibleToAi,
      };
  Map<String, dynamic> _st(Story s) => {
        'id': s.id, 'name': s.name, 'description': s.description,
        'characterId': s.characterId, 'worldId': s.worldId, 'coverPath': s.coverPath,
        'currentNodeId': s.currentNodeId, 'createdAt': s.createdAt, 'updatedAt': s.updatedAt,
      };
  Map<String, dynamic> _sn(StoryNode n) => {
        'id': n.id, 'storyId': n.storyId, 'parentId': n.parentId, 'narrative': n.narrative,
        'choicesJson': n.choicesJson, 'chosenIndex': n.chosenIndex,
        'depth': n.depth, 'createdAt': n.createdAt,
      };
  Map<String, dynamic> _ss(StorySave s) => {
        'id': s.id, 'storyId': s.storyId, 'label': s.label,
        'currentNodeId': s.currentNodeId, 'isQuick': s.isQuick, 'savedAt': s.savedAt,
      };
  Map<String, dynamic> _g(Group g) => {
        'id': g.id, 'name': g.name, 'worldId': g.worldId, 'avatarPath': g.avatarPath,
        'speakMode': g.speakMode, 'memoryEnabled': g.memoryEnabled,
        'autoSpeakJson': g.autoSpeakJson,
        'providerId': g.providerId, 'temperature': g.temperature, 'topP': g.topP,
        'maxTokens': g.maxTokens, 'presencePenalty': g.presencePenalty,
        'frequencyPenalty': g.frequencyPenalty,
        'createdAt': g.createdAt, 'updatedAt': g.updatedAt, 'lastMessageAt': g.lastMessageAt,
      };
  Map<String, dynamic> _gm(GroupMember m) => {
        'id': m.id, 'groupId': m.groupId, 'characterId': m.characterId, 'joinOrder': m.joinOrder,
      };
  Map<String, dynamic> _gms(GroupMessage m) => {
        'id': m.id, 'groupId': m.groupId, 'speakerCharacterId': m.speakerCharacterId,
        'role': m.role, 'content': m.content, 'orderIndex': m.orderIndex, 'timestamp': m.timestamp,
        'type': m.type, 'visibleToAi': m.visibleToAi,
      };
  Map<String, dynamic> _pr(PairRelation p) => {
        'id': p.id, 'groupId': p.groupId, 'charA': p.charA, 'charB': p.charB,
        'relationJson': p.relationJson, 'updatedAt': p.updatedAt,
      };
  Map<String, dynamic> _sst(SessionState s) => {
        'sessionId': s.sessionId, 'stateJson': s.stateJson, 'summaryText': s.summaryText,
        'summaryIndex': s.summaryIndex, 'updatedAt': s.updatedAt,
      };
  Map<String, dynamic> _cr(CharacterRelation r) => {
        'characterId': r.characterId, 'worldId': r.worldId,
        'relationJson': r.relationJson, 'updatedAt': r.updatedAt,
      };
  Map<String, dynamic> _ca(CharacterAffinity a) => {
        'characterId': a.characterId, 'worldId': a.worldId,
        'affinityJson': a.affinityJson, 'updatedAt': a.updatedAt,
      };
  Map<String, dynamic> _cm(CharacterMemory m) => {
        'characterId': m.characterId, 'worldId': m.worldId,
        'stateJson': m.stateJson, 'summaryText': m.summaryText, 'updatedAt': m.updatedAt,
      };
  Map<String, dynamic> _pc(ProviderConfig p) => {
        'id': p.id, 'name': p.name, 'type': p.type, 'baseUrl': p.baseUrl,
        'model': p.model, 'extraParamsJson': p.extraParamsJson,
        'memoryModel': p.memoryModel, 'embeddingModel': p.embeddingModel,
        'isDefault': p.isDefault,
        'contextWindowLimit': p.contextWindowLimit,
        'createdAt': p.createdAt, 'updatedAt': p.updatedAt,
      };
  Map<String, dynamic> _wb(Worldbook b) => {
        'id': b.id, 'name': b.name, 'description': b.description,
        'bookJson': b.bookJson, 'sourceType': b.sourceType, 'sourcePath': b.sourcePath,
        'createdAt': b.createdAt, 'updatedAt': b.updatedAt,
      };
  Map<String, dynamic> _cwb(CharacterWorldbook r) => {
        'characterId': r.characterId, 'worldbookId': r.worldbookId, 'createdAt': r.createdAt,
      };
  Map<String, dynamic> _sp(SystemPromptPreset p) => {
        'id': p.id, 'name': p.name, 'content': p.content,
        'description': p.description,
        'createdAt': p.createdAt, 'updatedAt': p.updatedAt,
      };
  Map<String, dynamic> _csp(CharacterSystemPrompt r) => {
        'characterId': r.characterId, 'presetId': r.presetId, 'createdAt': r.createdAt,
      };
  Map<String, dynamic> _wwb(WorldWorldbook r) => {
        'worldId': r.worldId, 'worldbookId': r.worldbookId, 'createdAt': r.createdAt,
      };
  Map<String, dynamic> _gwb(GroupWorldbook r) => {
        'groupId': r.groupId, 'worldbookId': r.worldbookId, 'createdAt': r.createdAt,
      };
  Map<String, dynamic> _swb(StoryWorldbook r) => {
        'storyId': r.storyId, 'worldbookId': r.worldbookId, 'createdAt': r.createdAt,
      };
  Map<String, dynamic> _gw(GroupWorld r) => {
        'groupId': r.groupId, 'worldId': r.worldId, 'createdAt': r.createdAt,
      };
  Map<String, dynamic> _sw(StoryWorld r) => {
        'storyId': r.storyId, 'worldId': r.worldId, 'createdAt': r.createdAt,
      };
  Map<String, dynamic> _preset(Preset p) => {
        'id': p.id, 'name': p.name, 'providerId': p.providerId,
        'temperature': p.temperature, 'topP': p.topP, 'maxTokens': p.maxTokens,
        'presencePenalty': p.presencePenalty, 'frequencyPenalty': p.frequencyPenalty,
        'createdAt': p.createdAt, 'updatedAt': p.updatedAt,
      };
  Map<String, dynamic> _setting(Setting s) => {
        'key': s.key, 'value': s.value,
      };
  Map<String, dynamic> _gmem(GroupMemory m) => {
        'groupId': m.groupId, 'stateJson': m.stateJson, 'summaryText': m.summaryText,
        'summaryIndex': m.summaryIndex, 'updatedAt': m.updatedAt,
      };
}
