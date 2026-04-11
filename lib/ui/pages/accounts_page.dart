import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../app_state.dart';
import '../../core/password_generator.dart';
import '../../core/record_merge_conflict.dart';
import '../../core/records.dart';
import '../record_image_loader.dart';
import '../time_utils.dart';
import '../widgets/cloud_sync_conflict_dialog.dart';
import '../widgets/obscuring_text_field.dart';
import '../widgets/record_image_thumbnail.dart';
import '../widgets/record_image_viewer.dart';

class AccountsPage extends StatefulWidget {
  const AccountsPage({super.key, required this.state});

  final AppState state;

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  bool _toolbarRefreshBusy = false;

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

  Future<void> _onRefresh() async {
    await widget.state.reload();
    if (!mounted) return;
    if (await widget.state.isS3Configured) {
      final leaseMsg = await widget.state.runCloudDownloadOnly();
      if (!mounted) return;
      if (leaseMsg != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(leaseMsg)));
      }
    }
  }

  /// 桌面端无法用鼠标「下拉」触发 [RefreshIndicator]，用工具栏按钮执行相同逻辑。
  Future<void> _refreshFromToolbar() async {
    if (_toolbarRefreshBusy) return;
    setState(() => _toolbarRefreshBusy = true);
    try {
      await _onRefresh();
    } finally {
      if (mounted) setState(() => _toolbarRefreshBusy = false);
    }
  }

  Future<void> _copy(String label, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    final seconds = widget.state.settings.clipboardClearSeconds;
    if (seconds > 0) {
      Future.delayed(Duration(seconds: seconds), () async {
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

  Future<void> _showConflictDialog(AccountRecord a) async {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => const Center(child: CircularProgressIndicator()),
    );
    RecordMergeConflict? detail;
    try {
      detail = await widget.state.loadCloudConflictComparison(a.guid);
    } finally {
      if (mounted) Navigator.of(context).pop();
    }
    if (!mounted) return;

    final conflict = detail ??
        RecordMergeConflict(
          guid: a.guid,
          type: 'account',
          existingUpdatedAt: a.updatedAt,
          incomingUpdatedAt: 0,
          existingJson: a.toJson(),
          incomingJson: null,
        );

    final choice = await showCloudSyncConflictDialog(context, conflict);
    if (!mounted || choice == null) return;
    try {
      if (choice == 'local') await widget.state.resolveConflictApplyLocal(a.guid);
      if (choice == 'remote') await widget.state.resolveConflictApplyRemote(a.guid);
      if (choice == 'both') await widget.state.resolveConflictKeepBoth(a.guid);
      if (choice == 'skip') widget.state.removeConflictFlag(a.guid);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('处理失败：$e')));
    }
  }

  Future<void> _openEditor({AccountRecord? existing}) async {
    Map<String, Object?>? plainBefore;
    if (existing != null) {
      plainBefore = existing.toJson();
    }
    if (!mounted) return;
    final result = await showDialog<_AccountEditorResult>(
      context: context,
      builder: (_) => _AccountEditorDialog(state: widget.state, existing: existing),
    );
    if (result == null) return;
    if (existing == null) {
      var created = await widget.state.vault.createAccount(
        title: result.title,
        username: result.username,
        password: result.password,
        phone: result.phone,
        email: result.email,
        tags: result.tags,
        remark: result.remark,
      );
      if (result.newImageBytes != null) {
        created = await widget.state.vault.setAccountImageFromBytes(created, result.newImageBytes!);
      }
      await widget.state.reload();
      final leaseMsg = await widget.state.afterRecordSaved(created.guid);
      if (mounted && leaseMsg != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(leaseMsg)));
      }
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
      await widget.state.reload();
      var cur = widget.state.vault.accounts.firstWhere((a) => a.guid == existing.guid);
      if (result.clearImage) {
        cur = await widget.state.vault.clearAccountImage(cur);
      }
      if (result.newImageBytes != null) {
        await widget.state.vault.setAccountImageFromBytes(cur, result.newImageBytes!);
      }
      await widget.state.reload();
      final leaseMsg = await widget.state.afterRecordSaved(existing.guid, plainBefore: plainBefore);
      if (mounted && leaseMsg != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(leaseMsg)));
      }
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered();
    final conflicts = widget.state.cloudConflictGuids;
    return Scaffold(
      appBar: AppBar(
        title: const Text('账号'),
        actions: [
          IconButton(
            tooltip: '重新载入（已配云同步则仅下载）；触摸屏可从列表顶部下拉',
            onPressed: _toolbarRefreshBusy ? null : _refreshFromToolbar,
            icon: _toolbarRefreshBusy
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
          ),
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
            child: RefreshIndicator(
              onRefresh: _onRefresh,
              child: items.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: const [
                        SizedBox(height: 120),
                        Center(child: Text('暂无可解密的账号数据')),
                      ],
                    )
                  : ListView.separated(
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: items.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final a = items[i];
                        final warn = conflicts.contains(a.guid);
                        return ListTile(
                          title: Text(a.title.isEmpty ? '(未命名)' : a.title),
                          subtitle: Text('${a.username}  ·  ${daysAgoText(a.updatedAt)}'),
                          leading: Icon(a.isPinned ? Icons.push_pin : Icons.vpn_key),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '复制账号',
                                icon: const Icon(Icons.person_outline),
                                onPressed: () => _copy('账号', a.username),
                              ),
                              IconButton(
                                tooltip: '复制密码',
                                icon: const Icon(Icons.key_outlined),
                                onPressed: () async {
                                  await _copy('密码', a.password);
                                  await widget.state.vault.markAccountUsed(a);
                                  await widget.state.reload();
                                },
                              ),
                              if (warn)
                                IconButton(
                                  tooltip: '云不一致',
                                  icon: const Icon(Icons.warning_amber_rounded, color: Colors.amber),
                                  onPressed: () => _showConflictDialog(a),
                                ),
                              PopupMenuButton<String>(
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
                            ],
                          ),
                          onTap: () => _openDetails(a),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openDetails(AccountRecord a) async {
    final matches = widget.state.vault.accounts.where((x) => x.guid == a.guid).toList();
    final acc = matches.isEmpty ? a : matches.first;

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
              Text(acc.title.isEmpty ? '(未命名)' : acc.title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 6),
              Text(daysAgoText(acc.updatedAt), style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
              if (acc.imageMd5 != null && acc.imageMd5!.isNotEmpty) ...[
                _AccountDetailSheetImage(state: widget.state, acc: acc),
              ],
              _kv('账号', acc.username),
              const SizedBox(height: 8),
              _kv('密码', '••••••••'),
              const SizedBox(height: 8),
              if (acc.phone.isNotEmpty) _kv('手机', acc.phone),
              if (acc.email.isNotEmpty) _kv('邮箱', acc.email),
              if (acc.tags.isNotEmpty) _kv('标签', acc.tags.join(', ')),
              if (acc.remark.isNotEmpty) _kv('备注', acc.remark),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: OutlinedButton.icon(onPressed: () => _copy('账号', acc.username), icon: const Icon(Icons.copy), label: const Text('复制账号'))),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () async {
                        await _copy('密码', acc.password);
                        await widget.state.vault.markAccountUsed(acc);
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

/// 账号详情底部配图：解密 [Future] 只创建一次，避免 BottomSheet 重建时重复解密。
class _AccountDetailSheetImage extends StatefulWidget {
  const _AccountDetailSheetImage({required this.state, required this.acc});

  final AppState state;
  final AccountRecord acc;

  @override
  State<_AccountDetailSheetImage> createState() => _AccountDetailSheetImageState();
}

class _AccountDetailSheetImageState extends State<_AccountDetailSheetImage> {
  late final Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    _future = loadAccountDetailImage(widget.state, widget.acc);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (ctx, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: RecordImagePlaceholder(height: 160, borderRadius: BorderRadius.circular(8)),
          );
        }
        if (snap.hasError) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('配图加载失败：${snap.error}'),
          );
        }
        final bytes = snap.data;
        if (bytes == null) {
          return const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('配图不可用（请下拉同步后重试）'),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: SizedBox(
            width: double.infinity,
            height: 160,
            child: RecordImageThumbnail(
              bytes: bytes,
              height: 160,
              fit: BoxFit.cover,
              borderRadius: BorderRadius.circular(8),
              onTap: () => showRecordImageViewer(context, imageBytes: bytes, guid: widget.acc.guid),
            ),
          ),
        );
      },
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
    this.newImageBytes,
    this.clearImage = false,
  });

  final String title;
  final String username;
  final String password;
  final String phone;
  final String email;
  final List<String> tags;
  final String remark;
  final Uint8List? newImageBytes;
  final bool clearImage;
}

class _AccountEditorDialog extends StatefulWidget {
  const _AccountEditorDialog({required this.state, required this.existing});

  final AppState state;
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

  PasswordGenOptions gen = PasswordGenOptions(length: 8);
  final _picker = ImagePicker();
  Uint8List? _pickedImageBytes;
  bool _clearImage = false;

  late final Future<Uint8List?> _existingImageDecryptFuture;

  @override
  void initState() {
    super.initState();
    final a = widget.existing;
    if (a != null && a.imageMd5 != null && a.imageMd5!.isNotEmpty) {
      _existingImageDecryptFuture = loadAccountDetailImage(widget.state, a);
    } else {
      _existingImageDecryptFuture = Future<Uint8List?>.value(null);
    }
  }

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
      password.text = generatePassword(gen);
    });
  }

  Future<void> _pickImage() async {
    final x = await _picker.pickImage(source: ImageSource.gallery);
    if (x == null) return;
    final bytes = await x.readAsBytes();
    setState(() {
      _pickedImageBytes = bytes;
      _clearImage = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final hadImage = widget.existing?.imageMd5 != null && widget.existing!.imageMd5!.isNotEmpty;
    return AlertDialog(
      title: Text(widget.existing == null ? '新增账号' : '编辑账号'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: title, decoration: const InputDecoration(labelText: '网址/APP名', border: OutlineInputBorder())),
              const SizedBox(height: 8),
              TextField(controller: username, decoration: const InputDecoration(labelText: '账号', border: OutlineInputBorder())),
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton.icon(onPressed: _pickImage, icon: const Icon(Icons.image_outlined), label: const Text('选择配图')),
                  const SizedBox(width: 8),
                  if (hadImage || _pickedImageBytes != null)
                    TextButton(
                      onPressed: () => setState(() {
                        _pickedImageBytes = null;
                        _clearImage = true;
                      }),
                      child: const Text('清除配图'),
                    ),
                ],
              ),
              if (_pickedImageBytes != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: RecordImageThumbnail(bytes: _pickedImageBytes!, height: 100),
                )
              else if (hadImage && !_clearImage && widget.existing != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: FutureBuilder<Uint8List?>(
                    future: _existingImageDecryptFuture,
                    builder: (ctx, snap) {
                      if (snap.connectionState != ConnectionState.done) {
                        return const RecordImagePlaceholder(height: 100, borderRadius: BorderRadius.all(Radius.circular(8)));
                      }
                      if (snap.hasError) {
                        return Text('配图加载失败：${snap.error}');
                      }
                      final b = snap.data;
                      if (b == null) {
                        return const Text('（当前无本地配图，保存前可重新选择）');
                      }
                      return RecordImageThumbnail(bytes: b, height: 100);
                    },
                  ),
                ),
              const SizedBox(height: 8),
              ObscuringTextField(
                controller: password,
                decoration: const InputDecoration(labelText: '密码', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      initialValue: gen.length,
                      decoration: const InputDecoration(labelText: '长度', border: OutlineInputBorder()),
                      items: const [
                        DropdownMenuItem(value: 8, child: Text('8 位')),
                        DropdownMenuItem(value: 12, child: Text('12 位')),
                        DropdownMenuItem(value: 16, child: Text('16 位')),
                        DropdownMenuItem(value: 24, child: Text('24 位')),
                      ],
                      onChanged: (v) {
                        if (v == null) return;
                        setState(() => gen.length = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(onPressed: _gen, icon: const Icon(Icons.password), label: const Text('生成')),
                ],
              ),
              CheckboxListTile(
                value: gen.includeLetters,
                onChanged: (v) => setState(() => gen.includeLetters = v ?? false),
                title: const Text('包含字母（小写）'),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
              CheckboxListTile(
                value: gen.includeUppercase,
                onChanged: (v) => setState(() => gen.includeUppercase = v ?? false),
                title: const Text('包含大写'),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
              CheckboxListTile(
                value: gen.includeSpecial,
                onChanged: (v) => setState(() => gen.includeSpecial = v ?? false),
                title: const Text('包含特殊字符'),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
              CheckboxListTile(
                value: gen.replaceAmbiguous,
                onChanged: (v) => setState(() => gen.replaceAmbiguous = v ?? false),
                title: const Text('替换易混淆字符'),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
              const SizedBox(height: 8),
              TextField(controller: phone, decoration: const InputDecoration(labelText: '关联手机', border: OutlineInputBorder())),
              const SizedBox(height: 8),
              TextField(controller: email, decoration: const InputDecoration(labelText: '关联邮箱', border: OutlineInputBorder())),
              const SizedBox(height: 8),
              TextField(controller: tags, decoration: const InputDecoration(labelText: '标签（逗号分隔）', border: OutlineInputBorder())),
              const SizedBox(height: 8),
              TextField(
                controller: remark,
                decoration: const InputDecoration(labelText: '备注', border: OutlineInputBorder()),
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
                newImageBytes: _pickedImageBytes,
                clearImage: _clearImage,
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
