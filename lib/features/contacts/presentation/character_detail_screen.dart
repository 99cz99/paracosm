import 'dart:convert';

import 'package:drift/drift.dart' hide Column;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/db/database.dart';
import '../../../core/import/character_exporter.dart';
import '../../../core/network/llm/provider_factory.dart';
import '../../../core/network/llm/translator.dart';
import '../../../core/providers/db_providers.dart';
import '../../../core/providers/llm_providers.dart';
import '../../../core/utils/dialogs.dart';
import '../../../core/utils/multi_select_sheet.dart';
import '../../../core/world/world_context.dart';
import '../../chat/data/session_repository.dart';
import '../data/character_repository.dart';
import 'contacts_providers.dart';
import 'translation_controller.dart';
import 'widgets/avatar_crop_screen.dart';
import 'widgets/character_avatar.dart';
import 'widgets/expandable_section.dart';

class CharacterDetailScreen extends ConsumerWidget {
  const CharacterDetailScreen({super.key, required this.characterId});

  final String characterId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final characterAsync = ref.watch(characterProvider(characterId));

    return Scaffold(
      appBar: AppBar(
        title: const Text('角色详情'),
        actions: [
          IconButton(
            icon: const Icon(Icons.ios_share),
            tooltip: '导出',
            onPressed: () => _export(context, ref),
          ),
          IconButton(
            icon: const Icon(Icons.edit),
            tooltip: '编辑',
            onPressed: () => context.push('/contacts/$characterId/edit'),
          ),
        ],
      ),
      body: characterAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('加载失败：$e')),
        data: (character) {
          if (character == null) return const Center(child: Text('角色不存在'));
          return _build(context, ref, character);
        },
      ),
    );
  }

  Widget _build(BuildContext context, WidgetRef ref, Character c) {
    final core = _decode(c.corePersonaJson);
    final tags = _decodeTags(c.tags);
    final translateProgress = ref.watch(translationControllerProvider)[c.id];

    final persona = <Widget>[
      ..._section(context, '角色设定', core['description']),
      ..._section(context, '性格', core['personality']),
      ..._section(context, '场景', core['scenario']),
      ..._section(context, '虚拟年龄', c.virtualAge),
      ..._section(context, '真实年龄', c.realAge),
      ..._section(context, '开场白', core['first_mes']),
      ..._section(context, '对话示例', core['mes_example']),
      ..._section(context, '系统提示', core['system_prompt']),
      ..._section(context, '备注', core['creator_notes']),
      ..._section(context, '昵称', core['nickname']),
      ..._section(context, '后置指令', core['post_history_instructions']),
      ..._sectionList(context, '备选开场白', core['alternate_greetings']),
    ];
    final reference = _buildReference(context, c);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Center(
          child: Column(
            children: [
              GestureDetector(
                onTap: () => _changeAvatar(context, ref, c),
                child: Stack(
                  alignment: Alignment.bottomRight,
                  children: [
                    CharacterAvatar(
                      name: c.name,
                      avatarPath: c.avatarPath,
                      radius: 52,
                    ),
                    CircleAvatar(
                      radius: 16,
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      child: const Icon(
                        Icons.camera_alt,
                        size: 16,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(c.name, style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 8),
              if (tags.isNotEmpty)
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final t in tags)
                      Chip(
                        label: Text(t),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: () => _startChat(context, ref),
          icon: const Icon(Icons.chat),
          label: const Text('开始聊天'),
        ),
        if (_hasEnglishGreetings(core)) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => _startTranslate(context, ref, c),
            icon: const Icon(Icons.translate),
            label: const Text('翻译开场白为中文'),
          ),
          if (translateProgress?.running == true) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: translateProgress!.total == 0
                  ? null
                  : translateProgress.done / translateProgress.total,
            ),
            const SizedBox(height: 4),
            Text('翻译中 ${translateProgress.done} / ${translateProgress.total}',
                style: Theme.of(context).textTheme.bodySmall),
          ],
          if (translateProgress?.error != null) ...[
            const SizedBox(height: 8),
            Text(
              '翻译失败：${translateProgress!.error}',
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 12,
              ),
            ),
          ],
        ],
        if (_hasEnglishWorldbookKeys(c)) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => _translateWorldbookKeys(context, ref, c),
            icon: const Icon(Icons.translate),
            label: const Text('翻译世界书关键词为中文'),
          ),
        ],
        const SizedBox(height: 20),
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          elevation: 0,
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            leading:
                Icon(Icons.public, color: Theme.of(context).colorScheme.primary),
            title: Text('世界适配', style: Theme.of(context).textTheme.titleMedium),
            subtitle: const Text(
              '此角色在该世界中的语气/人设/关系设定（仅本角色单聊生效）；世界的背景/规则/开局状态在「异世界」里维护。',
              style: TextStyle(fontSize: 12),
            ),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: _buildAdaptations(context, ref),
              ),
            ],
          ),
        ),
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          elevation: 0,
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            leading:
                Icon(Icons.menu_book, color: Theme.of(context).colorScheme.primary),
            title: Text('世界书', style: Theme.of(context).textTheme.titleMedium),
            subtitle: const Text(
              '绑定世界书（lorebook），命中关键词时注入上下文；也可在「异世界」里导入。',
              style: TextStyle(fontSize: 12),
            ),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: _buildWorldbooks(context, ref),
              ),
            ],
          ),
        ),
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          elevation: 0,
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            leading:
                Icon(Icons.article_outlined, color: Theme.of(context).colorScheme.primary),
            title: Text('系统提示词预设', style: Theme.of(context).textTheme.titleMedium),
            subtitle: const Text(
              '绑定的提示词会注入该角色的 system prompt。',
              style: TextStyle(fontSize: 12),
            ),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: _buildSystemPrompts(context, ref),
              ),
            ],
          ),
        ),
        if (persona.isNotEmpty)
          _sectionCard(
            context,
            title: '角色信息',
            icon: Icons.badge_outlined,
            children: persona,
          ),
        if (reference.isNotEmpty)
          _sectionCard(
            context,
            title: '参考资料',
            icon: Icons.menu_book_outlined,
            children: reference,
          ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => _delete(context, ref, c),
          icon: const Icon(Icons.delete_outline),
          label: const Text('删除角色'),
          style: OutlinedButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.error,
          ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _sectionCard(
    BuildContext context, {
    required String title,
    IconData? icon,
    required List<Widget> children,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 18, color: scheme.primary),
                  const SizedBox(width: 6),
                ],
                Text(title, style: Theme.of(context).textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _buildAdaptations(BuildContext context, WidgetRef ref) {
    final async = ref.watch(adaptationsProvider(characterId));
    return async.when(
      loading: () => const Padding(
        padding: EdgeInsets.all(8),
        child: CircularProgressIndicator(),
      ),
      error: (e, _) => Text('加载失败：$e'),
      data: (adaptations) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final a in adaptations)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(a.adaptation.worldId.isEmpty
                      ? Icons.person
                      : (a.worldName == null
                          ? Icons.help_outline
                          : Icons.public)),
                  title: Text(a.adaptation.worldId.isEmpty
                      ? '默认适配'
                      : (a.worldName ?? '已删除的世界')),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.edit_outlined),
                        tooltip: '编辑适配',
                        onPressed: () => _editAdaptation(context, ref, a),
                      ),
                      if (a.adaptation.worldId.isNotEmpty)
                        IconButton(
                          icon: const Icon(Icons.link_off),
                          tooltip: '解绑世界',
                          onPressed: () => _unbindWorld(context, ref, a),
                        ),
                    ],
                  ),
                  onTap: () => _editAdaptation(context, ref, a),
                ),
                if (_persona(a.adaptation.adaptationJson).trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
                    child: ExpandableSection(
                      title: '',
                      text: _persona(a.adaptation.adaptationJson),
                    ),
                  ),
              ],
            ),
          TextButton.icon(
            onPressed: () => _bindWorld(context, ref),
            icon: const Icon(Icons.add),
            label: const Text('绑定世界'),
          ),
        ],
      ),
    );
  }

  Future<void> _editAdaptation(
    BuildContext context,
    WidgetRef ref,
    AdaptationWithWorld a,
  ) async {
    final controller = TextEditingController(text: _persona(a.adaptation.adaptationJson));
    final title = a.adaptation.worldId.isEmpty
        ? '默认'
        : (a.worldName ?? '已删除的世界');
    try {
      final ok = await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (dialogContext) => AlertDialog(
          title: Text('编辑适配：$title'),
          content: TextField(
            controller: controller,
            maxLines: 6,
            decoration: const InputDecoration(hintText: '该世界下角色的语气/人设/关系设定'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('保存'),
            ),
          ],
        ),
      );
      if (ok != true || !context.mounted) return;

      await ref.read(dbProvider).upsertAdaptation(CharacterAdaptationsCompanion.insert(
        id: a.adaptation.id,
        characterId: characterId,
        worldId: Value(a.adaptation.worldId),
        adaptationJson: jsonEncode({'persona': controller.text.trim()}),
        createdAt: a.adaptation.createdAt,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ));
      if (context.mounted) await showSuccessDialog(context, '已保存');
    } finally {
      controller.dispose();
    }
  }

  Future<void> _bindWorld(BuildContext context, WidgetRef ref) async {
    final db = ref.read(dbProvider);
    final worlds = await db.watchWorlds().first;
    if (!context.mounted) return;
    if (worlds.isEmpty) {
      await showErrorDialog(context, '请先在「异世界」创建世界');
      return;
    }

    // Exclude worlds this character is already bound to, so re-binding can't
    // reset an existing adaptation's persona back to an empty one.
    final adaptations = await db.watchAdaptationsFor(characterId).first;
    if (!context.mounted) return;
    final boundIds = {
      for (final a in adaptations)
        if (a.adaptation.worldId.isNotEmpty) a.adaptation.worldId,
    };
    final available = worlds.where((w) => !boundIds.contains(w.id)).toList();
    if (available.isEmpty) {
      await showErrorDialog(context, '该角色已绑定所有世界');
      return;
    }

    final world = await showDialog<World>(
      context: context,
      useRootNavigator: false,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('选择世界'),
        children: [
          for (final w in available)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialogContext).pop(w),
              child: ListTile(
                leading: const Icon(Icons.public),
                title: Text(w.name),
              ),
            ),
        ],
      ),
    );
    if (world == null) return;

    final now = DateTime.now().millisecondsSinceEpoch;
    await ref.read(dbProvider).upsertAdaptation(CharacterAdaptationsCompanion.insert(
      id: const Uuid().v4(),
      characterId: characterId,
      worldId: Value(world.id),
      adaptationJson: '{}',
      createdAt: now,
      updatedAt: now,
    ));
    if (context.mounted) await showSuccessDialog(context, '已绑定世界「${world.name}」');
  }

  Future<void> _unbindWorld(
    BuildContext context,
    WidgetRef ref,
    AdaptationWithWorld a,
  ) async {
    final ok = await showConfirmDialog(
      context,
      title: '解绑世界',
      message: '确定解绑「${a.worldName ?? '该世界'}」的适配吗？',
      confirmLabel: '解绑',
    );
    if (!ok) return;
    await ref.read(dbProvider).deleteAdaptation(a.adaptation.id);
    if (context.mounted) await showSuccessDialog(context, '已解绑');
  }

  Widget _buildWorldbooks(BuildContext context, WidgetRef ref) {
    final async = ref.watch(characterWorldbooksProvider(characterId));
    return async.when(
      loading: () => const Padding(
        padding: EdgeInsets.all(8),
        child: CircularProgressIndicator(),
      ),
      error: (e, _) => Text('加载失败：$e'),
      data: (books) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (books.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text('未绑定世界书'),
            ),
          for (final b in books)
            _BoundWorldbookTile(
              book: b,
              onEdit: () => context.push('/worlds/worldbooks/${b.id}/edit'),
              onUnbind: () => _unbindWorldbook(context, ref, b),
            ),
          TextButton.icon(
            onPressed: () => _bindWorldbook(context, ref),
            icon: const Icon(Icons.add),
            label: const Text('绑定世界书'),
          ),
        ],
      ),
    );
  }

  Future<void> _bindWorldbook(BuildContext context, WidgetRef ref) async {
    final books = await ref.read(dbProvider).watchWorldbooks().first;
    if (!context.mounted) return;
    if (books.isEmpty) {
      await showErrorDialog(context, '请先在「异世界」导入世界书');
      return;
    }
    final bound = (ref.read(characterWorldbooksProvider(characterId)).value ?? [])
        .map((b) => b.id)
        .toSet();
    final available = books.where((b) => !bound.contains(b.id)).toList();
    if (available.isEmpty) {
      await showErrorDialog(context, '该角色已绑定全部世界书');
      return;
    }
    final selected = await showMultiSelectSheet(
      context,
      title: '绑定世界书',
      options: [for (final b in available) MultiSelectOption(b.id, b.name)],
    );
    if (selected == null || selected.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final id in selected) {
      await ref.read(dbProvider).bindCharacterWorldbook(characterId, id, now);
    }
    if (context.mounted) await showSuccessDialog(context, '已绑定世界书');
  }

  Future<void> _unbindWorldbook(
    BuildContext context,
    WidgetRef ref,
    Worldbook b,
  ) async {
    final ok = await showConfirmDialog(
      context,
      title: '解绑世界书',
      message: '确定解绑「${b.name}」吗？',
      confirmLabel: '解绑',
    );
    if (!ok) return;
    await ref.read(dbProvider).unbindCharacterWorldbook(characterId, b.id);
    if (context.mounted) await showSuccessDialog(context, '已解绑');
  }

  Widget _buildSystemPrompts(BuildContext context, WidgetRef ref) {
    final async = ref.watch(characterSystemPromptsProvider(characterId));
    return async.when(
      loading: () => const Padding(
        padding: EdgeInsets.all(8),
        child: CircularProgressIndicator(),
      ),
      error: (e, _) => Text('加载失败：$e'),
      data: (presets) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (presets.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text('未绑定系统提示词预设'),
            ),
          for (final p in presets)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                icon: const Icon(Icons.link_off),
                tooltip: '解绑',
                onPressed: () => _unbindSystemPrompt(context, ref, p),
              ),
            ),
          TextButton.icon(
            onPressed: () => _bindSystemPrompt(context, ref),
            icon: const Icon(Icons.add),
            label: const Text('绑定预设'),
          ),
        ],
      ),
    );
  }

  Future<void> _bindSystemPrompt(BuildContext context, WidgetRef ref) async {
    final presets = await ref.read(dbProvider).watchSystemPromptPresets().first;
    if (!context.mounted) return;
    if (presets.isEmpty) {
      await showErrorDialog(context, '请先在「我 → 系统提示词预设」添加预设');
      return;
    }
    final bound =
        (ref.read(characterSystemPromptsProvider(characterId)).value ?? [])
            .map((p) => p.id)
            .toSet();
    final available = presets.where((p) => !bound.contains(p.id)).toList();
    if (available.isEmpty) {
      await showErrorDialog(context, '该角色已绑定全部预设');
      return;
    }
    final selected = await showMultiSelectSheet(
      context,
      title: '绑定系统提示词预设',
      options: [for (final p in available) MultiSelectOption(p.id, p.name)],
    );
    if (selected == null || selected.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final id in selected) {
      await ref.read(dbProvider).bindCharacterSystemPrompt(characterId, id, now);
    }
    if (context.mounted) await showSuccessDialog(context, '已绑定预设');
  }

  Future<void> _unbindSystemPrompt(
    BuildContext context,
    WidgetRef ref,
    SystemPromptPreset p,
  ) async {
    final ok = await showConfirmDialog(
      context,
      title: '解绑预设',
      message: '确定解绑「${p.name}」吗？',
      confirmLabel: '解绑',
    );
    if (!ok) return;
    await ref.read(dbProvider).unbindCharacterSystemPrompt(characterId, p.id);
    if (context.mounted) await showSuccessDialog(context, '已解绑');
  }

  Future<void> _startChat(BuildContext context, WidgetRef ref) async {
    final db = ref.read(dbProvider);
    // Only offer worlds this character is actually bound to (via a world
    // adaptation); otherwise start in the default (no-world) context directly.
    final adaptations = await db.watchAdaptationsFor(characterId).first;
    if (!context.mounted) return;
    final bound = adaptations
        .where((a) => a.adaptation.worldId.isNotEmpty)
        .toList();

    String? selectedWorldId;
    if (bound.isNotEmpty) {
      final choice = await showDialog<_StartChoice>(
        context: context,
        useRootNavigator: false,
        builder: (dialogContext) => SimpleDialog(
          title: const Text('选择世界'),
          children: [
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(const _StartChoice(null)),
              child: const ListTile(
                leading: Icon(Icons.person),
                title: Text('默认（无世界）'),
              ),
            ),
            for (final a in bound)
              SimpleDialogOption(
                onPressed: () => Navigator.of(dialogContext)
                    .pop(_StartChoice(a.adaptation.worldId)),
                child: ListTile(
                  leading: const Icon(Icons.public),
                  title: Text(a.worldName ?? a.adaptation.worldId),
                ),
              ),
          ],
        ),
      );
      if (choice == null) return;
      selectedWorldId = choice.worldId;
    }

    final character = await db.getCharacter(characterId);

    // Session-level worldbook selection (overrides character binding).
    List<String>? selectedWorldbookIds;
    final allBooks = await db.watchWorldbooks().first;
    if (allBooks.isNotEmpty && context.mounted) {
      final charBound = (await db.watchWorldbooksForCharacter(characterId).first)
          .map((b) => b.id)
          .toSet();
      if (!context.mounted) return;
      selectedWorldbookIds = await showMultiSelectSheet(
        context,
        title: '选择世界书（本次会话）',
        options: [for (final b in allBooks) MultiSelectOption(b.id, b.name)],
        initial: charBound,
      );
      if (selectedWorldbookIds == null) return; // 点空白关闭 = 取消
    }

    final worldKey = selectedWorldId ?? '';
    final hasMemory = await db.hasCharacterMemory(characterId, worldKey);

    var freshStart = false;
    if (hasMemory) {
      if (!context.mounted) return;
      freshStart =
          await showFreshStartDialog(context, character?.name ?? '该角色') ??
              false;
      if (!context.mounted) return;
    }

    final repo = SessionRepository(db);
    final String sessionId;
    if (freshStart) {
      // Wipe this (character, world) story: clear relation + world memory +
      // skill growth, drop the existing session, then start fresh.
      await db.resetCharacterRelation(characterId, worldKey);
      await db.resetCharacterMemory(characterId, worldKey);
      await db.resetCharacterAffinity(characterId, worldKey);
      final existing =
          await db.getSessionForCharacter(characterId, selectedWorldId);
      if (existing != null) await db.deleteSession(existing.id);
      sessionId = await repo.createSession(characterId,
          worldId: selectedWorldId, worldbookIds: selectedWorldbookIds);
    } else {
      sessionId = await repo.getOrCreateSession(characterId,
          worldId: selectedWorldId, worldbookIds: selectedWorldbookIds);
    }
    if (context.mounted) {
      // Pop this detail page so the contacts branch returns to the list;
      // otherwise switching back to the contacts tab flashes the stale detail
      // during goBranch's reset.
      if (context.canPop()) context.pop();
      context.go('/chat/$sessionId');
    }
  }

  bool _hasEnglishGreetings(Map<String, dynamic> core) {
    if (needsTranslation((core['first_mes'] ?? '').toString())) return true;
    final alts = core['alternate_greetings'];
    if (alts is List) {
      return alts.any((a) => needsTranslation(a.toString()));
    }
    return false;
  }

  bool _hasEnglishWorldbookKeys(Character c) {
    final worldbook = c.worldbookJson == null ? null : _decode(c.worldbookJson!);
    if (worldbook == null) return false;
    final entries = worldbook['entries'];
    if (entries is! List) return false;
    for (final e in entries) {
      if (e is! Map) continue;
      final keys = e['keys'] is List
          ? (e['keys'] as List).map((k) => k.toString())
          : const <String>[];
      if (keys.any(needsTranslation)) return true;
    }
    return false;
  }

  /// Kicks off background greeting translation. The actual work lives in
  /// [TranslationController] so the user can leave the page mid-translation.
  Future<void> _startTranslate(
    BuildContext context,
    WidgetRef ref,
    Character c,
  ) async {
    final core = _decode(c.corePersonaJson);
    final cachedZh = core['greetings_zh'];
    if (cachedZh is List && cachedZh.isNotEmpty) {
      await showSuccessDialog(context, '开场白已翻译过，无需重复翻译');
      return;
    }
    ref.read(translationControllerProvider.notifier).startTranslate(c.id);
  }

  List<Widget> _section(BuildContext context, String title, dynamic value) {
    final text = value?.toString().trim() ?? '';
    if (text.isEmpty) return const [];
    return [ExpandableSection(title: title, text: text)];
  }

  List<Widget> _sectionList(BuildContext context, String title, dynamic value) {
    if (value is! List) return const [];
    final items = <String>[];
    for (final e in value) {
      final text = e?.toString().trim() ?? '';
      if (text.isNotEmpty) items.add(text);
    }
    if (items.isEmpty) return const [];
    if (items.length == 1) {
      return [ExpandableSection(title: title, text: items.single)];
    }
    // Multiple entries: fold the whole list behind one header, so N greetings
    // don't each claim a row (the per-item fold still lives inside).
    return [
      ExpansionTile(
        title: Text('$title（${items.length}）'),
        children: [
          for (var i = 0; i < items.length; i++)
            ExpandableSection(title: '第 ${i + 1} 条', text: items[i]),
        ],
      ),
    ];
  }

  /// Worldbook entries (research notes) + original game-text sources, shown as
  /// collapsible sections at the bottom of the detail page.
  List<Widget> _buildReference(BuildContext context, Character c) {
    final worldbook = c.worldbookJson == null ? null : _decode(c.worldbookJson!);
    if (worldbook == null) return const [];

    final widgets = <Widget>[];

    final entries = worldbook['entries'];
    if (entries is List && entries.isNotEmpty) {
      final entryWidgets = <Widget>[];
      for (final e in entries) {
        if (e is! Map) continue;
        final content = (e['content'] ?? '').toString();
        if (content.trim().isEmpty) continue;
        entryWidgets.add(_WorldbookEntry(entry: Map<String, dynamic>.from(e)));
      }
      if (entryWidgets.isNotEmpty) {
        widgets.add(ExpansionTile(
          title: Text('世界书（${entryWidgets.length}）'),
          children: [
            ...entryWidgets,
            _WorldbookTestTrigger(
              books: [(name: '内置世界书', bookJson: c.worldbookJson)],
            ),
          ],
        ));
      }
    }

    final sources = worldbook['sources'];
    if (sources is List && sources.isNotEmpty) {
      final children = <Widget>[];
      for (final s in sources) {
        if (s is! Map) continue;
        final name = (s['name'] ?? '').toString();
        final content = (s['content'] ?? '').toString();
        if (content.trim().isEmpty) continue;
        children.add(ExpandableSection(title: name, text: content));
      }
      if (children.isNotEmpty) {
        widgets.add(ExpansionTile(
          title: Text('原文（${children.length}）'),
          children: children,
        ));
      }
    }

    return widgets;
  }

  Future<void> _changeAvatar(
    BuildContext context,
    WidgetRef ref,
    Character c,
  ) async {
    final files = await FilePicker.pickFiles(type: FileType.image);
    if (files.isEmpty) return;
    final file = files.first;
    final bytes = await file.readAsBytes();
    if (!context.mounted) return;
    final cropped = await Navigator.of(context).push<Uint8List>(
      MaterialPageRoute(
        builder: (_) => AvatarCropScreen(imageBytes: Uint8List.fromList(bytes)),
      ),
    );
    if (cropped == null || cropped.isEmpty) return;

    final path = await CharacterRepository(ref.read(dbProvider))
        .saveAvatar(cropped, oldPath: c.avatarPath);
    await ref.read(dbProvider).updateCharacter(
          c.id,
          CharactersCompanion(
            avatarPath: Value(path),
            updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
    ref.invalidate(characterProvider(c.id));
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, Character c) async {
    final ok = await showConfirmDialog(
      context,
      title: '删除角色',
      message: '确定删除「${c.name}」？其所有会话也会被删除。',
      confirmLabel: '删除',
    );
    if (!ok) return;
    await CharacterRepository(ref.read(dbProvider)).deleteCharacter(c.id);
    if (context.mounted) context.pop();
  }

  String _persona(String json) {
    try {
      final map = jsonDecode(json) as Map<String, dynamic>;
      return (map['persona'] ?? '').toString();
    } catch (_) {
      return '';
    }
  }

  Map<String, dynamic> _decode(String s) {
    try {
      return jsonDecode(s) as Map<String, dynamic>;
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// Translates the built-in worldbook's English keys to Chinese and appends
  /// them, so it triggers on Chinese messages too.
  Future<void> _translateWorldbookKeys(
    BuildContext context,
    WidgetRef ref,
    Character c,
  ) async {
    final worldbook = c.worldbookJson == null ? null : _decode(c.worldbookJson!);
    if (worldbook == null) return;
    final entries = worldbook['entries'];
    if (entries is! List || entries.isEmpty) return;

    final allKeys = <String>[];
    for (final e in entries) {
      if (e is! Map) continue;
      final keys = e['keys'] is List
          ? (e['keys'] as List).map((k) => k.toString())
          : const <String>[];
      allKeys.addAll(keys.where(needsTranslation));
    }
    if (allKeys.isEmpty) {
      if (context.mounted) await showSuccessDialog(context, '没有需要翻译的英文关键词');
      return;
    }

    final config = await resolveActiveProvider(
      ref.read(dbProvider),
      ref.read(secureKeyStoreProvider),
    );
    if (config == null) {
      if (context.mounted) {
        await showErrorDialog(context, '请先在「我」中配置 API Provider');
      }
      return;
    }

    BuildContext? loadingDialogContext;
    if (context.mounted) {
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        useRootNavigator: false,
        builder: (dialogContext) {
          loadingDialogContext = dialogContext;
          return const Center(child: CircularProgressIndicator());
        },
      );
    }

    void closeLoading() {
      final dc = loadingDialogContext;
      loadingDialogContext = null;
      if (dc != null && dc.mounted) Navigator.of(dc).pop();
    }

    final Map<String, String> translated;
    try {
      translated = await translateKeys(buildLlmProvider(config), allKeys);
    } catch (e) {
      closeLoading();
      if (context.mounted) await showErrorDialog(context, '翻译失败：$e');
      return;
    }
    closeLoading();
    if (translated.isEmpty) {
      if (context.mounted) {
        await showErrorDialog(context, '翻译失败，请检查 API Provider 或重试');
      }
      return;
    }

    for (final e in entries) {
      if (e is! Map) continue;
      final keys = e['keys'] is List
          ? (e['keys'] as List).map((k) => k.toString()).toList()
          : <String>[];
      final newKeys = <String>[];
      for (final k in keys) {
        newKeys.add(k);
        final zh = translated[k];
        if (zh != null && zh.isNotEmpty && zh != k) newKeys.add(zh);
      }
      e['keys'] = newKeys;
    }

    await ref.read(dbProvider).updateCharacter(
      c.id,
      CharactersCompanion(worldbookJson: Value(jsonEncode(worldbook))),
    );
    if (context.mounted) {
      ref.invalidate(characterProvider(c.id));
      await showSuccessDialog(context, '已翻译世界书关键词');
    }
  }

  Future<void> _export(BuildContext context, WidgetRef ref) async {
    final c = await ref.read(dbProvider).getCharacter(characterId);
    if (c == null) return;
    final worldbook = c.worldbookJson == null ? null : _decode(c.worldbookJson!);
    final json = CharacterExporter().exportToJson(
      name: c.name,
      core: _decode(c.corePersonaJson),
      worldbook: worldbook,
      tags: _decodeTags(c.tags),
    );
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      useRootNavigator: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('导出角色卡'),
        content: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: Text(json, style: const TextStyle(fontSize: 12)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: json));
              Navigator.of(dialogContext).pop();
            },
            child: const Text('复制 JSON'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  List<String> _decodeTags(String s) {
    try {
      return List<String>.from(jsonDecode(s) as List<dynamic>);
    } catch (_) {
      return const <String>[];
    }
  }
}

class _StartChoice {
  const _StartChoice(this.worldId);

  final String? worldId;
}

/// A single worldbook entry: title (comment/keys) + keyword chips + collapsible
/// content. Shared by the built-in and bound worldbook lists.
class _WorldbookEntry extends StatelessWidget {
  const _WorldbookEntry({required this.entry});

  final Map<String, dynamic> entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final content = (entry['content'] ?? '').toString();
    final comment = (entry['comment'] ?? '').toString().trim();
    final keys = entry['keys'] is List
        ? (entry['keys'] as List)
            .map((k) => k.toString().trim())
            .where((k) => k.isNotEmpty)
            .toList()
        : <String>[];
    final title = comment.isNotEmpty ? comment : '条目';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        if (keys.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              '关键词：${keys.join('、')}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ExpandableSection(title: '', text: content),
      ],
    );
  }
}

/// Bound worldbook tile: expandable entries + keywords + a "测试触发" preview,
/// plus edit/unbind actions in the header.
class _BoundWorldbookTile extends StatelessWidget {
  const _BoundWorldbookTile({
    required this.book,
    required this.onEdit,
    required this.onUnbind,
  });

  final Worldbook book;
  final VoidCallback onEdit;
  final VoidCallback onUnbind;

  List<Widget> _entries() {
    Map<String, dynamic>? map;
    try {
      map = jsonDecode(book.bookJson) as Map<String, dynamic>;
    } catch (_) {
      map = null;
    }
    final entries = map?['entries'];
    if (entries is! List) return const [];
    final widgets = <Widget>[];
    for (final e in entries) {
      if (e is! Map) continue;
      final content = (e['content'] ?? '').toString();
      if (content.trim().isEmpty) continue;
      widgets.add(_WorldbookEntry(entry: Map<String, dynamic>.from(e)));
    }
    return widgets;
  }

  @override
  Widget build(BuildContext context) {
    final entryWidgets = _entries();
    return ExpansionTile(
      title: Row(
        children: [
          Expanded(child: Text(book.name)),
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: '编辑世界书',
            onPressed: onEdit,
          ),
          IconButton(
            icon: const Icon(Icons.link_off),
            tooltip: '解绑世界书',
            onPressed: onUnbind,
          ),
        ],
      ),
      children: [
        if (entryWidgets.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('无条目'),
          ),
        ...entryWidgets,
        _WorldbookTestTrigger(
          books: [(name: book.name, bookJson: book.bookJson)],
        ),
      ],
    );
  }
}

/// Inline "测试触发" input that lists which entries of the given books match.
class _WorldbookTestTrigger extends StatefulWidget {
  const _WorldbookTestTrigger({required this.books});

  final List<({String name, String? bookJson})> books;

  @override
  State<_WorldbookTestTrigger> createState() => _WorldbookTestTriggerState();
}

class _WorldbookTestTriggerState extends State<_WorldbookTestTrigger> {
  final _controller = TextEditingController();
  String _result = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _test() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    final hits = <String>[];
    var totalTokens = 0;
    var truncated = 0;
    for (final b in widget.books) {
      if (b.bookJson == null) continue;
      final diag = WorldbookMatcher.diagnose(
        b.bookJson,
        text,
        applyBudget: true,
        bookName: b.name,
      );
      truncated += diag.truncatedCount;
      for (final h in diag.hits) {
        totalTokens += h.tokens;
        final prefix = widget.books.length > 1 ? '【${b.name}】' : '';
        hits.add('· $prefix${h.name}（${h.reasonLabel} · ${h.tokens}t）');
      }
    }
    final budgetNote = truncated > 0 ? '，预算截断 $truncated 条' : '';
    setState(() {
      _result = hits.isEmpty
          ? '未命中任何条目'
          : '命中 ${hits.length} 条（约 $totalTokens tokens$budgetNote）：\n${hits.join('\n')}';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _controller,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: '测试触发',
                  hintText: '输入文字，命中关键词的条目会列出',
                ),
                onSubmitted: (_) => _test(),
              ),
            ),
            TextButton(onPressed: _test, child: const Text('测试')),
          ],
        ),
        if (_result.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 4),
            child: Text(
              _result,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}
