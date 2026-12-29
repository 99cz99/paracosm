import 'package:flutter/material.dart';

import '../../data/assistant_tools.dart';

/// Persisted execution state of a write/delete [AssistantAction] attached to an
/// assistant chat message.
enum AssistantActionStatus { pending, applied, dismissed, failed }

/// Confirmation card shown below an assistant reply for each proposed write or
/// delete action. Users review the change summary/details and explicitly tap
/// "应用修改" or "确认删除" before any database mutation occurs.
class AssistantActionCard extends StatefulWidget {
  const AssistantActionCard({
    super.key,
    required this.action,
    required this.status,
    this.statusMessage,
    required this.onApply,
    required this.onDismiss,
  });

  final AssistantAction action;
  final AssistantActionStatus status;
  final String? statusMessage;
  final Future<void> Function() onApply;
  final Future<void> Function() onDismiss;

  @override
  State<AssistantActionCard> createState() => _AssistantActionCardState();
}

class _AssistantActionCardState extends State<AssistantActionCard> {
  bool _expanded = false;
  bool _busy = false;

  Future<void> _handleApply() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onApply();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleDismiss() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onDismiss();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDelete = widget.action.isDestructive;
    final badgeBg = isDelete ? cs.errorContainer : cs.primaryContainer;
    final badgeFg = isDelete ? cs.onErrorContainer : cs.onPrimaryContainer;

    return Container(
      margin: const EdgeInsets.only(left: 48, right: 16, top: 6, bottom: 4),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDelete
              ? cs.error.withValues(alpha: 0.35)
              : cs.outlineVariant.withValues(alpha: 0.7),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: badgeBg,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    widget.action.badgeLabel,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: badgeFg,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.action.displayTitle,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ),
                IconButton(
                  icon: Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                  ),
                  visualDensity: VisualDensity.compact,
                  tooltip: _expanded ? '收起详情' : '查看详情',
                  onPressed: () => setState(() => _expanded = !_expanded),
                ),
              ],
            ),
            if (_expanded) ...[
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SelectableText(
                  widget.action.detailPreview,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            _buildFooter(context, cs, isDelete),
          ],
        ),
      ),
    );
  }

  Widget _buildFooter(BuildContext context, ColorScheme cs, bool isDelete) {
    if (widget.status == AssistantActionStatus.applied) {
      return Row(
        children: [
          Icon(Icons.check_circle, size: 16, color: cs.primary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              widget.statusMessage ?? '已应用修改',
              style: TextStyle(fontSize: 12.5, color: cs.primary),
            ),
          ),
        ],
      );
    }
    if (widget.status == AssistantActionStatus.dismissed) {
      return Text(
        '已忽略此操作',
        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.status == AssistantActionStatus.failed &&
            (widget.statusMessage?.isNotEmpty ?? false)) ...[
          Text(
            widget.statusMessage!,
            style: TextStyle(fontSize: 12, color: cs.error),
          ),
          const SizedBox(height: 6),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: _busy ? null : _handleDismiss,
              child: const Text('忽略'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              style: isDelete
                  ? FilledButton.styleFrom(
                      backgroundColor: cs.error,
                      foregroundColor: cs.onError,
                    )
                  : null,
              onPressed: _busy ? null : _handleApply,
              child: _busy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      widget.status == AssistantActionStatus.failed
                          ? '重试'
                          : (isDelete ? '确认删除' : '应用修改'),
                    ),
            ),
          ],
        ),
      ],
    );
  }
}
