import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../app_state.dart';
import '../../core/clipboard_guard.dart';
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

  /// 折叠状态只存内存：属于查看偏好，不值得为它写库或参与同步。
  final Set<String> _collapsed = <String>{};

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
    await ClipboardGuard.copySensitive(text);
    final seconds = widget.state.settings.clipboardClearSeconds;
    if (seconds > 0) {
      Future.delayed(Duration(seconds: seconds), ClipboardGuard.clearIfOurs);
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
        folderId: result.folderId,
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
        // 换了文件夹时重置顺序位，否则会带着旧文件夹的序号插进新组。
        folderId: result.folderId,
        sortIndex: result.folderId == existing.folderId ? existing.sortIndex : 0,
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
    final searching = _searchCtrl.text.trim().isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const Text('账号'),
        actions: [
          if (!searching)
            IconButton(
              tooltip: '新建文件夹',
              onPressed: _createFolder,
              icon: const Icon(Icons.create_new_folder_outlined),
            ),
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
              child: searching ? _buildSearchResults() : _buildGroupedList(),
            ),
          ),
          if (widget.state.dbOpenDiagnosis != null) _readOnlyBanner(),
          if (widget.state.vault.undecryptableRows > 0) _undecryptableBanner(),
        ],
      ),
    );
  }

  // ── 列表构建 ────────────────────────────────────────────────────

  /// 数据库当前写不进去时的提示条。
  ///
  /// 打开阶段已经不再拦截解锁（能读就让你进来），这里是唯一能说明
  /// "为什么改完保存不上"的地方。诊断全文已写入数据目录与 %TEMP%。
  Widget _readOnlyBanner() {
    return Material(
      color: Theme.of(context).colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.lock_outline, size: 18, color: Theme.of(context).colorScheme.onErrorContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '数据库当前以只读方式打开，改动无法保存。'
                '已把诊断写入数据目录与 %TEMP%\\accounts_manager_db_diagnosis.txt。',
                style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 有记录解密失败时的提示条。
  ///
  /// 这类记录仍在库里（没被删），但当前密钥读不出来。以前完全静默，
  /// 用户只看到"数据少了几条"，无从判断是同步吃了还是解不开。
  Widget _undecryptableBanner() {
    final n = widget.state.vault.undecryptableRows;
    return Material(
      color: Theme.of(context).colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.lock_outline, size: 18, color: Theme.of(context).colorScheme.onErrorContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '有 $n 条记录无法用当前主密码解密，已保留在库中未删除。'
                '若刚切换过主密码或从云端拉取，可尝试重新同步。',
                style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 旧版排序：置顶 → 常用次数 → 最近使用 → 最近修改。
  /// 文件夹内所有 sortIndex 都是 0（从未手动排过）时沿用它，保证老用户
  /// 升级后看到的顺序和升级前一模一样。
  static int _legacyCompare(AccountRecord x, AccountRecord y) {
    if (x.isPinned != y.isPinned) return x.isPinned ? -1 : 1;
    final uc = y.useCount.compareTo(x.useCount);
    if (uc != 0) return uc;
    final lx = x.lastUsedAt ?? 0;
    final ly = y.lastUsedAt ?? 0;
    final lu = ly.compareTo(lx);
    if (lu != 0) return lu;
    return y.updatedAt.compareTo(x.updatedAt);
  }

  List<AccountRecord> _inFolder(String? folderId) {
    final list = widget.state.vault.accounts.where((a) => a.folderId == folderId).toList();
    if (list.any((a) => a.sortIndex > 0)) {
      list.sort((x, y) {
        if (x.isPinned != y.isPinned) return x.isPinned ? -1 : 1;
        final c = x.sortIndex.compareTo(y.sortIndex);
        return c != 0 ? c : y.updatedAt.compareTo(x.updatedAt);
      });
    } else {
      list.sort(_legacyCompare);
    }
    return list;
  }

  Widget _buildSearchResults() {
    final items = _filtered();
    if (items.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 120), Center(child: Text('没有匹配的账号'))],
      );
    }
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: items.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, i) => _accountTile(items[i], stripe: i),
    );
  }

  Widget _buildGroupedList() {
    final rows = _buildRows();
    if (rows.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 120), Center(child: Text('暂无可解密的账号数据'))],
      );
    }
    return ReorderableListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: rows.length,
      onReorderItem: (oldIndex, newIndex) => _onReorder(rows, oldIndex, newIndex),
      itemBuilder: (context, i) {
        final row = rows[i];
        final tile = row.account != null ? _accountTile(row.account!, stripe: row.stripe) : _folderTile(row);
        return KeyedSubtree(key: ValueKey(row.key), child: _wrapDrag(context, i, tile));
      },
    );
  }

  /// 桌面端：按住鼠标就能拖；移动端：长按后才进入拖拽。
  Widget _wrapDrag(BuildContext context, int index, Widget child) {
    final platform = Theme.of(context).platform;
    final touch = platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    return touch
        ? ReorderableDelayedDragStartListener(index: index, child: child)
        : ReorderableDragStartListener(index: index, child: child);
  }

  List<_AccountRow> _buildRows() {
    final vault = widget.state.vault;
    final rows = <_AccountRow>[];
    // 每个分组内单独计数：分组标题不参与交替，组内从默认背景重新开始。
    for (final f in vault.folders) {
      final items = _inFolder(f.id);
      rows.add(_AccountRow.folder(f, items.length));
      if (!_collapsed.contains(f.id)) {
        for (var i = 0; i < items.length; i++) {
          rows.add(_AccountRow.account(items[i], stripe: i));
        }
      }
    }
    final uncategorized = _inFolder(null);
    if (vault.folders.isNotEmpty) {
      rows.add(_AccountRow.uncategorized(uncategorized.length));
      if (!_collapsed.contains(_kUncatKey)) {
        for (var i = 0; i < uncategorized.length; i++) {
          rows.add(_AccountRow.account(uncategorized[i], stripe: i));
        }
      }
    } else {
      for (var i = 0; i < uncategorized.length; i++) {
        rows.add(_AccountRow.account(uncategorized[i], stripe: i));
      }
    }
    return rows;
  }

  static const String _kUncatKey = '_uncategorized';

  /// 拖拽落点 → 重新推导分组与顺序 → 落库。
  ///
  /// 不维护复杂的索引数学：直接按「离它最近的上方分组标题」决定归属，
  /// 然后把每一组的 guid 顺序原样交给 [VaultRepository.applyLayout]。
  Future<void> _onReorder(List<_AccountRow> rows, int oldIndex, int newIndex) async {
    // onReorderItem 的 newIndex 已按「先移除再插入」修正过，不要再自己 -1。
    if (oldIndex == newIndex) return;

    final mutable = List<_AccountRow>.of(rows);
    final moved = mutable.removeAt(oldIndex);
    mutable.insert(newIndex, moved);

    final folderOrder = <String>[];
    final byFolder = <String?, List<String>>{};
    String? current;
    for (final r in mutable) {
      if (r.folder != null) {
        folderOrder.add(r.folder!.id);
        current = r.folder!.id;
      } else if (r.isUncategorizedHeader) {
        current = null;
      } else if (r.account != null) {
        (byFolder[current] ??= <String>[]).add(r.account!.guid);
      }
    }

    // 被折叠的分组其账号不在 rows 里，保持原样：applyLayout 只动列出的 guid。
    try {
      await widget.state.vault.applyLayout(
        folderOrder: folderOrder,
        accountsByFolder: byFolder,
      );
      await widget.state.reload();
      if (mounted) setState(() {});
    } catch (e) {
      if (!mounted) return;
      _showCopyableError('调整顺序失败：$e');
    }
  }

  Widget _folderTile(_AccountRow row) {
    final folder = row.folder;
    final key = folder?.id ?? _kUncatKey;
    final collapsed = _collapsed.contains(key);
    final name = folder?.name ?? '未分类';
    final scheme = Theme.of(context).colorScheme;
    final accent = folder?.color == null ? null : Color(folder!.color!);
    final background = accent == null
        ? scheme.surfaceContainerHighest.withValues(alpha: 0.45)
        : accent.withValues(alpha: 0.14);
    return Container(
      decoration: BoxDecoration(
        color: background,
        // 左侧色条：即使折叠、或颜色很淡，也能一眼区分分组。
        border: accent == null ? null : Border(left: BorderSide(color: accent, width: 4)),
      ),
      child: ListTile(
        dense: true,
        leading: Icon(
          collapsed ? Icons.folder : Icons.folder_open,
          color: accent ?? scheme.primary,
        ),
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text('${row.count} 项'),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: collapsed ? '展开' : '折叠',
              icon: Icon(collapsed ? Icons.expand_more : Icons.expand_less),
              onPressed: () => setState(() {
                if (collapsed) {
                  _collapsed.remove(key);
                } else {
                  _collapsed.add(key);
                }
              }),
            ),
            if (folder != null)
              PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'rename') await _renameFolder(folder);
                  if (v == 'color') await _pickFolderColor(folder);
                  if (v == 'delete') await _deleteFolder(folder);
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'rename', child: Text('重命名')),
                  PopupMenuItem(value: 'color', child: Text('设置颜色…')),
                  PopupMenuItem(value: 'delete', child: Text('删除文件夹（账号不删）')),
                ],
              ),
          ],
        ),
      ),
    );
  }

  /// 可选颜色。用饱和中间调，浅色/深色主题下都能看清。
  static const List<int> _kFolderPalette = <int>[
    0xFFE53935, // 红
    0xFFFB8C00, // 橙
    0xFFFDD835, // 黄
    0xFF43A047, // 绿
    0xFF00ACC1, // 青
    0xFF1E88E5, // 蓝
    0xFF8E24AA, // 紫
    0xFF6D4C41, // 棕
  ];

  /// 返回 null=取消，-1=恢复默认，其余为颜色值。
  Future<void> _pickFolderColor(AccountFolder f) async {
    final picked = await showDialog<int>(
      context: context,
      builder: (dialogContext) {
        final current = f.color;
        return AlertDialog(
          title: Text('「${f.name}」颜色'),
          content: SizedBox(
            width: 320,
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final c in _kFolderPalette)
                  InkWell(
                    onTap: () => Navigator.pop(dialogContext, c),
                    customBorder: const CircleBorder(),
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: Color(c),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: current == c
                              ? Theme.of(dialogContext).colorScheme.onSurface
                              : Colors.transparent,
                          width: 3,
                        ),
                      ),
                      child: current == c
                          ? const Icon(Icons.check, color: Colors.white, size: 20)
                          : null,
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, -1),
              child: const Text('恢复默认'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
    if (picked == null || !mounted) return;
    await _runFolderOp(
      '设置文件夹颜色',
      () => widget.state.vault.setFolderColor(f.id, picked == -1 ? null : picked),
    );
  }

  /// 斑马纹底色：奇数行加一层极淡的中性色。
  ///
  /// 用 onSurface 而不是写死灰色，浅色/深色主题下都能自然融入；
  /// 透明度很低（3.5%），只起"引导视线横向对齐"的作用，不抢内容。
  Color? _stripeTint(int stripe) {
    if (stripe.isEven) return null;
    return Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.035);
  }

  Widget _accountTile(AccountRecord a, {int stripe = 0}) {
    final conflicts = widget.state.cloudConflictGuids;
    final warn = conflicts.contains(a.guid);
    return ListTile(
      tileColor: _stripeTint(stripe),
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
              if (v == 'move') {
                if (!mounted) return;
                await _pickFolderFor(a);
              }
              if (v == 'edit') await _openEditor(existing: a);
              if (v == 'del') await _confirmDelete(a);
            },
            itemBuilder: (context) => [
              const PopupMenuItem(value: 'copy_user', child: Text('复制账号')),
              const PopupMenuItem(value: 'copy_pass', child: Text('复制密码')),
              PopupMenuItem(value: 'pin', child: Text(a.isPinned ? '取消置顶' : '置顶')),
              const PopupMenuItem(value: 'move', child: Text('移动到文件夹…')),
              const PopupMenuDivider(),
              const PopupMenuItem(value: 'edit', child: Text('编辑')),
              const PopupMenuItem(value: 'del', child: Text('删除')),
            ],
          ),
        ],
      ),
      onTap: () => _openDetails(a),
    );
  }

  Future<void> _confirmDelete(AccountRecord a) async {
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
    if (!ok) return;
    await widget.state.vault.deleteAccount(a.guid);
    await widget.state.reload();
  }

  Future<void> _pickFolderFor(AccountRecord a) async {
    final folders = widget.state.vault.folders;
    final chosen = await showDialog<String?>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text('把「${a.title.isEmpty ? '(未命名)' : a.title}」移到'),
        children: [
          for (final f in folders)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, f.id),
              child: Text(f.name),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext, _kUncatKey),
            child: const Text('未分类'),
          ),
        ],
      ),
    );
    if (chosen == null || !mounted) return;
    await _runFolderOp(
      '移动到文件夹',
      () => widget.state.vault.moveAccountToFolder(
        a.guid,
        chosen == _kUncatKey ? null : chosen,
      ),
    );
  }

  Future<void> _createFolder() async {
    final name = await _askFolderName('新建文件夹');
    if (name == null || !mounted) return;
    await _runFolderOp('新建文件夹', () => widget.state.vault.createFolder(name));
  }

  Future<void> _renameFolder(AccountFolder f) async {
    final name = await _askFolderName('重命名文件夹', initial: f.name);
    if (name == null || !mounted) return;
    await _runFolderOp('重命名文件夹', () => widget.state.vault.renameFolder(f.id, name));
  }

  Future<void> _deleteFolder(AccountFolder f) async {
    if (!mounted) return;
    final ok = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text('删除文件夹「${f.name}」？'),
            content: const Text('里面的账号不会被删除，会退回「未分类」。'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('删除')),
            ],
          ),
        ) ??
        false;
    if (!ok || !mounted) return;
    await _runFolderOp('删除文件夹', () => widget.state.vault.deleteFolder(f.id));
  }

  /// 统一执行文件夹写操作：成功后 reload + setState，失败**必须把错误显示出来**。
  ///
  /// 之前这里是裸 await：release 下 assert 不生效、异常又被事件循环吞掉，
  /// 表现就是「点了没反应」——用户完全看不到发生了什么。
  Future<void> _runFolderOp(String label, Future<void> Function() op) async {
    try {
      await op();
      await widget.state.reload();
      if (mounted) setState(() {});
    } catch (e) {
      if (!mounted) return;
      _showCopyableError('$label失败：$e');
    }
  }

  /// 失败提示带一个「复制」按钮——用户要能把完整异常发给开发者。
  void _showCopyableError(String text) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(text),
        duration: const Duration(seconds: 12),
        action: SnackBarAction(
          label: '复制',
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: text));
          },
        ),
      ),
    );
  }

  Future<String?> _askFolderName(String title, {String initial = ''}) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _FolderNameDialog(title: title, initial: initial),
    );
    final trimmed = result?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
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
    this.folderId,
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

  /// null 表示「未分类」。
  final String? folderId;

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

  late String? _folderId = widget.existing?.folderId;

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
              if (widget.state.vault.folders.isNotEmpty)
                DropdownButtonFormField<String?>(
                  initialValue: _folderId,
                  decoration: const InputDecoration(labelText: '所属文件夹', border: OutlineInputBorder()),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('未分类')),
                    for (final f in widget.state.vault.folders)
                      DropdownMenuItem<String?>(value: f.id, child: Text(f.name)),
                  ],
                  onChanged: (v) => setState(() => _folderId = v),
                ),
              if (widget.state.vault.folders.isNotEmpty) const SizedBox(height: 8),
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
                folderId: _folderId,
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

/// 列表里的一行：文件夹标题（含「未分类」）或一个账号。
///
/// 拖拽时按「最近的上方标题」决定归属，因此标题与账号混在同一个
/// ReorderableListView 里，不做嵌套列表。
class _AccountRow {
  _AccountRow.folder(AccountFolder this.folder, this.count)
      : account = null,
        isUncategorizedHeader = false,
        stripe = 0;

  _AccountRow.uncategorized(this.count)
      : folder = null,
        account = null,
        isUncategorizedHeader = true,
        stripe = 0;

  _AccountRow.account(AccountRecord this.account, {this.stripe = 0})
      : folder = null,
        count = 0,
        isUncategorizedHeader = false;

  final AccountFolder? folder;
  final AccountRecord? account;
  final bool isUncategorizedHeader;
  final int count;

  /// 该账号在所属分组内的序号（0 起），用于斑马纹：偶数行保持默认背景，
  /// 奇数行加一层很淡的底色，长列表横向对齐时不容易串行。
  final int stripe;

  String get key {
    final f = folder;
    if (f != null) return 'folder:${f.id}';
    if (isUncategorizedHeader) return 'folder:__uncategorized';
    return 'account:${account!.guid}';
  }
}

/// 新建 / 重命名文件夹的输入框。
///
/// 必须是独立的 StatefulWidget：如果把 TextEditingController 建在调用方，
/// showDialog 返回时弹窗的退场动画还没结束，此时 dispose() 会让仍在重建的
/// TextField 用到已销毁的 controller（A TextEditingController was used after
/// being disposed），进而抛异常、后续的落库与刷新都不会执行——
/// 表现就是「点确定没反应，文件夹建不出来」。
class _FolderNameDialog extends StatefulWidget {
  const _FolderNameDialog({required this.title, this.initial = ''});

  final String title;
  final String initial;

  @override
  State<_FolderNameDialog> createState() => _FolderNameDialogState();
}

class _FolderNameDialogState extends State<_FolderNameDialog> {
  late final TextEditingController _ctrl = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _ctrl.text);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        decoration: const InputDecoration(labelText: '文件夹名', border: OutlineInputBorder()),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _submit, child: const Text('确定')),
      ],
    );
  }
}

