import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/providers/db_providers.dart';
import 'package:paracosm/core/storage/secure_storage.dart';
import 'package:paracosm/core/utils/app_exception.dart';
import 'package:paracosm/features/chat/presentation/chat_controller.dart';
import 'package:paracosm/features/group_chat/presentation/group_chat_controller.dart';

class _UnexpectedKeyRead extends SecureKeyStore {
  @override
  Future<String?> read(String key) async =>
      throw StateError('Token estimation must not resolve API credentials');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    container = ProviderContainer(
      overrides: [
        dbProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_UnexpectedKeyRead()),
      ],
    );
    addTearDown(container.dispose);
    await db.insertCharacter(
      CharactersCompanion.insert(
        id: 'c1',
        name: '角色',
        corePersonaJson: '{}',
        sourceType: 'manual',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
  });

  test(
    'single chat reserves before its first read, independently per session',
    () async {
      for (final id in ['s1', 's2']) {
        await db.insertSession(
          SessionsCompanion.insert(
            id: id,
            characterId: 'c1',
            createdAt: 1,
            updatedAt: 1,
            lastMessageAt: 1,
          ),
        );
      }
      final controller = container.read(chatControllerProvider.notifier);
      final first = controller.sendMessage('s1', '第一条');
      expect(controller.isBusy('s1'), isTrue);
      expect(container.read(chatControllerProvider).isGenerating('s1'), isTrue);
      final duplicate = expectLater(
        controller.sendMessage('s1', '重复'),
        throwsA(isA<AppException>()),
      );
      final other = controller.sendMessage('s2', '/help');
      expect(controller.isBusy('s2'), isTrue);
      controller.cancel('s1');
      await Future.wait([first, duplicate, other]);

      expect((await db.getMessages('s1')).map((m) => m.content), ['第一条']);
      expect((await db.getMessages('s2')).map((m) => m.type), [
        'command',
        'command_reply',
      ]);
      expect(controller.isBusy('s1'), isFalse);
      expect(controller.isBusy('s2'), isFalse);
    },
  );

  test(
    'group chat reserves before reading members and releases on failure',
    () async {
      await db.insertGroup(
        GroupsCompanion.insert(
          id: 'g1',
          name: '群聊',
          createdAt: 1,
          updatedAt: 1,
          lastMessageAt: 1,
        ),
      );
      final controller = container.read(groupChatControllerProvider.notifier);
      final first = expectLater(
        controller.sendMessage('g1', '第一条'),
        throwsA(
          isA<AppException>().having(
            (e) => e.message,
            'message',
            contains('配置 API'),
          ),
        ),
      );
      expect(controller.isBusy, isTrue);
      final duplicate = expectLater(
        controller.sendMessage('g1', '重复'),
        throwsA(
          isA<AppException>().having(
            (e) => e.message,
            'message',
            contains('上一条'),
          ),
        ),
      );
      controller.cancel('other-group');
      await Future.wait([first, duplicate]);

      expect((await db.getGroupMessages('g1')).map((m) => m.content), ['第一条']);
      expect(controller.isBusy, isFalse);
      expect(container.read(groupChatControllerProvider).isGenerating, isFalse);
      await controller.sendMessage('g1', '/help');
      expect((await db.getGroupMessages('g1')).map((m) => m.type), [
        null,
        'command',
        'command_reply',
      ]);
    },
  );

  test(
    'token estimation stays local when semantic recall is enabled',
    () async {
      await db.insertProviderConfig(
        ProviderConfigsCompanion.insert(
          id: 'p1',
          name: '服务',
          type: 'openaiCompatible',
          baseUrl: 'https://provider.example/v1',
          model: 'chat',
          embeddingModel: const Value('embed'),
          isDefault: const Value(true),
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      await db.setSetting('vector_recall_enabled', 'true');
      await db.insertSession(
        SessionsCompanion.insert(
          id: 's1',
          characterId: 'c1',
          createdAt: 1,
          updatedAt: 1,
          lastMessageAt: 1,
        ),
      );
      await db.insertMessage(
        MessagesCompanion.insert(
          id: 'm1',
          sessionId: 's1',
          role: 'user',
          content: '这是一条消息',
          orderIndex: 0,
          timestamp: 1,
        ),
      );
      final session = (await db.getSession('s1'))!;
      final usage = await container
          .read(chatControllerProvider.notifier)
          .estimateTokenUsage(db, session, '');
      expect(usage.historyTokens, greaterThan(0));
    },
  );
}
