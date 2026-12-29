import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/db/database.dart';
import '../../../core/providers/db_providers.dart';
import '../../chat/data/session_repository.dart';
import '../../contacts/presentation/widgets/character_avatar.dart';
import '../data/assistant_seed.dart';

/// Seeds the built-in assistants (idempotent) and lists them.
final assistantsProvider = FutureProvider<List<Character>>((ref) async {
  final db = ref.watch(dbProvider);
  await seedAssistants(db);
  return db.getAssistants();
});

class AssistantsScreen extends ConsumerWidget {
  const AssistantsScreen({super.key});

  String _subtitleFor(String? key) => switch (key) {
        'char-helper' => '设计角色卡、人设、开场白与正则面板',
        'world-helper' => '设计异世界规则、初始状态与 NPC 池',
        'worldbook-helper' => '拆分世界书条目与触发关键词',
        'usage-helper' => '解答 Paracosm 功能路径与设置问题',
        _ => '内置 AI 助手',
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final assistants = ref.watch(assistantsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('助手')),
      body: assistants.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('加载失败：$e')),
        data: (list) => ListView(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text('选择一位助手开始对话。助手是内置 AI，帮你制作角色卡、世界、世界书，或解答使用问题。'),
            ),
            for (final a in list)
              ListTile(
                leading: CharacterAvatar(
                  name: a.name,
                  avatarPath: a.avatarPath,
                  radius: 22,
                ),
                title: Text(a.name),
                subtitle: Text(_subtitleFor(a.builtInKey)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _open(context, ref, a),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context, WidgetRef ref, Character a) async {
    final db = ref.read(dbProvider);
    final sessionId = await SessionRepository(db).getOrCreateSession(a.id);
    final session = await db.getSession(sessionId);
    // Built-in assistants are tools, not RP characters: disable RP memory
    // extraction (avoids wasted LLM calls & state/relation pollution) and set
    // a high default output budget only when the user hasn't customized it.
    final needsMemoryOff = session?.memoryEnabled != false;
    final needsDefaultTokens = session?.maxTokens == null;
    if (needsMemoryOff || needsDefaultTokens) {
      await db.updateSession(
        sessionId,
        SessionsCompanion(
          memoryEnabled:
              needsMemoryOff ? const Value(false) : const Value.absent(),
          maxTokens: needsDefaultTokens
              ? const Value<int?>(16384)
              : const Value.absent(),
        ),
      );
    }
    if (context.mounted) context.go('/chat/$sessionId');
  }
}
