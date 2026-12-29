import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/commands/script_variables.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/providers/db_providers.dart';
import 'package:paracosm/core/storage/secure_storage.dart';
import 'package:paracosm/core/utils/app_exception.dart';
import 'package:paracosm/features/chat/presentation/chat_controller.dart';

class _SyntheticKeys extends SecureKeyStore {
  @override
  Future<String?> read(String key) async => 'synthetic-test-key';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final type in ['openaiCompatible', 'anthropic']) {
    test('$type actual request expands variables and applies prompt regex before budget', () async {
      // Loopback only: capture the real adapter request, never call a provider.
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final received = <Map<String, dynamic>>[];
      server.listen((request) async {
        received.add(jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, dynamic>);
        request.response.headers.contentType = ContentType('text', 'event-stream');
        request.response.write(type == 'anthropic'
          ? 'event: content_block_delta\ndata: {"type":"content_block_delta","delta":{"type":"text_delta","text":"synthetic reply"}}\n\nevent: message_stop\ndata: {"type":"message_stop"}\n\n'
          : 'data: {"choices":[{"delta":{"content":"synthetic reply"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n');
        await request.response.close();
      });
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.insertCharacter(CharactersCompanion.insert(
        id: 'c', name: 'Character', corePersonaJson: jsonEncode({
          'description': 'Place: {{getvar::place}}',
          'regex_scripts': [{'findRegex': '/<panel>.*?<\\/panel>/gs',
            'replaceString': '', 'promptOnly': true, 'placement': [2]}],
        }), sourceType: 'manual', createdAt: 1, updatedAt: 1,
      ));
      await db.insertProviderConfig(ProviderConfigsCompanion.insert(
        id: 'p', name: 'synthetic', type: type,
        baseUrl: 'http://127.0.0.1:${server.port}', model: 'synthetic',
        contextWindowLimit: const Value(2000), isDefault: const Value(true),
        createdAt: 1, updatedAt: 1,
      ));
      await db.insertSession(SessionsCompanion.insert(
        id: 's', characterId: 'c', maxTokens: const Value(40),
        memoryEnabled: const Value(false), createdAt: 1, updatedAt: 1, lastMessageAt: 1,
      ));
      await ScriptVariables(db, 's').set('place', 'library');
      await db.insertMessage(MessagesCompanion.insert(
        id: 'm', sessionId: 's', role: 'assistant',
        content: '<panel>${'large panel ' * 2000}</panel>hello {{getvar::place}}',
        orderIndex: 0, timestamp: 1,
      ));
      final container = ProviderContainer(overrides: [
        dbProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_SyntheticKeys()),
      ]);
      addTearDown(container.dispose);
      final controller = container.read(chatControllerProvider.notifier);
      await controller.sendMessage('s', 'continue');
      expect(received, hasLength(1));
      final body = received.single;
      final messages = body['messages'] as List;
      final history = type == 'anthropic' ? messages : messages.skip(1).toList();
      expect(history, [
        {'role': 'assistant', 'content': 'hello library'},
        {'role': 'user', 'content': 'continue'},
      ]);
      final system = type == 'anthropic' ? body['system'].toString() : messages.first['content'].toString();
      expect(system, contains('Place: library'));
      expect(body['max_tokens'], 40);
      expect((await db.getMessages('s')).last.content, 'synthetic reply');
      await db.updateSession('s', const SessionsCompanion(maxTokens: Value(3000)));
      await expectLater(controller.sendMessage('s', 'over budget'), throwsA(isA<AppException>()));
      expect(received, hasLength(1));
    });
  }
}
