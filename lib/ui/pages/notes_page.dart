import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../core/records.dart';
import '../time_utils.dart';

class NotesPage extends StatefulWidget {
  const NotesPage({super.key, required this.state});

  final AppState state;

  @override
  State<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends State<NotesPage> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;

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

  Future<void> _openEditor({PrivateNote? existing}) async {
    final result = await showDialog<_NoteEditorResult>(
      context: context,
      builder: (_) => _NoteEditorDialog(existing: existing),
    );
    if (result == null) return;
    if (existing == null) {
      await widget.state.vault.createNote(title: result.title, content: result.content, tags: result.tags);
    } else {
      await widget.state.vault.updateNote(PrivateNote(
        guid: existing.guid,
        updatedAt: existing.updatedAt,
        title: result.title,
        content: result.content,
        tags: result.tags,
        isPinned: existing.isPinned,
      ));
    }
    await widget.state.reload();
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered();
    return Scaffold(
      appBar: AppBar(
        title: const Text('私密笔记'),
        actions: [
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
            child: items.isEmpty
                ? const Center(child: Text('暂无可解密的笔记'))
                : ListView.separated(
                    itemCount: items.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final n = items[i];
                      return ListTile(
                        leading: Icon(n.isPinned ? Icons.push_pin : Icons.lock),
                        title: Text(n.title.isEmpty ? '(未命名)' : n.title),
                        subtitle: Text(daysAgoText(n.updatedAt)),
                        onTap: () => _openEditor(existing: n),
                        trailing: PopupMenuButton<String>(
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
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _NoteEditorResult {
  _NoteEditorResult({required this.title, required this.content, required this.tags});
  final String title;
  final String content;
  final List<String> tags;
}

class _NoteEditorDialog extends StatefulWidget {
  const _NoteEditorDialog({required this.existing});
  final PrivateNote? existing;

  @override
  State<_NoteEditorDialog> createState() => _NoteEditorDialogState();
}

class _NoteEditorDialogState extends State<_NoteEditorDialog> {
  late final title = TextEditingController(text: widget.existing?.title ?? '');
  late final content = TextEditingController(text: widget.existing?.content ?? '');
  late final tags = TextEditingController(text: (widget.existing?.tags ?? const <String>[]).join(','));

  @override
  void dispose() {
    title.dispose();
    content.dispose();
    tags.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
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
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

