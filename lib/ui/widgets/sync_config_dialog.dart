import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_state.dart';
import '../../core/sync_config_link.dart';

/// 导出云同步配置：生成一条用主密码加密的链接，可复制或存成 .txt。
///
/// 用弹窗展示而不是直接复制到剪贴板，是因为链接里含云同步凭据——
/// 让用户先看到它、知道它是什么，再决定怎么发送。
Future<void> showSyncConfigExportDialog(BuildContext context, {required AppState state}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _SyncConfigExportDialog(state: state),
  );
}

/// 从链接或 .txt 文件导入云同步配置。导入成功返回 true。
Future<bool?> showSyncConfigImportDialog(BuildContext context, {required AppState state}) {
  return showDialog<bool>(
    context: context,
    builder: (_) => _SyncConfigImportDialog(state: state),
  );
}

class _SyncConfigExportDialog extends StatefulWidget {
  const _SyncConfigExportDialog({required this.state});
  final AppState state;

  @override
  State<_SyncConfigExportDialog> createState() => _SyncConfigExportDialogState();
}

class _SyncConfigExportDialogState extends State<_SyncConfigExportDialog> {
  String? _link;
  String? _error;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _generate();
  }

  Future<void> _generate() async {
    try {
      final config = await widget.state.settings.readS3Config();
      if (config.isBlank) {
        setState(() {
          _busy = false;
          _error = '当前还没有填写云同步配置，先在下面填好 Endpoint / Bucket / 密钥再导出。';
        });
        return;
      }
      final link = await SyncConfigLink.encode(
        config,
        widget.state.vault.keys.configKey,
      );
      if (!mounted) return;
      setState(() {
        _link = link;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '生成失败：$e';
        _busy = false;
      });
    }
  }

  Future<void> _copy() async {
    final link = _link;
    if (link == null) return;
    await Clipboard.setData(ClipboardData(text: link));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制。发送到另一台设备后，在「从链接导入」里粘贴即可。')),
    );
  }

  Future<void> _saveAsTxt() async {
    final link = _link;
    if (link == null) return;
    final content = SyncConfigLink.toReadableFile(link);
    final bytes = Uint8List.fromList(utf8.encode(content));
    try {
      final path = await FilePicker.platform.saveFile(
        dialogTitle: '保存云同步配置',
        fileName: 'accounts-manager-sync-config.txt',
        bytes: bytes,
      );
      if (path == null) return;
      // 桌面端 saveFile 只返回路径，需要自己写；移动端传了 bytes 时已写入。
      final f = File(path);
      if (!await f.exists() || await f.length() != bytes.length) {
        await f.writeAsBytes(bytes, flush: true);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已保存：$path')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('导出云同步配置'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '这条链接里是加密后的云同步配置（Endpoint / Bucket / AccessKey / SecretKey），'
                '用当前主密码加密，拿到链接也需要主密码才能解开。',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 18, color: Theme.of(context).colorScheme.error),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '别发到公开群组或论坛。发完把消息删掉，导入后无需保留这条链接。',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_error != null)
                SelectableText(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    border: Border.all(color: Theme.of(context).dividerColor),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: SelectableText(
                    _link ?? '',
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11, height: 1.4),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        TextButton(
          onPressed: _link == null ? null : _saveAsTxt,
          child: const Text('保存为 .txt'),
        ),
        FilledButton(
          onPressed: _link == null ? null : _copy,
          child: const Text('复制链接'),
        ),
      ],
    );
  }
}

class _SyncConfigImportDialog extends StatefulWidget {
  const _SyncConfigImportDialog({required this.state});
  final AppState state;

  @override
  State<_SyncConfigImportDialog> createState() => _SyncConfigImportDialogState();
}

class _SyncConfigImportDialogState extends State<_SyncConfigImportDialog> {
  final _ctrl = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.single;
      String text;
      if (file.bytes != null) {
        text = utf8.decode(file.bytes!, allowMalformed: true);
      } else if (file.path != null) {
        text = await File(file.path!).readAsString();
      } else {
        if (!mounted) return;
        setState(() => _error = '无法读取所选文件');
        return;
      }
      if (!mounted) return;
      setState(() {
        _ctrl.text = text;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '读取文件失败：$e');
    }
  }

  Future<void> _import() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final config = await SyncConfigLink.decode(
        _ctrl.text,
        widget.state.vault.keys.configKey,
      );
      await widget.state.settings.applyS3Config(config);
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e is SyncConfigLinkException ? e.message : '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('从链接导入云同步配置'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '粘贴在另一台设备上生成的配置链接，或直接选择一个 .txt 配置文件。',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _ctrl,
                minLines: 3,
                maxLines: 6,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                decoration: const InputDecoration(
                  labelText: '配置链接',
                  hintText: 'amcfg://v1.…',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _busy ? null : _pickFile,
                  icon: const Icon(Icons.folder_open, size: 18),
                  label: const Text('选择 .txt 文件'),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 4),
                SelectableText(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('取消')),
        FilledButton(
          onPressed: _busy ? null : _import,
          child: _busy
              ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('导入'),
        ),
      ],
    );
  }
}
