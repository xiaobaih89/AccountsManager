import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_state.dart';
import '../../core/password_generator.dart';
import '../../core/records.dart';
import '../time_utils.dart';

class AccountsPage extends StatefulWidget {
  const AccountsPage({super.key, required this.state});

  final AppState state;

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  List<AccountRecord> _filtered() {
    final q = _searchCtrl.text.trim().toLowerCase();
    var list = widget.state.vault.accounts;
    if (q.isNotEmpty) {
      list = list.where((a) {
        final hay = [
          a.title,
          a.username,
          a.phone,
          a.email,
          a.tags.join(' '),
          a.remark,
        ].join(' ').toLowerCase();
        return hay.contains(q);
      }).toList();
    } else {
      list = [...list];
    }

    list.sort((x, y) {
      if (x.isPinned != y.isPinned) return x.isPinned ? -1 : 1;
      // Common-first heuristic: higher useCount then newer lastUsedAt then updatedAt
      final uc = y.useCount.compareTo(x.useCount);
      if (uc != 0) return uc;
      final lx = x.lastUsedAt ?? 0;
      final ly = y.lastUsedAt ?? 0;
      final lu = ly.compareTo(lx);
      if (lu != 0) return lu;
      return y.updatedAt.compareTo(x.updatedAt);
    });
    return list;
  }

  Future<void> _copy(String label, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    final seconds = widget.state.settings.clipboardClearSeconds;
    if (seconds > 0) {
      Future.delayed(Duration(seconds: seconds), () async {
        // Best-effort clear: only clear if still same content.
        final current = await Clipboard.getData(Clipboard.kTextPlain);
        if (current?.text == text) {
          await Clipboard.setData(const ClipboardData(text: ''));
        }
      });
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$label 已复制（$seconds 秒后清空）')));
    }
  }

  Future<void> _openEditor({AccountRecord? existing}) async {
    final result = await showDialog<_AccountEditorResult>(
      context: context,
      builder: (_) => _AccountEditorDialog(existing: existing),
    );
    if (result == null) return;
    if (existing == null) {
      await widget.state.vault.createAccount(
        title: result.title,
        username: result.username,
        password: result.password,
        phone: result.phone,
        email: result.email,
        tags: result.tags,
        remark: result.remark,
      );
    } else {
      await widget.state.vault.updateAccount(existing.copyWith(
            title: result.title,
            username: result.username,
            password: result.password,
            phone: result.phone,
            email: result.email,
            tags: result.tags,
            remark: result.remark,
          ));
    }
    await widget.state.reload();
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered();
    return Scaffold(
      appBar: AppBar(
        title: const Text('账号'),
        actions: [
          IconButton(
            tooltip: '新增',
            onPressed: () => _openEditor(),
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: TextField(
              controller: _searchCtrl,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: '搜索：网址/APP名、账号、手机、邮箱、标签、备注',
                border: OutlineInputBorder(),
              ),
              onChanged: (_) {
                _debounce?.cancel();
                _debounce = Timer(const Duration(milliseconds: 120), () {
                  if (mounted) setState(() {});
                });
              },
            ),
          ),
          Expanded(
            child: items.isEmpty
                ? const Center(child: Text('暂无可解密的账号数据'))
                : ListView.separated(
                    itemCount: items.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final a = items[i];
                      return ListTile(
                        title: Text(a.title.isEmpty ? '(未命名)' : a.title),
                        subtitle: Text('${a.username}  ·  ${daysAgoText(a.updatedAt)}'),
                        leading: Icon(a.isPinned ? Icons.push_pin : Icons.vpn_key),
                        trailing: PopupMenuButton<String>(
                          onSelected: (v) async {
                            if (v == 'copy_user') await _copy('账号', a.username);
                            if (v == 'copy_pass') {
                              await _copy('密码', a.password);
                              await widget.state.vault.markAccountUsed(a);
                              await widget.state.reload();
                            }
                            if (v == 'pin') {
                              await widget.state.vault.togglePinnedAccount(a);
                              await widget.state.reload();
                            }
                            if (v == 'edit') await _openEditor(existing: a);
                            if (v == 'del') {
                              if (!context.mounted) return;
                              final ok = await showDialog<bool>(
                                    context: context,
                                    builder: (dialogContext) => AlertDialog(
                                      title: const Text('删除账号？'),
                                      content: Text('将删除：${a.title}'),
                                      actions: [
                                        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
                                        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('删除')),
                                      ],
                                    ),
                                  ) ??
                                  false;
                              if (ok) {
                                await widget.state.vault.deleteAccount(a.guid);
                                await widget.state.reload();
                              }
                            }
                          },
                          itemBuilder: (context) => [
                            const PopupMenuItem(value: 'copy_user', child: Text('复制账号')),
                            const PopupMenuItem(value: 'copy_pass', child: Text('复制密码')),
                            PopupMenuItem(value: 'pin', child: Text(a.isPinned ? '取消置顶' : '置顶')),
                            const PopupMenuDivider(),
                            const PopupMenuItem(value: 'edit', child: Text('编辑')),
                            const PopupMenuItem(value: 'del', child: Text('删除')),
                          ],
                        ),
                        onTap: () => _openDetails(a),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _openDetails(AccountRecord a) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) {
        return Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 8,
            bottom: 16 + MediaQuery.of(context).viewInsets.bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(a.title.isEmpty ? '(未命名)' : a.title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 6),
              Text(daysAgoText(a.updatedAt), style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
              _kv('账号', a.username),
              const SizedBox(height: 8),
              _kv('密码', '••••••••'),
              const SizedBox(height: 8),
              if (a.phone.isNotEmpty) _kv('手机', a.phone),
              if (a.email.isNotEmpty) _kv('邮箱', a.email),
              if (a.tags.isNotEmpty) _kv('标签', a.tags.join(', ')),
              if (a.remark.isNotEmpty) _kv('备注', a.remark),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: OutlinedButton.icon(onPressed: () => _copy('账号', a.username), icon: const Icon(Icons.copy), label: const Text('复制账号'))),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () async {
                        await _copy('密码', a.password);
                        await widget.state.vault.markAccountUsed(a);
                        await widget.state.reload();
                      },
                      icon: const Icon(Icons.copy),
                      label: const Text('复制密码'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _kv(String k, String v) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 72, child: Text(k, style: const TextStyle(fontWeight: FontWeight.w600))),
        Expanded(child: SelectableText(v)),
      ],
    );
  }
}

class _AccountEditorResult {
  _AccountEditorResult({
    required this.title,
    required this.username,
    required this.password,
    required this.phone,
    required this.email,
    required this.tags,
    required this.remark,
  });

  final String title;
  final String username;
  final String password;
  final String phone;
  final String email;
  final List<String> tags;
  final String remark;
}

class _AccountEditorDialog extends StatefulWidget {
  const _AccountEditorDialog({required this.existing});

  final AccountRecord? existing;

  @override
  State<_AccountEditorDialog> createState() => _AccountEditorDialogState();
}

class _AccountEditorDialogState extends State<_AccountEditorDialog> {
  late final title = TextEditingController(text: widget.existing?.title ?? '');
  late final username = TextEditingController(text: widget.existing?.username ?? '');
  late final password = TextEditingController(text: widget.existing?.password ?? '');
  late final phone = TextEditingController(text: widget.existing?.phone ?? '');
  late final email = TextEditingController(text: widget.existing?.email ?? '');
  late final tags = TextEditingController(text: (widget.existing?.tags ?? const <String>[]).join(','));
  late final remark = TextEditingController(text: widget.existing?.remark ?? '');

  PasswordStrength strength = PasswordStrength(length: 16, uppercase: true, lowercase: true, digits: true, symbols: true);

  @override
  void dispose() {
    title.dispose();
    username.dispose();
    password.dispose();
    phone.dispose();
    email.dispose();
    tags.dispose();
    remark.dispose();
    super.dispose();
  }

  void _gen() {
    setState(() {
      password.text = generatePassword(strength);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? '新增账号' : '编辑账号'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: title, decoration: const InputDecoration(labelText: '网址/APP名')),
              const SizedBox(height: 8),
              TextField(controller: username, decoration: const InputDecoration(labelText: '账号')),
              const SizedBox(height: 8),
              TextField(controller: password, decoration: const InputDecoration(labelText: '密码')),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: _strengthPicker()),
                  const SizedBox(width: 8),
                  FilledButton.icon(onPressed: _gen, icon: const Icon(Icons.password), label: const Text('生成')),
                ],
              ),
              const SizedBox(height: 8),
              TextField(controller: phone, decoration: const InputDecoration(labelText: '关联手机')),
              const SizedBox(height: 8),
              TextField(controller: email, decoration: const InputDecoration(labelText: '关联邮箱')),
              const SizedBox(height: 8),
              TextField(controller: tags, decoration: const InputDecoration(labelText: '标签（逗号分隔）')),
              const SizedBox(height: 8),
              TextField(
                controller: remark,
                decoration: const InputDecoration(labelText: '备注'),
                maxLines: 3,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: () {
            Navigator.pop(
              context,
              _AccountEditorResult(
                title: title.text.trim(),
                username: username.text.trim(),
                password: password.text,
                phone: phone.text.trim(),
                email: email.text.trim(),
                tags: tags.text
                    .split(',')
                    .map((e) => e.trim())
                    .where((e) => e.isNotEmpty)
                    .toSet()
                    .toList(),
                remark: remark.text.trim(),
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }

  Widget _strengthPicker() {
    return DropdownButtonFormField<int>(
      // ignore: deprecated_member_use
      value: strength.length,
      decoration: const InputDecoration(labelText: '强度', border: OutlineInputBorder()),
      items: const [
        DropdownMenuItem(value: 12, child: Text('12 位（常规）')),
        DropdownMenuItem(value: 16, child: Text('16 位（推荐）')),
        DropdownMenuItem(value: 24, child: Text('24 位（高强度）')),
      ],
      onChanged: (v) {
        if (v == null) return;
        setState(() {
          strength = PasswordStrength(length: v, uppercase: true, lowercase: true, digits: true, symbols: true);
        });
      },
    );
  }
}

