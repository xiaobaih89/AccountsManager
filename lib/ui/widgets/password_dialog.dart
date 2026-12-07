import 'package:flutter/material.dart';

import '../../core/password_policy.dart';
import 'obscuring_text_field.dart';

/// 修改主密码对话框的返回值。
class ChangePasswordResult {
  const ChangePasswordResult({required this.current, required this.next});

  final String current;
  final String next;
}

/// 「创建主密码」对话框：两次输入 + 规则实时校验 + 强度条。
///
/// 返回 null 表示取消。调用方拿到的一定是满足 [PasswordPolicy] 全部强制规则的密码。
Future<String?> showCreateMasterPasswordDialog(
  BuildContext context, {
  required String title,
  String confirmLabel = '创建',
  String? note,
}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _CreatePasswordDialog(
      title: title,
      confirmLabel: confirmLabel,
      note: note,
    ),
  );
}

/// 「修改主密码」对话框：当前主密码 + 新主密码 + 确认。
Future<ChangePasswordResult?> showChangeMasterPasswordDialog(BuildContext context) {
  return showDialog<ChangePasswordResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const _ChangePasswordDialog(),
  );
}

/// 单字段主密码确认框（导出/导入等敏感操作前的二次确认）。
Future<String?> showPasswordConfirmDialog(
  BuildContext context, {
  required String title,
  String? description,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _ConfirmPasswordDialog(title: title, description: description),
  );
}

class _ConfirmPasswordDialog extends StatefulWidget {
  const _ConfirmPasswordDialog({required this.title, this.description});

  final String title;
  final String? description;

  @override
  State<_ConfirmPasswordDialog> createState() => _ConfirmPasswordDialogState();
}

class _ConfirmPasswordDialogState extends State<_ConfirmPasswordDialog> {
  final _pw = TextEditingController();

  @override
  void dispose() {
    _pw.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.description != null) ...[
              Text(widget.description!, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
            ],
            ObscuringTextField(
              controller: _pw,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '主密码',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: () => Navigator.pop(context, _pw.text),
          child: const Text('确定'),
        ),
      ],
    );
  }
}

class _CreatePasswordDialog extends StatefulWidget {
  const _CreatePasswordDialog({
    required this.title,
    required this.confirmLabel,
    this.note,
  });

  final String title;
  final String confirmLabel;
  final String? note;

  @override
  State<_CreatePasswordDialog> createState() => _CreatePasswordDialogState();
}

class _CreatePasswordDialogState extends State<_CreatePasswordDialog> {
  final _pw = TextEditingController();
  final _confirm = TextEditingController();

  @override
  void initState() {
    super.initState();
    _pw.addListener(_rebuild);
    _confirm.addListener(_rebuild);
  }

  void _rebuild() => setState(() {});

  @override
  void dispose() {
    _pw.dispose();
    _confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final eval = PasswordPolicy.evaluate(_pw.text, confirm: _confirm.text);
    final canSubmit = eval.isValid;

    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.note != null) ...[
                Text(widget.note!, style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 12),
              ],
              ObscuringTextField(
                controller: _pw,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '主密码',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              ObscuringTextField(
                controller: _confirm,
                decoration: const InputDecoration(
                  labelText: '再次输入主密码',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              _StrengthBar(score: eval.score, label: eval.strengthLabel),
              const SizedBox(height: 12),
              for (final r in eval.rules) _RuleLine(rule: r),
              const SizedBox(height: 8),
              Text(
                '忘记主密码将无法恢复任何数据——没有找回入口，也没有后门。',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: canSubmit ? () => Navigator.pop(context, _pw.text) : null,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _ChangePasswordDialog extends StatefulWidget {
  const _ChangePasswordDialog();

  @override
  State<_ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends State<_ChangePasswordDialog> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();

  @override
  void initState() {
    super.initState();
    _next.addListener(_rebuild);
    _confirm.addListener(_rebuild);
  }

  void _rebuild() => setState(() {});

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final eval = PasswordPolicy.evaluate(_next.text, confirm: _confirm.text);
    final canSubmit = eval.isValid && _current.text.isNotEmpty;

    return AlertDialog(
      title: const Text('修改主密码'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '新主密码会重新加密整库；旧库会保留为 .bak 文件，不会删除。',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              ObscuringTextField(
                controller: _current,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '当前主密码',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              ObscuringTextField(
                controller: _next,
                decoration: const InputDecoration(
                  labelText: '新主密码',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              ObscuringTextField(
                controller: _confirm,
                decoration: const InputDecoration(
                  labelText: '再次输入新主密码',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              _StrengthBar(score: eval.score, label: eval.strengthLabel),
              const SizedBox(height: 12),
              for (final r in eval.rules) _RuleLine(rule: r),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: canSubmit
              ? () => Navigator.pop(
                    context,
                    ChangePasswordResult(current: _current.text, next: _next.text),
                  )
              : null,
          child: const Text('修改'),
        ),
      ],
    );
  }
}

class _RuleLine extends StatelessWidget {
  const _RuleLine({required this.rule});

  final PasswordRule rule;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final passed = rule.passed;
    final advisory = rule.level == PasswordRuleLevel.advisory;
    final color = passed
        ? scheme.primary
        : (advisory ? Colors.orange.shade700 : scheme.error);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            passed ? Icons.check_circle_outline : Icons.radio_button_unchecked,
            size: 15,
            color: color,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              rule.label,
              style: TextStyle(fontSize: 12, color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class _StrengthBar extends StatelessWidget {
  const _StrengthBar({required this.score, required this.label});

  final int score;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = [
      Theme.of(context).colorScheme.error,
      Colors.deepOrange,
      Colors.orange,
      Colors.lightGreen,
      Colors.green,
    ];
    final color = colors[score.clamp(0, 4)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text('强度：$label', style: TextStyle(fontSize: 12, color: color)),
            const Spacer(),
            Text('${score + 1}/5', style: TextStyle(fontSize: 12, color: color)),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: (score + 1) / 5,
            minHeight: 6,
            backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
      ],
    );
  }
}
