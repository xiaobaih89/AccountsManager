import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../app_state.dart';
import '../../core/record_merge_conflict.dart';
import '../../core/records.dart';
import '../time_utils.dart';
import '../widgets/cloud_sync_conflict_dialog.dart';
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
      await widget.state.runCloudDownloadOnly();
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
      if (choice == 'both') await widget.state.resolveConflictKeepBoth(n.guid);
      if (choice == 'skip') widget.state.removeConflictFlag(n.guid);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('处理失败：$e')));
    }
  }

  Future<void> _openEditor({PrivateNote? existing}) async {
    if (existing != null && existing.imageMd5 != null && existing.imageMd5!.isNotEmpty) {
      await widget.state.ensureRecordImageLocal(existing.guid);
    }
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
      await widget.state.afterRecordSaved(created.guid);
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
      await widget.state.afterRecordSaved(existing.guid, plainBefore: plainBefore);
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered();
    final conflicts = widget.state.cloudConflictGuids;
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
          IconButton(onPressed: () => _openEditor(), icon: const Icon(Icons.add)),
        ],
      ),
      body: Column(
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
              child: items.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: const [
                        SizedBox(height: 120),
                        Center(child: Text('暂无可解密的笔记')),
                      ],
                    )
                  : ListView.separated(
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: items.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final n = items[i];
                        final warn = conflicts.contains(n.guid);
                        return ListTile(
                          leading: Icon(n.isPinned ? Icons.push_pin : Icons.lock),
                          title: Text(n.title.isEmpty ? '(未命名)' : n.title),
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
                                  if (v == 'edit') await _openEditor(existing: n);
                                  if (v == 'del') {
                                    if (!context.mounted) return;
                                    final ok = await showDialog<bool>(
                                          context: context,
                                          builder: (dialogContext) => AlertDialog(
                                            title: const Text('删除笔记？'),
                                            content: Text('将删除：${n.title}'),
                                            actions: [
                                              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
                                              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('删除')),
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
                                  const PopupMenuItem(value: 'edit', child: Text('编辑')),
                                  const PopupMenuItem(value: 'del', child: Text('删除')),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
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
                  child: GestureDetector(
                    onTap: () => showRecordImageViewer(context, imageBytes: _pickedImageBytes!, guid: widget.existing?.guid ?? 'new'),
                    child: Image.memory(_pickedImageBytes!, height: 120, fit: BoxFit.contain),
                  ),
                )
              else if (hadImage && !_clearImage && widget.existing != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: FutureBuilder<Uint8List?>(
                    future: widget.state.vault.decryptNoteImageBytes(widget.existing!),
                    builder: (ctx, snap) {
                      final b = snap.data;
                      if (b == null) return const Text('（配图加载中…）');
                      return GestureDetector(
                        onTap: () => showRecordImageViewer(context, imageBytes: b, guid: widget.existing!.guid),
                        child: Image.memory(b, height: 120, fit: BoxFit.contain),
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
