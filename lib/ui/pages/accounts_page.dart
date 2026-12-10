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
import '../url_utils.dart';
import '../widgets/cloud_sync_conflict_dialog.dart';
import '../widgets/folder_dialogs.dart';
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
  /// 已展开的分组。默认空集合 = **全部折叠**（用户要求默认不展开）。
  final Set<String> _expanded = <String>{};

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
          a.url,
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

  /// 复制链接：链接不算敏感凭据，但仍走统一的复制提示。
  ///
  /// 返回 true 表示确实复制到了东西（详情页据此关闭面板）。
  Future<bool> _copyLink(String text) async {
    final url = extractUrl(text);
    if (url == null) {
      if (mounted) _showCopyableError('这条记录没有可复制的网址');
      return false;
    }
    await ClipboardGuard.copySensitive(url.toString());
    final seconds = widget.state.settings.clipboardClearSeconds;
    if (seconds > 0) {
      Future.delayed(Duration(seconds: seconds), ClipboardGuard.clearIfOurs);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('链接已复制（$seconds 秒后清空）')));
    }
    return true;
  }

  /// 在默认浏览器打开链接。返回 true 表示已经成功交给浏览器。
  ///
  /// 失败时给出**具体原因**（没填网址 / 识别不出 / 系统没有可用程序），
  /// 而不是「点了没反应」。
  Future<bool> _openLink(String text) async {
    try {
      final err = await openLinkOrError(text);
      if (err == null) return true;
      if (!mounted) return false;
      _showCopyableError(err);
      return false;
    } catch (e) {
      if (!mounted) return false;
      _showCopyableError('打开链接失败：$e');
      return false;
    }
  }

  /// 复制密码并记录一次使用（列表行 / 菜单 / 详情面板共用）。
  ///
  /// 详情面板会先收起面板再调它，所以这里任何一步失败都必须自己提示，
  /// 不能把异常抛给已关闭面板的调用方。
  Future<void> _copyAndMarkPasswordUsed(AccountRecord a) async {
    try {
      await _copy('密码', a.password);
    } catch (e) {
      if (mounted) _showCopyableError('复制密码失败：$e');
      return;
    }
    try {
      await widget.state.vault.markAccountUsed(a);
      await widget.state.reload();
    } catch (e) {
      if (mounted) _showCopyableError('已复制，但记录使用次数失败：$e');
    }
  }

  /// [_copy] 的容错版本：失败时提示而不是抛异常。
  Future<void> _copySafe(String label, String text) async {
    try {
      await _copy(label, text);
    } catch (e) {
      if (mounted) _showCopyableError('复制$label失败：$e');
    }
  }

  /// [_copyLink] 的容错版本。
  Future<void> _copyLinkSafe(String text) async {
    try {
      final ok = await _copyLink(text);
      if (!ok && mounted) _showCopyableError('这条记录没有可复制的网址');
    } catch (e) {
      if (mounted) _showCopyableError('复制链接失败：$e');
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
        url: result.url,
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
        url: result.url,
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
                hintText: '搜索：名称、网址、账号、手机、邮箱、标签、备注',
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
      if (_expanded.contains(f.id)) {
        for (var i = 0; i < items.length; i++) {
          rows.add(_AccountRow.account(items[i], stripe: i));
        }
      }
    }
    final uncategorized = _inFolder(null);
    if (vault.folders.isNotEmpty) {
      rows.add(_AccountRow.uncategorized(uncategorized.length));
      if (_expanded.contains(_kUncatKey)) {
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
    final collapsed = !_expanded.contains(key);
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
                  _expanded.add(key);
                } else {
                  _expanded.remove(key);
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

  Future<void> _pickFolderColor(AccountFolder f) async {
    final picked = await pickFolderColor(context, folderName: f.name, current: f.color);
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
    final scheme = Theme.of(context).colorScheme;
    // 「网址/应用名」统一以 linkText 为准：填了网址就用网址，没填则回退名称。
    final linkText = a.linkText;
    final hasLink = linkText.trim().isNotEmpty;
    return ListTile(
      tileColor: _stripeTint(stripe),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      title: Row(
        children: [
          Flexible(
            child: Text(
              a.title.isEmpty ? '(未命名)' : a.title,
              style: const TextStyle(fontWeight: FontWeight.w600),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          // 标题右侧的复制图标：网址/应用名是常用信息，放行内比翻菜单快。
          // 名称与网址都为空时不给点（没有东西可复制）。
          if (hasLink)
            IconButton(
              tooltip: '复制网址/应用名',
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
              padding: EdgeInsets.zero,
              iconSize: 17,
              icon: const Icon(Icons.content_copy_outlined),
              onPressed: () => _copy('网址/应用名', linkText),
            ),
        ],
      ),
      subtitle: Text('${a.username}  ·  ${daysAgoText(a.updatedAt)}'),
      leading: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: a.isPinned ? scheme.primary.withValues(alpha: 0.10) : scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(
          a.isPinned ? Icons.push_pin : Icons.vpn_key,
          size: 19,
          color: a.isPinned ? scheme.primary : scheme.onSurfaceVariant,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '复制账号',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.person_outline, size: 20),
            onPressed: () => _copy('账号', a.username),
          ),
          IconButton(
            tooltip: '复制密码',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.key_outlined, size: 20),
            onPressed: () => _copyAndMarkPasswordUsed(a),
          ),
          if (hasUrl(linkText))
            IconButton(
              tooltip: '在浏览器打开链接',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.open_in_new, size: 20),
              onPressed: () => _openLink(linkText),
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
              if (v == 'copy_pass') await _copyAndMarkPasswordUsed(a);
              if (v == 'copy_title') await _copy('网址/应用名', linkText);
              if (v == 'copy_link') await _copyLink(linkText);
              if (v == 'open_link') await _openLink(linkText);
              if (v == 'add_link') await _openEditor(existing: a);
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
              PopupMenuItem(
                value: 'copy_title',
                // 名称与网址都为空时没有可复制的内容，直接置灰
                enabled: hasLink,
                child: const Text('复制网址/应用名'),
              ),
              if (hasUrl(linkText)) ...[
                const PopupMenuItem(value: 'copy_link', child: Text('复制链接')),
                const PopupMenuItem(value: 'open_link', child: Text('在浏览器打开链接')),
              ] else
                const PopupMenuItem(value: 'add_link', child: Text('添加网址…')),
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
    final name = await askFolderName(context, title: '新建文件夹');
    if (name == null || !mounted) return;
    await _runFolderOp('新建文件夹', () => widget.state.vault.createFolder(name));
  }

  Future<void> _renameFolder(AccountFolder f) async {
    final name = await askFolderName(context, title: '重命名文件夹', initial: f.name);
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

  Future<void> _openDetails(AccountRecord a) async {
    final matches = widget.state.vault.accounts.where((x) => x.guid == a.guid).toList();
    final acc = matches.isEmpty ? a : matches.first;
    final link = acc.linkText;
    final linkUri = extractUrl(link);

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetCtx) {
        // 复制/打开之后自动收起面板：否则面板仍盖在列表上，还得再点一次关闭。
        // 用户可能在 await 期间自己划掉面板，所以这里容错，别让 pop 抛异常。
        void closeSheet() {
          try {
            final nav = Navigator.of(sheetCtx);
            if (nav.canPop()) nav.pop();
          } catch (_) {/* 面板已经不在了 */}
        }

        return Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 8,
            bottom: 16 + MediaQuery.of(sheetCtx).viewInsets.bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(acc.title.isEmpty ? '(未命名)' : acc.title, style: Theme.of(sheetCtx).textTheme.titleLarge),
              const SizedBox(height: 6),
              Text(daysAgoText(acc.updatedAt), style: Theme.of(sheetCtx).textTheme.bodySmall),
              const SizedBox(height: 12),
              if (acc.imageMd5 != null && acc.imageMd5!.isNotEmpty) ...[
                _AccountDetailSheetImage(state: widget.state, acc: acc),
              ],
              _kv('账号', acc.username),
              const SizedBox(height: 8),
              _kv('密码', '••••••••'),
              // 网址单独一行：名称是「谁」，网址是「去哪」，分开显示才不会互相干扰。
              if (linkUri != null) ...[
                const SizedBox(height: 8),
                _kv('网址', linkUri.toString()),
              ] else ...[
                // 没填网址时不留空白：明确告诉用户这里可以补，并给一键入口。
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(
                      width: 72,
                      child: Text('网址', style: TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: () {
                            closeSheet();
                            unawaited(_openEditor(existing: acc));
                          },
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('未填写 —— 点此添加网址'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              if (acc.phone.isNotEmpty) _kv('手机', acc.phone),
              if (acc.email.isNotEmpty) _kv('邮箱', acc.email),
              if (acc.tags.isNotEmpty) _kv('标签', acc.tags.join(', ')),
              if (acc.remark.isNotEmpty) _kv('备注', acc.remark),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      // 先收起面板，再做异步操作：面板消失不该被落库/计数拖住。
                      onPressed: () {
                        closeSheet();
                        unawaited(_copySafe('账号', acc.username));
                      },
                      icon: const Icon(Icons.copy),
                      label: const Text('复制账号'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        closeSheet();
                        unawaited(_copyAndMarkPasswordUsed(acc));
                      },
                      icon: const Icon(Icons.copy),
                      label: const Text('复制密码'),
                    ),
                  ),
                ],
              ),
              if (linkUri != null) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          closeSheet();
                          unawaited(_copyLinkSafe(link));
                        },
                        icon: const Icon(Icons.link),
                        label: const Text('复制链接'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        // 先收起面板再交给浏览器：调起浏览器可能耗时数百毫秒，
                        // 面板先消失，点完就能看到窗口退场。
                        onPressed: () {
                          closeSheet();
                          unawaited(_openLink(link));
                        },
                        icon: const Icon(Icons.open_in_new),
                        label: const Text('打开链接'),
                      ),
                    ),
                  ],
                ),
              ],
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
    required this.url,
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
  final String url;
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
  late final url = TextEditingController(text: widget.existing?.url ?? '');
  late final username = TextEditingController(text: widget.existing?.username ?? '');
  late final password = TextEditingController(text: widget.existing?.password ?? '');
  late final phone = TextEditingController(text: widget.existing?.phone ?? '');
  late final email = TextEditingController(text: widget.existing?.email ?? '');
  late final tags = TextEditingController(text: (widget.existing?.tags ?? const <String>[]).join(','));
  late final remark = TextEditingController(text: widget.existing?.remark ?? '');

  /// 「名称」是否由网址自动识别填入。为 true 时改网址会同步更新名称；
  /// 用户手动改过名称就置 false，之后不再覆盖他的输入。
  bool _titleAutoFilled = false;

  /// 程序正在回填名称，避免把回填当成用户输入。
  bool _settingAutoTitle = false;

  /// 当前网址识别出的站点名（用于输入框下方的提示）。
  String? _detectedName;

  /// 「名称」框里填的其实是网址（用户的旧习惯），提示保存时会自动拆分。
  String? _titleLooksLikeUrl;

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
    // 老记录可能把网址写在「名称」里：进来就提示一下，保存时会自动拆开。
    if (a != null && a.url.trim().isEmpty) {
      final asUrl = normalizeUrlText(a.title);
      if (asUrl.isNotEmpty) _titleLooksLikeUrl = asUrl;
    } else {
      _detectedName = siteNameFromUrl(url.text);
      _titleAutoFilled = _detectedName != null && title.text.trim() == _detectedName;
    }
  }

  /// 网址变化：能识别出站点名就填进「名称」。
  ///
  /// 以下三种情况才覆盖名称，其余一律保留用户自己写的字：
  /// 1. 名称为空；
  /// 2. 名称是上一次自动填的（用户没手改过）；
  /// 3. 名称里存的其实是旧网址（老数据把网址写在名称里）。
  void _onUrlChanged(String v) {
    final name = siteNameFromUrl(v);
    final trimmed = v.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _detectedName = null;
        _titleLooksLikeUrl = null;
      });
      return;
    }
    if (name != null) {
      final cur = title.text.trim();
      final curIsLegacyUrl = normalizeUrlText(cur).isNotEmpty;
      if (cur.isEmpty || _titleAutoFilled || curIsLegacyUrl) {
        _settingAutoTitle = true;
        title.text = name;
        _settingAutoTitle = false;
        _titleAutoFilled = true;
      }
    }
    setState(() {
      _detectedName = name;
      // 名称已经被识别结果填好，就不再提示「看起来是网址」。
      if (_titleAutoFilled) _titleLooksLikeUrl = null;
    });
  }

  /// 名称变化：用户手改了名称就不再自动覆盖；若整段像网址则提示会自动拆分。
  void _onTitleChanged(String v) {
    if (_settingAutoTitle) return;
    final asUrl = normalizeUrlText(v);
    setState(() {
      _titleAutoFilled = false;
      _titleLooksLikeUrl = asUrl.isEmpty ? null : asUrl;
    });
  }

  /// 网址框右侧「试一下」：用系统浏览器验证地址能否打开。
  Future<void> _testOpenUrl() async {
    final err = await openLinkOrError(url.text);
    if (!mounted) return;
    if (err == null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
  }

  @override
  void dispose() {
    title.dispose();
    url.dispose();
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
              TextField(
                controller: title,
                decoration: InputDecoration(
                  labelText: '名称（APP 名或网站名）',
                  border: const OutlineInputBorder(),
                  helperText: _titleAutoFilled
                      ? '已按网址自动识别，可直接修改'
                      : (_titleLooksLikeUrl != null
                          ? '看起来是网址：保存时会拆成「名称 + 网址」，网址 = ${_titleLooksLikeUrl!}'
                          : null),
                  helperMaxLines: 2,
                ),
                onChanged: _onTitleChanged,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: url,
                decoration: InputDecoration(
                  labelText: '网址（选填，粘贴后自动识别名称）',
                  hintText: 'https://example.com',
                  border: const OutlineInputBorder(),
                  helperText: _detectedName != null ? '识别为：$_detectedName' : null,
                  suffixIcon: IconButton(
                    tooltip: '在浏览器中试打开',
                    icon: const Icon(Icons.open_in_new, size: 20),
                    onPressed: _testOpenUrl,
                  ),
                ),
                keyboardType: TextInputType.url,
                onChanged: _onUrlChanged,
              ),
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
            // 保存前统一归位：网址进 url，名称进 title。
            // 兼容两种输入习惯——网址填在「网址」框，或直接填在「名称」框。
            var outTitle = title.text.trim();
            var outUrl = normalizeUrlText(url.text);
            if (outUrl.isEmpty) {
              final fromTitle = normalizeUrlText(outTitle);
              if (fromTitle.isNotEmpty) {
                outUrl = fromTitle;
                outTitle = siteNameFromUrl(fromTitle) ?? outTitle;
              }
            }
            if (outTitle.isEmpty && outUrl.isNotEmpty) {
              outTitle = siteNameFromUrl(outUrl) ?? outUrl;
            }
            Navigator.pop(
              context,
              _AccountEditorResult(
                title: outTitle,
                url: outUrl,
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
