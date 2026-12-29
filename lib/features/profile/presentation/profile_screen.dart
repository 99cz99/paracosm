import 'dart:convert';

import 'package:dio/dio.dart' show CancelToken;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/backup/backup_service.dart';
import '../../../core/network/update_checker.dart';
import '../../../core/providers/db_providers.dart';
import '../../../core/utils/app_exception.dart';
import '../../../core/utils/dialogs.dart';
import '../../../core/widgets/color_field.dart';

/// 应用版本信息（versionName + build number），供「关于」展示。
final packageInfoProvider = FutureProvider<PackageInfo>(
  (ref) => PackageInfo.fromPlatform(),
);

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = ref.watch(packageInfoProvider).value;
    return Scaffold(
      appBar: AppBar(title: const Text('我')),
      body: ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.api),
            title: const Text('API Provider'),
            subtitle: const Text('配置你的大模型 API'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/profile/providers'),
          ),
          ListTile(
            leading: const Icon(Icons.tune),
            title: const Text('采样预设'),
            subtitle: const Text('temperature / maxTokens / penalty parameters'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/profile/presets'),
          ),
          ListTile(
            leading: const Icon(Icons.article_outlined),
            title: const Text('系统提示词预设'),
            subtitle: const Text('可绑到角色、聊天时注入 system prompt 的提示词库'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/profile/sysprompts'),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.hub_outlined),
            title: const Text('语义记忆召回'),
            subtitle: const Text('使用会话所选服务的 Embedding 模型检索旧消息'),
            value: ref.watch(vectorRecallEnabledProvider).value ?? false,
            onChanged: (v) => ref
                .read(dbProvider)
                .setSetting('vector_recall_enabled', v.toString()),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.speed),
            title: const Text('实时 Token 显示'),
            subtitle: const Text('聊天顶部显示当前输入占用的 token 数'),
            value: ref.watch(tokenDisplayEnabledProvider).value ?? false,
            onChanged: (v) => ref
                .read(dbProvider)
                .setSetting('token_display_enabled', v.toString()),
          ),
          ListTile(
            leading: const Icon(Icons.show_chart_rounded),
            title: const Text('Token 用量统计'),
            subtitle: const Text('按时间趋势、角色与模型查看消耗分布'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/profile/token-stats'),
          ),
          ListTile(
            leading: const Icon(Icons.palette_outlined),
            title: const Text('外观颜色'),
            subtitle: const Text('用户/助手气泡色、消息文本色（支持 #RRGGBB）'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _editAppearance(context, ref),
          ),
          ListTile(
            leading: const Icon(Icons.search),
            title: const Text('搜索'),
            subtitle: const Text('搜索角色和消息'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/search'),
          ),
          ListTile(
            leading: const Icon(Icons.smart_toy_outlined),
            title: const Text('助手'),
            subtitle: const Text('角色 / 世界 / 世界书制作助手、软件使用助手'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/profile/assistants'),
          ),
          ListTile(
            leading: const Icon(Icons.menu_book_outlined),
            title: const Text('制作规范'),
            subtitle: const Text('角色卡 / 世界 / 世界书 / 角色包制作规范'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/profile/specs'),
          ),
          ListTile(
            leading: const Icon(Icons.help_outline),
            title: const Text('使用手册'),
            subtitle: const Text('软件功能与操作说明'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/profile/manual'),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.backup_outlined),
            title: const Text('备份数据'),
            subtitle: const Text('导出全部数据到 JSON'),
            onTap: () => _backup(context, ref),
          ),
          ListTile(
            leading: const Icon(Icons.restore),
            title: const Text('恢复数据'),
            subtitle: const Text('从 JSON 备份恢复（覆盖当前数据）'),
            onTap: () => _restore(context, ref),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.badge_outlined),
            title: const Text('我的名字'),
            subtitle: const Text('角色卡里 {{user}} 会替换成这个名字'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _editUserName(context, ref),
          ),
          ListTile(
            leading: const Icon(Icons.system_update),
            title: const Text('检查更新'),
            subtitle: const Text('检查 GitHub Releases 是否有新版本'),
            onTap: () => _checkUpdate(context),
          ),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('关于'),
            subtitle: Text(
              info == null
                  ? 'Paracosm · 纯客户端 AI 角色扮演'
                  : 'Paracosm · 纯客户端 AI 角色扮演\nv${info.version} (build ${info.buildNumber})',
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _backup(BuildContext context, WidgetRef ref) async {
    try {
      final db = ref.read(dbProvider);
      final dir = await getApplicationDocumentsDirectory();
      final json = await BackupService(db, mediaRoot: dir).exportAll();
      if (!context.mounted) return;
      final saved = await FilePicker.saveFile(
        fileName: 'paracosm_backup_${DateTime.now().millisecondsSinceEpoch}.json',
        mimeType: 'application/json',
        bytes: utf8.encode(json),
      );
      if (saved != null && context.mounted) {
        await showSuccessDialog(context, '备份已保存');
      }
    } catch (e) {
      if (context.mounted) await showErrorDialog(context, '备份失败：$e');
    }
  }

  Future<void> _restore(BuildContext context, WidgetRef ref) async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final json = utf8.decode(bytes);
      BackupService.validate(json);

      if (!context.mounted) return;
      final ok = await showConfirmDialog(
        context,
        title: '恢复数据',
        message: '恢复将覆盖当前全部数据，确定继续？',
        confirmLabel: '恢复',
      );
      if (!ok || !context.mounted) return;

      final db = ref.read(dbProvider);
      final dir = await getApplicationDocumentsDirectory();
      await BackupService(db, mediaRoot: dir).importAll(json);
      if (context.mounted) await showSuccessDialog(context, '已恢复');
    } catch (e) {
      if (context.mounted) {
        await showErrorDialog(context, e is AppException ? e.message : '恢复失败：$e');
      }
    }
  }

  Future<void> _editUserName(BuildContext context, WidgetRef ref) async {
    final db = ref.read(dbProvider);
    final current = await db.getSetting('user_name') ?? '我';
    final controller = TextEditingController(text: current);
    if (!context.mounted) return;
    final result = await showDialog<String>(
      context: context,
      useRootNavigator: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('我的名字'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '在剧情里的名字'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    // Don't dispose the controller here: the dialog is still playing its exit
    // animation when showDialog's future resolves, and disposing it now makes
    // the still-mounted TextField hit `_dependents.isEmpty` on the next frame.
    if (result != null && result.isNotEmpty) {
      await db.setSetting('user_name', result);
      if (context.mounted) await showSuccessDialog(context, '已保存');
    }
  }

  Future<void> _editAppearance(BuildContext context, WidgetRef ref) async {
    final db = ref.read(dbProvider);
    final userBubble = await db.getSetting('chat_user_bubble_color');
    final assistantBubble = await db.getSetting('chat_assistant_bubble_color');
    final userText = await db.getSetting('chat_user_text_color');
    final assistantText = await db.getSetting('chat_assistant_text_color');
    if (!context.mounted) return;

    String? u = userBubble;
    String? a = assistantBubble;
    String? ut = userText;
    String? at = assistantText;
    final saved = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('外观颜色'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ColorRow(
                label: '用户气泡颜色',
                value: u,
                onChanged: (v) => setState(() => u = v),
              ),
              ColorRow(
                label: '角色气泡颜色',
                value: a,
                onChanged: (v) => setState(() => a = v),
              ),
              ColorRow(
                label: '用户文本颜色',
                value: ut,
                onChanged: (v) => setState(() => ut = v),
              ),
              ColorRow(
                label: '角色文本颜色',
                value: at,
                onChanged: (v) => setState(() => at = v),
              ),
            ],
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
      ),
    );
    if (saved != true) return;
    await db.setSetting('chat_user_bubble_color', u ?? '');
    await db.setSetting('chat_assistant_bubble_color', a ?? '');
    await db.setSetting('chat_user_text_color', ut ?? '');
    await db.setSetting('chat_assistant_text_color', at ?? '');
    if (context.mounted) await showSuccessDialog(context, '已保存');
  }

  Future<void> _checkUpdate(BuildContext context) async {
    final cancelToken = CancelToken();
    var dialogOpen = true;
    BuildContext? loadingDialogContext;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: false,
      builder: (dialogContext) {
        loadingDialogContext = dialogContext;
        return AlertDialog(
          content: const Row(
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              SizedBox(width: 16),
              Expanded(child: Text('正在检查 GitHub 最新版本…')),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                cancelToken.cancel();
                Navigator.of(dialogContext).pop();
              },
              child: const Text('取消'),
            ),
          ],
        );
      },
    ).whenComplete(() {
      dialogOpen = false;
      if (!cancelToken.isCancelled) cancelToken.cancel();
    });

    final result = await checkForUpdate(cancelToken: cancelToken);

    if (dialogOpen &&
        loadingDialogContext != null &&
        loadingDialogContext!.mounted) {
      Navigator.of(loadingDialogContext!).pop();
    }
    if (!context.mounted || result.cancelled) return;

    if (result.error != null) {
      await showErrorDialog(context, '检查更新失败：${result.error}');
      return;
    }

    if (!result.hasUpdate) {
      final ver = result.currentVersion;
      await showSuccessDialog(
        context,
        ver == null || ver.isEmpty ? '已是最新版本' : '已是最新版本（v$ver）',
      );
      return;
    }

    final url = result.htmlUrl;
    final notes = result.releaseNotes;
    final cur = result.currentVersion;
    final go = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (dialogContext) => AlertDialog(
        title: Text('发现新版本 v${result.latestVersion}'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400, maxHeight: 340),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (cur != null && cur.isNotEmpty)
                  Text(
                    '当前版本：v$cur → 最新版本：v${result.latestVersion}',
                    style: Theme.of(dialogContext).textTheme.bodySmall,
                  ),
                if (notes != null && notes.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    notes,
                    style: const TextStyle(fontSize: 13, height: 1.45),
                  ),
                ] else ...[
                  const SizedBox(height: 8),
                  const Text('前往 GitHub Release 下载页手动下载安装包？'),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('稍后'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('前往下载'),
          ),
        ],
      ),
    );
    if (go == true && url != null && url.isNotEmpty) {
      var launched = false;
      try {
        launched = await launchUrl(
          Uri.parse(url),
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {
        launched = false;
      }
      if (!launched && context.mounted) {
        await showErrorDialog(context, '无法打开浏览器，请手动访问：\n$url');
      }
    }
  }
}
