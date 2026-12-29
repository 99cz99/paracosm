import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/db/database.dart';
import '../../../core/network/llm/llm_provider.dart';
import '../../../core/network/llm/provider_config.dart';
import '../../../core/network/llm/provider_factory.dart';
import '../../../core/providers/db_providers.dart';
import '../../../core/providers/llm_providers.dart';
import '../../../core/storage/secure_storage.dart';
import '../../../core/utils/app_exception.dart';
import '../../../core/utils/dialogs.dart';

class ProviderSettingsScreen extends ConsumerWidget {
  const ProviderSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final configsAsync = ref.watch(providerConfigsProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('API Provider')),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _openForm(context, ref),
        child: const Icon(Icons.add),
      ),
      body: configsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('加载失败：$e')),
        data: (configs) {
          if (configs.isEmpty) {
            return const Center(child: Text('还没有配置，点右下角添加'));
          }
          return ListView.builder(
            itemCount: configs.length,
            itemBuilder: (context, index) {
              final c = configs[index];
              return ListTile(
                leading: Icon(
                  c.type == 'anthropic' ? Icons.smart_toy : Icons.hub_outlined,
                ),
                title: Text(c.name),
                subtitle: Text('${c.type} · ${c.model}'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      c.isDefault
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      color: c.isDefault
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                    IconButton(
                      icon: const Icon(Icons.edit_outlined),
                      tooltip: '编辑',
                      onPressed: () => _openForm(context, ref, existing: c),
                    ),
                  ],
                ),
                onTap: () => ref.read(dbProvider).setDefaultProvider(c.id),
                onLongPress: () => _showMenu(context, ref, c),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _openForm(
    BuildContext context,
    WidgetRef ref, {
    ProviderConfig? existing,
  }) async {
    String? existingKey;
    final previousKey = existing == null
        ? null
        : SecureKeyStore.boundProviderKey(existing.id, existing.apiKeyRef);
    if (previousKey != null) {
      existingKey = await ref.read(secureKeyStoreProvider).read(previousKey);
    }

    if (!context.mounted) return;
    final result = await showDialog<_ProviderFormResult>(
      context: context,
      useRootNavigator: false,
      builder: (_) => _ProviderFormDialog(existing: existing, existingKey: existingKey),
    );
    if (result == null || !context.mounted) return;

    final db = ref.read(dbProvider);
    final store = ref.read(secureKeyStoreProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = existing?.id ?? const Uuid().v4();
    final keyRef = SecureKeyStore.keyForProvider(
      id,
      revision: existing == null ? null : const Uuid().v4(),
    );
    try {
      await store.write(keyRef, result.apiKey);
      if (existing == null) {
        await db.insertProviderConfig(ProviderConfigsCompanion.insert(
          id: id,
          name: result.name,
          type: result.type.name,
          baseUrl: result.baseUrl,
          model: result.model,
          apiKeyRef: Value(keyRef),
          isDefault: Value(result.isDefault),
          memoryModel: Value(result.memoryModel),
          embeddingModel: Value(result.embeddingModel),
          contextWindowLimit: Value(result.contextWindowLimit),
          createdAt: now,
          updatedAt: now,
        ));
      } else {
        await db.updateProviderConfig(existing.id, ProviderConfigsCompanion(
          name: Value(result.name),
          type: Value(result.type.name),
          baseUrl: Value(result.baseUrl),
          model: Value(result.model),
          apiKeyRef: Value(keyRef),
          isDefault: result.isDefault == existing.isDefault
              ? const Value.absent()
              : Value(result.isDefault),
          memoryModel: Value(result.memoryModel),
          embeddingModel: Value(result.embeddingModel),
          contextWindowLimit: Value(result.contextWindowLimit),
          updatedAt: Value(now),
        ));
      }
    } catch (e) {
      try {
        await store.delete(keyRef);
      } catch (_) {
        // Keep the save error if secure-storage cleanup fails.
      }
      if (context.mounted) await showErrorDialog(context, '保存配置失败：$e');
      return;
    }

    if (previousKey != null) {
      try {
        await store.delete(previousKey);
      } catch (_) {
        // The previous reference is no longer used by the saved config.
      }
    }

    if (context.mounted) await showSuccessDialog(context, '已保存');
  }

  Future<void> _showMenu(
    BuildContext context,
    WidgetRef ref,
    ProviderConfig c,
  ) async {
    final db = ref.read(dbProvider);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit),
              title: const Text('编辑'),
              onTap: () => Navigator.of(context).pop('edit'),
            ),
            ListTile(
              leading: const Icon(Icons.delete, color: Colors.red),
              title: const Text('删除', style: TextStyle(color: Colors.red)),
              onTap: () => Navigator.of(context).pop('delete'),
            ),
          ],
        ),
      ),
    );

    if (action == 'edit') {
      if (context.mounted) await _openForm(context, ref, existing: c);
    } else if (action == 'delete') {
      if (!context.mounted) return;
      final ok = await showConfirmDialog(context, title: '删除配置', message: '确定删除「${c.name}」？');
      if (!ok) return;
      await db.deleteProviderConfig(c.id);
      final keyRef = SecureKeyStore.boundProviderKey(c.id, c.apiKeyRef);
      if (keyRef != null) await ref.read(secureKeyStoreProvider).delete(keyRef);
    }
  }
}

class _ProviderFormResult {
  const _ProviderFormResult({
    required this.name,
    required this.type,
    required this.baseUrl,
    required this.model,
    required this.apiKey,
    required this.isDefault,
    this.memoryModel,
    this.embeddingModel,
    this.contextWindowLimit,
  });

  final String name;
  final ProviderType type;
  final String baseUrl;
  final String model;
  final String apiKey;
  final bool isDefault;
  final String? memoryModel;
  final String? embeddingModel;
  final int? contextWindowLimit;
}

class _ProviderTemplate {
  const _ProviderTemplate({
    required this.label,
    required this.type,
    required this.baseUrl,
    required this.model,
    required this.contextWindowLimit,
  });

  final String label;
  final ProviderType type;
  final String baseUrl;
  final String model;
  final int contextWindowLimit;
}

const _providerTemplates = <_ProviderTemplate>[
  _ProviderTemplate(
    label: 'DeepSeek',
    type: ProviderType.openaiCompatible,
    baseUrl: 'https://api.deepseek.com/v1',
    model: 'deepseek-chat',
    contextWindowLimit: 64000,
  ),
  _ProviderTemplate(
    label: 'OpenAI',
    type: ProviderType.openaiCompatible,
    baseUrl: 'https://api.openai.com/v1',
    model: 'gpt-4o-mini',
    contextWindowLimit: 128000,
  ),
  _ProviderTemplate(
    label: 'Anthropic',
    type: ProviderType.anthropic,
    baseUrl: 'https://api.anthropic.com',
    model: 'claude-sonnet-4-20250514',
    contextWindowLimit: 200000,
  ),
  _ProviderTemplate(
    label: 'OpenRouter',
    type: ProviderType.openaiCompatible,
    baseUrl: 'https://openrouter.ai/api/v1',
    model: 'deepseek/deepseek-chat-v3-0324',
    contextWindowLimit: 128000,
  ),
  _ProviderTemplate(
    label: 'Gemini',
    type: ProviderType.openaiCompatible,
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    model: 'gemini-2.5-flash',
    contextWindowLimit: 1000000,
  ),
  _ProviderTemplate(
    label: '硅基流动',
    type: ProviderType.openaiCompatible,
    baseUrl: 'https://api.siliconflow.cn/v1',
    model: 'deepseek-ai/DeepSeek-V3',
    contextWindowLimit: 64000,
  ),
];

class _ProviderFormDialog extends StatefulWidget {
  const _ProviderFormDialog({this.existing, this.existingKey});

  final ProviderConfig? existing;
  final String? existingKey;

  @override
  State<_ProviderFormDialog> createState() => _ProviderFormDialogState();
}

class _ProviderFormDialogState extends State<_ProviderFormDialog> {
  late final TextEditingController _name = TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _baseUrl = TextEditingController(text: widget.existing?.baseUrl ?? '');
  late final TextEditingController _model = TextEditingController(text: widget.existing?.model ?? '');
  late final TextEditingController _memoryModel = TextEditingController(text: widget.existing?.memoryModel ?? '');
  late final _embeddingModel = TextEditingController(text: widget.existing?.embeddingModel ?? '');
  late final TextEditingController _contextWindowLimit = TextEditingController(text: widget.existing?.contextWindowLimit?.toString() ?? '');
  late final TextEditingController _apiKey = TextEditingController(text: widget.existingKey ?? '');
  late ProviderType _type = widget.existing?.type == 'anthropic' ? ProviderType.anthropic : ProviderType.openaiCompatible;
  late bool _isDefault = widget.existing?.isDefault ?? false;
  bool _testing = false;

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _model.dispose();
    _memoryModel.dispose();
    _embeddingModel.dispose();
    _contextWindowLimit.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    setState(() => _testing = true);
    final config = LlmProviderConfig(
      id: 'test',
      name: 'test',
      type: _type,
      baseUrl: _baseUrl.text.trim(),
      model: _model.text.trim(),
      apiKey: _apiKey.text.trim(),
    );
    try {
      final provider = buildLlmProvider(config);
      await for (final chunk in provider.streamChat(ChatRequest(
        messages: const [ChatMessage(role: 'user', content: 'ping')],
        maxTokens: 8,
      ))) {
        if (chunk.textDelta != null && chunk.textDelta!.isNotEmpty) break;
      }
      if (mounted) await showSuccessDialog(context, '连接成功');
    } catch (e) {
      if (mounted) {
        await showErrorDialog(context, e is AppException ? e.message : '连接失败：$e');
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _submit() {
    if (_name.text.trim().isEmpty || _baseUrl.text.trim().isEmpty || _model.text.trim().isEmpty) {
      return;
    }
    Navigator.of(context).pop(_ProviderFormResult(
      name: _name.text.trim(),
      type: _type,
      baseUrl: _baseUrl.text.trim(),
      model: _model.text.trim(),
      apiKey: _apiKey.text.trim(),
      isDefault: _isDefault,
      memoryModel: _memoryModel.text.trim().isEmpty ? null : _memoryModel.text.trim(),
      embeddingModel: _type == ProviderType.openaiCompatible &&
              _embeddingModel.text.trim().isNotEmpty
          ? _embeddingModel.text.trim()
          : null,
      contextWindowLimit: int.tryParse(_contextWindowLimit.text.trim()),
    ));
  }

  void _applyTemplate(_ProviderTemplate t) {
    setState(() {
      _type = t.type;
      _name.text = t.label;
      _baseUrl.text = t.baseUrl;
      _model.text = t.model;
      _contextWindowLimit.text = t.contextWindowLimit.toString();
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? '添加 Provider' : '编辑 Provider'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '一键填入常用服务商（只需再填 API Key）',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in _providerTemplates)
                  ActionChip(
                    label: Text(t.label),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _applyTemplate(t),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<ProviderType>(
              initialValue: _type,
              decoration: const InputDecoration(labelText: '类型'),
              items: const [
                DropdownMenuItem(value: ProviderType.openaiCompatible, child: Text('OpenAI 兼容')),
                DropdownMenuItem(value: ProviderType.anthropic, child: Text('Anthropic')),
              ],
              onChanged: (v) => setState(() => _type = v ?? _type),
            ),
            const SizedBox(height: 8),
            TextField(controller: _name, decoration: const InputDecoration(labelText: '名称')),
            const SizedBox(height: 8),
            TextField(controller: _baseUrl, decoration: const InputDecoration(labelText: 'Base URL')),
            const SizedBox(height: 8),
            TextField(controller: _model, decoration: const InputDecoration(labelText: '模型')),
            const SizedBox(height: 8),
            TextField(
              controller: _memoryModel,
              decoration: const InputDecoration(labelText: '记忆模型（可选，用于状态/摘要抽取）'),
            ),
            if (_type == ProviderType.openaiCompatible) ...[
              const SizedBox(height: 8),
              TextField(
                controller: _embeddingModel,
                decoration: const InputDecoration(
                  labelText: 'Embedding 模型（可选，用于语义记忆召回）',
                ),
              ),
            ],
            const SizedBox(height: 8),
            TextField(
              controller: _contextWindowLimit,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: '上下文窗口（token 数）',
                helperText: '模型上下文上限，用于实时 token 显示；留空默认 32000',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _apiKey,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'API Key'),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              value: _isDefault,
              onChanged: (v) => setState(() => _isDefault = v ?? false),
              title: const Text('设为默认'),
              subtitle: const Text('只有一个配置时自动使用它'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
        TextButton(
          onPressed: _testing ? null : _test,
          child: _testing ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('测试连接'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}
