import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../app_state.dart';
import '../record_image_loader.dart';
import '../../core/record_merge_conflict.dart';
import '../../core/records.dart';
import '../time_utils.dart';
import '../widgets/cloud_sync_conflict_dialog.dart';
import '../widgets/folder_dialogs.dart';
import '../widgets/record_image_thumbnail.dart';
import '../widgets/record_image_viewer.dart';

class NotesPage extends StatefulWidget {
  const NotesPage({super.key, required this.state});

  final AppState state;

  @override
  State<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends State<NotesPage> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  bool _toolbarRefreshBusy = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  List<PrivateNote> _filtered() {
    final q = _searchCtrl.text.trim().toLowerCase();
    var list = widget.state.vault.notes;
    if (q.isNotEmpty) {
      list = list.where((n) {
        final hay = [n.title, n.content, n.tags.join(' ')].join(' ').toLowerCase();
        return hay.contains(q);
      }).toList();
    } else {
      list = [...list];
    }
    list.sort((x, y) {
      if (x.isPinned != y.isPinned) return x.isPinned ? -1 : 1;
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

  Future<void> _refreshFromToolbar() async {
    if (_toolbarRefreshBusy) return;
    setState(() => _toolbarRefreshBusy = true);
    try {
      await _onRefresh();
    } finally {
      if (mounted) setState(() => _toolbarRefreshBusy = false);
    }
  }

  /// 斑马纹底色：奇数行加一层极淡的中性色，方便长列表横向对齐。
  Color? _stripeTint(int index) {
    if (index.isEven) return null;
    return Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.035);
  }

  Future<void> _showConflictDialog(PrivateNote n) async {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => const Center(child: CircularProgressIndicator()),
    );
    RecordMergeConflict? detail;
    try {
      detail = await widget.state.loadCloudConflictComparison(n.guid);
    } finally {
      if (mounted) Navigator.of(context).pop();
    }
    if (!mounted) return;

    final conflict = detail ??
        RecordMergeConflict(
          guid: n.guid,
          type: 'note',
          existingUpdatedAt: n.updatedAt,
          incomingUpdatedAt: 0,
          existingJson: n.toJson(),
          incomingJson: null,
        );

    final choice = await showCloudSyncConflictDialog(context, conflict);
    if (!mounted || choice == null) return;
    try {
      if (choice == 'local') await widget.state.resolveConflictApplyLocal(n.guid);
      if (choice == 'remote') await widget.state.resolveConflictApplyRemote(n.guid);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('处理失败：$e')));
    }
  }

  Future<void> _openEditor({PrivateNote? existing}) async {
    Map<String, Object?>? plainBefore;
    if (existing != null) {
      plainBefore = existing.toJson();
    }
    if (!mounted) return;
    final result = await showDialog<_NoteEditorResult>(
      context: context,
      builder: (_) => _NoteEditorDialog(state: widget.state, existing: existing),
    );
    if (result == null) return;
    if (existing == null) {
      var created = await widget.state.vault.createNote(title: result.title, content: result.content, tags: result.tags);
      if (result.newImageBytes != null) {
        created = await widget.state.vault.setNoteImageFromBytes(created, result.newImageBytes!);
      }
      await widget.state.reload();
      final leaseMsg = await widget.state.afterRecordSaved(created.guid);
      if (mounted && leaseMsg != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(leaseMsg)));
      }
    } else {
      await widget.state.vault.updateNote(existing.copyWith(
        title: result.title,
        content: result.content,
        tags: result.tags,
      ));
      await widget.state.reload();
      var cur = widget.state.vault.notes.firstWhere((n) => n.guid == existing.guid);
      if (result.clearImage) {
        cur = await widget.state.vault.clearNoteImage(cur);
      }
      if (result.newImageBytes != null) {
        await widget.state.vault.setNoteImageFromBytes(cur, result.newImageBytes!);
      }
      await widget.state.reload();
      final leaseMsg = await widget.state.afterRecordSaved(existing.guid, plainBefore: plainBefore);
      if (mounted && leaseMsg != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(leaseMsg)));
      }
    }
    if (mounted) setState(() {});
  }

  // ── 文件夹（笔记专用，与账号互不影响）────────────────────────────

  static const String _kUncatKey = '_uncategorized';

  /// 已展开的分组。默认空集合 = 全部折叠。
  final Set<String> _expanded = <String>{};

  List<PrivateNote> _inFolder(String? folderId) {
    final list = widget.state.vault.notes.where((n) => n.folderId == folderId).toList();
    if (list.any((n) => n.sortIndex > 0)) {
      list.sort((x, y) {
        if (x.isPinned != y.isPinned) return x.isPinned ? -1 : 1;
        final c = x.sortIndex.compareTo(y.sortIndex);
        return c != 0 ? c : y.updatedAt.compareTo(x.updatedAt);
      });
    } else {
      list.sort((x, y) {
        if (x.isPinned != y.isPinned) return x.isPinned ? -1 : 1;
        return y.updatedAt.compareTo(x.updatedAt);
      });
    }
    return list;
  }

  List<_NoteRow> _buildRows() {
    final vault = widget.state.vault;
    final rows = <_NoteRow>[];
    for (final f in vault.noteFolders) {
      final items = _inFolder(f.id);
      rows.add(_NoteRow.folder(f, items.length));
      if (_expanded.contains(f.id)) {
        for (var i = 0; i < items.length; i++) {
          rows.add(_NoteRow.note(items[i], stripe: i));
        }
      }
    }
    final uncategorized = _inFolder(null);
    if (vault.noteFolders.isNotEmpty) {
      rows.add(_NoteRow.uncategorized(uncategorized.length));
      if (_expanded.contains(_kUncatKey)) {
        for (var i = 0; i < uncategorized.length; i++) {
          rows.add(_NoteRow.note(uncategorized[i], stripe: i));
        }
      }
    } else {
      for (var i = 0; i < uncategorized.length; i++) {
        rows.add(_NoteRow.note(uncategorized[i], stripe: i));
      }
    }
    return rows;
  }

  Widget _buildGroupedList() {
    final rows = _buildRows();
    if (rows.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 120), Center(child: Text('暂无可解密的笔记'))],
      );
    }
    return ReorderableListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: rows.length,
      onReorderItem: (oldIndex, newIndex) => _onReorder(rows, oldIndex, newIndex),
      itemBuilder: (context, i) {
        final row = rows[i];
        final tile = row.note != null ? _noteTile(row.note!, stripe: row.stripe) : _folderTile(row);
        return KeyedSubtree(key: ValueKey(row.key), child: _wrapDrag(context, i, tile));
      },
    );
  }

  Widget _wrapDrag(BuildContext context, int index, Widget child) {
    final platform = Theme.of(context).platform;
    final touch = platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    return touch
        ? ReorderableDelayedDragStartListener(index: index, child: child)
        : ReorderableDragStartListener(index: index, child: child);
  }

  Future<void> _onReorder(List<_NoteRow> rows, int oldIndex, int newIndex) async {
    if (oldIndex == newIndex) return;
    final mutable = List<_NoteRow>.of(rows);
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
      } else if (r.note != null) {
        (byFolder[current] ??= <String>[]).add(r.note!.guid);
      }
    }

    try {
      await widget.state.vault.applyNoteLayout(
        folderOrder: folderOrder,
        notesByFolder: byFolder,
      );
      await widget.state.reload();
      if (mounted) setState(() {});
    } catch (e) {
      if (!mounted) return;
      _showCopyableError('调整顺序失败：$e');
    }
  }

  Widget _buildSearchResults() {
    final items = _filtered();
    if (items.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 120), Center(child: Text('没有匹配的笔记'))],
      );
    }
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: items.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, i) => _noteTile(items[i], stripe: i),
    );
  }

  Widget _noteTile(PrivateNote n, {int stripe = 0}) {
    final warn = widget.state.cloudConflictGuids.contains(n.guid);
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      tileColor: _stripeTint(stripe),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      leading: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: n.isPinned ? scheme.primary.withValues(alpha: 0.10) : scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(
          n.isPinned ? Icons.push_pin : Icons.lock,
          size: 19,
          color: n.isPinned ? scheme.primary : scheme.onSurfaceVariant,
        ),
      ),
      title: Text(
        n.title.isEmpty ? '(未命名)' : n.title,
        style: const TextStyle(fontWeight: FontWeight.w600),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(daysAgoText(n.updatedAt)),
      onTap: () => _openEditor(existing: n),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (warn)
            IconButton(
              tooltip: '云不一致',
              icon: const Icon(Icons.warning_amber_rounded, color: Colors.amber),
              onPressed: () => _showConflictDialog(n),
            ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'pin') {
                await widget.state.vault.togglePinnedNote(n);
                await widget.state.reload();
              }
              if (v == 'move') {
                if (!mounted) return;
                await _pickFolderFor(n);
              }
              if (v == 'edit') await _openEditor(existing: n);
              if (v == 'del') {
                if (!mounted) return;
                final ok = await showDialog<bool>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        title: const Text('删除笔记？'),
                        content: Text('将删除：${n.title}'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(dialogContext, false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(dialogContext, true),
                            child: const Text('删除'),
                          ),
                        ],
                      ),
                    ) ??
                    false;
                if (ok) {
                  await widget.state.vault.deleteNote(n.guid);
                  await widget.state.reload();
                }
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(value: 'pin', child: Text(n.isPinned ? '取消置顶' : '置顶')),
              const PopupMenuItem(value: 'move', child: Text('移动到文件夹…')),
              const PopupMenuDivider(),
              const PopupMenuItem(value: 'edit', child: Text('编辑')),
              const PopupMenuItem(value: 'del', child: Text('删除')),
            ],
          ),
        ],
      ),
    );
  }

  Widget _folderTile(_NoteRow row) {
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
                  PopupMenuItem(value: 'delete', child: Text('删除文件夹（笔记不删）')),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _createFolder() async {
    final name = await askFolderName(context, title: '新建文件夹');
    if (name == null || !mounted) return;
    await _runFolderOp('新建文件夹', () => widget.state.vault.createNoteFolder(name));
  }

  Future<void> _renameFolder(AccountFolder f) async {
    final name = await askFolderName(context, title: '重命名文件夹', initial: f.name);
    if (name == null || !mounted) return;
    await _runFolderOp('重命名文件夹', () => widget.state.vault.renameNoteFolder(f.id, name));
  }

  Future<void> _deleteFolder(AccountFolder f) async {
    if (!mounted) return;
    final ok = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text('删除文件夹「${f.name}」？'),
            content: const Text('里面的笔记不会被删除，会退回「未分类」。'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('删除')),
            ],
          ),
        ) ??
        false;
    if (!ok || !mounted) return;
    await _runFolderOp('删除文件夹', () => widget.state.vault.deleteNoteFolder(f.id));
  }

  Future<void> _pickFolderColor(AccountFolder f) async {
    final picked = await pickFolderColor(context, folderName: f.name, current: f.color);
    if (picked == null || !mounted) return;
    await _runFolderOp(
      '设置文件夹颜色',
      () => widget.state.vault.setNoteFolderColor(f.id, picked == -1 ? null : picked),
    );
  }

  Future<void> _pickFolderFor(PrivateNote n) async {
    final folders = widget.state.vault.noteFolders;
    final chosen = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('移动到文件夹'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext, _kUncatKey),
            child: const Text('未分类'),
          ),
          for (final f in folders)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, f.id),
              child: Text(f.name),
            ),
        ],
      ),
    );
    if (chosen == null || !mounted) return;
    await _runFolderOp(
      '移动到文件夹',
      () => widget.state.vault.moveNoteToFolder(
        n.guid,
        chosen == _kUncatKey ? null : chosen,
      ),
    );
  }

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

  @override
  Widget build(BuildContext context) {
    final searching = _searchCtrl.text.trim().isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const Text('私密笔记'),
        actions: [
          IconButton(
            tooltip: '重新载入（已配云同步则仅下载）；触摸屏可从列表顶部下拉',
            onPressed: _toolbarRefreshBusy ? null : _refreshFromToolbar,
            icon: _toolbarRefreshBusy
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: '新建文件夹',
            onPressed: _createFolder,
            icon: const Icon(Icons.create_new_folder_outlined),
          ),
          IconButton(onPressed: () => _openEditor(), icon: const Icon(Icons.add)),
        ],
      ),
      // 桌面端宽窗口下居中限宽，避免列表与搜索框被拉成整屏一条。
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: TextField(
                  controller: _searchCtrl,
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索标题/内容/标签', border: OutlineInputBorder()),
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
            ],
          ),
        ),
      ),
    );
  }
}

class _NoteEditorResult {
  _NoteEditorResult({
    required this.title,
    required this.content,
    required this.tags,
    this.newImageBytes,
    this.clearImage = false,
  });
  final String title;
  final String content;
  final List<String> tags;
  final Uint8List? newImageBytes;
  final bool clearImage;
}

class _NoteEditorDialog extends StatefulWidget {
  const _NoteEditorDialog({required this.state, required this.existing});
  final AppState state;
  final PrivateNote? existing;

  @override
  State<_NoteEditorDialog> createState() => _NoteEditorDialogState();
}

class _NoteEditorDialogState extends State<_NoteEditorDialog> {
  late final title = TextEditingController(text: widget.existing?.title ?? '');
  late final content = TextEditingController(text: widget.existing?.content ?? '');
  late final tags = TextEditingController(text: (widget.existing?.tags ?? const <String>[]).join(','));

  final _picker = ImagePicker();
  Uint8List? _pickedImageBytes;
  bool _clearImage = false;

  late final Future<Uint8List?> _existingImageDecryptFuture;

  @override
  void initState() {
    super.initState();
    final n = widget.existing;
    if (n != null && n.imageMd5 != null && n.imageMd5!.isNotEmpty) {
      _existingImageDecryptFuture = loadNoteDetailImage(widget.state, n);
    } else {
      _existingImageDecryptFuture = Future<Uint8List?>.value(null);
    }
  }

  @override
  void dispose() {
    title.dispose();
    content.dispose();
    tags.dispose();
    super.dispose();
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
      title: Text(widget.existing == null ? '新增笔记' : '编辑笔记'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: title, decoration: const InputDecoration(labelText: '标题')),
              const SizedBox(height: 8),
              TextField(controller: tags, decoration: const InputDecoration(labelText: '标签（逗号分隔）')),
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
                  child: RecordImageThumbnail(
                    bytes: _pickedImageBytes!,
                    height: 120,
                    onTap: () => showRecordImageViewer(context, imageBytes: _pickedImageBytes!, guid: widget.existing?.guid ?? 'new'),
                  ),
                )
              else if (hadImage && !_clearImage && widget.existing != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: FutureBuilder<Uint8List?>(
                    future: _existingImageDecryptFuture,
                    builder: (ctx, snap) {
                      if (snap.connectionState != ConnectionState.done) {
                        return const RecordImagePlaceholder(height: 120, borderRadius: BorderRadius.all(Radius.circular(8)));
                      }
                      if (snap.hasError) {
                        return Text('配图加载失败：${snap.error}');
                      }
                      final b = snap.data;
                      if (b == null) {
                        return const Text('（无本地配图数据，请同步或重新选择图片）');
                      }
                      return RecordImageThumbnail(
                        bytes: b,
                        height: 120,
                        onTap: () => showRecordImageViewer(context, imageBytes: b, guid: widget.existing!.guid),
                      );
                    },
                  ),
                ),
              const SizedBox(height: 8),
              TextField(controller: content, decoration: const InputDecoration(labelText: '内容'), maxLines: 10),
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
              _NoteEditorResult(
                title: title.text.trim(),
                content: content.text,
                tags: tags.text
                    .split(',')
                    .map((e) => e.trim())
                    .where((e) => e.isNotEmpty)
                    .toSet()
                    .toList(),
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

/// 笔记列表的一行：文件夹标题 / 未分类标题 / 笔记本体。
///
/// 拖拽时按「最近的上方标题」决定归属，因此标题与笔记混在同一个
/// ReorderableListView 里，不做嵌套列表。
class _NoteRow {
  _NoteRow.folder(AccountFolder this.folder, this.count)
      : note = null,
        isUncategorizedHeader = false,
        stripe = 0;

  _NoteRow.uncategorized(this.count)
      : folder = null,
        note = null,
        isUncategorizedHeader = true,
        stripe = 0;

  _NoteRow.note(PrivateNote this.note, {this.stripe = 0})
      : folder = null,
        count = 0,
        isUncategorizedHeader = false;

  final AccountFolder? folder;
  final PrivateNote? note;
  final bool isUncategorizedHeader;
  final int count;
  final int stripe;

  String get key {
    final f = folder;
    if (f != null) return 'folder:${f.id}';
    if (isUncategorizedHeader) return 'folder:__uncategorized';
    return 'note:${note!.guid}';
  }
}
