import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../app_state.dart';
import '../../core/settings_service.dart';
import '../../core/security_service.dart';
import '../../core/record_merge_conflict.dart';
import '../../core/s3/s3_sync_lock.dart';
import '../../core/s3/s3_sync_service.dart';
import '../widgets/merge_conflict_dialog.dart';
import '../widgets/obscuring_text_field.dart';
import '../widgets/sync_config_dialog.dart';
import '../widgets/password_dialog.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.state});

  final AppState state;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _s3ActionBusy = false;

  Future<void> _runS3Test(BuildContext context) async {
    setState(() => _s3ActionBusy = true);
    try {
      final r = await S3SyncService.probeS3Configuration(widget.state.settings);
      if (!context.mounted) return;
      if (!r.success) {
        await Clipboard.setData(ClipboardData(text: r.clipboardReport));
      }
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            r.success ? r.shortMessage : '${r.shortMessage}，详细诊断已复制到剪贴板',
          ),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (e, st) {
      if (!context.mounted) return;
      final text = 'S3 测试未捕获异常\n$e\n$st';
      await Clipboard.setData(ClipboardData(text: text));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('测试过程出错，详情已复制到剪贴板'),
          duration: Duration(seconds: 5),
        ),
      );
    } finally {
      if (mounted) setState(() => _s3ActionBusy = false);
    }
  }

  Future<void> _runS3Sync(BuildContext context) async {
    setState(() => _s3ActionBusy = true);
    try {
      final svc = S3SyncService(
        settings: widget.state.settings,
        db: widget.state.db,
        crypto: widget.state.vault.crypto,
        vault: widget.state.vault,
      );
      await svc.sync(
        onConflict: (c) => _promptRecordMerge(
          c,
          incomingSideLabel: '云端',
          cancelLabel: '已取消同步',
        ),
      );
      // 同步成功 = 本轮所有冲突都已按用户选择处理完，标记要一起清掉，
      // 否则账号列表上的 ⚠️ 会一直留着，直到重启。
      widget.state.clearCloudConflicts();
      if (!context.mounted) return;
      await widget.state.reload();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('同步完成')));
      setState(() {});
    } on S3SyncLeaseHeldException catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } catch (e) {
      if (context.mounted) {
        final detail = 'AccountsManager 同步失败\n时间: ${DateTime.now().toIso8601String()}\n$e';
        await Clipboard.setData(ClipboardData(text: detail));
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('同步失败，错误摘要已复制到剪贴板'),
            duration: Duration(seconds: 5),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _s3ActionBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state.settings;
    return Scaffold(
      appBar: AppBar(
        title: const Text('设置'),
        actions: [
          TextButton(
            onPressed: () async {
              await widget.state.lock();
            },
            child: const Text('锁定'),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            children: [
          _sectionTitle('安全'),
          SwitchListTile(
            value: s.blockScreenshot,
            title: const Text('防截图/录屏'),
            subtitle: const Text('Windows/Android 尽力阻止截屏和录屏'),
            onChanged: (v) async {
              await s.setBlockScreenshot(v);
              await SecurityService.applyScreenshotProtection(v);
              if (mounted) setState(() {});
            },
          ),
          ListTile(
            title: const Text('剪贴板自动清空（秒）'),
            subtitle: Text('当前：${s.clipboardClearSeconds} 秒（0 表示不清空）'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              final v = await showDialog<int>(
                context: context,
                builder: (_) => _NumberPickerDialog(
                  title: '剪贴板清空时间（秒）',
                  initial: s.clipboardClearSeconds,
                  candidates: const [0, 5, 10, 15, 30, 60],
                ),
              );
              if (v == null) return;
              await s.setClipboardClearSeconds(v);
              if (mounted) setState(() {});
            },
          ),
          ListTile(
            title: const Text('闲置自动锁定'),
            subtitle: Text(
              s.autoLockMinutes <= 0
                  ? '已关闭——解锁后明文会一直留在内存里'
                  : '当前：闲置 ${s.autoLockMinutes} 分钟后自动锁定',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              final v = await showDialog<int>(
                context: context,
                builder: (_) => _NumberPickerDialog(
                  title: '闲置自动锁定（分钟）',
                  initial: s.autoLockMinutes,
                  candidates: const [0, 1, 5, 15, 30],
                ),
              );
              if (v == null) return;
              await s.setAutoLockMinutes(v);
              if (mounted) setState(() {});
            },
          ),
          SwitchListTile(
            value: s.lockOnBackground,
            title: const Text('切到后台立即锁定'),
            subtitle: const Text('Windows 最小化 / Android 切走后需要重新输入主密码'),
            onChanged: (v) async {
              await s.setLockOnBackground(v);
              if (mounted) setState(() {});
            },
          ),
          ListTile(
            title: const Text('修改主密码'),
            subtitle: const Text(
              '重新加密整库。旧库会改名保留为 .bak 文件，不会删除；'
              '修改后云端对象前缀会随之变化，旧前缀需自行清理。',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              final messenger = ScaffoldMessenger.of(context);
              final result = await showChangeMasterPasswordDialog(context);
              if (result == null || !mounted) return;
              setState(() => _s3ActionBusy = true);
              try {
                await widget.state.changeMasterPassword(
                  currentPassword: result.current,
                  newPassword: result.next,
                );
                messenger.showSnackBar(
                  const SnackBar(content: Text('主密码已修改，数据已用新密钥重新加密')),
                );
              } catch (e) {
                messenger.showSnackBar(SnackBar(content: Text('修改失败：$e')));
              } finally {
                if (mounted) setState(() => _s3ActionBusy = false);
              }
            },
          ),
          const SizedBox(height: 12),
          _sectionTitle('数据库'),
          ListTile(
            title: const Text('导出数据库'),
            subtitle: const Text('生成可迁移库：用云端密钥加密，跨设备需同一主密码'),
            trailing: const Icon(Icons.save_alt),
            onTap: () => _exportDatabase(context),
          ),
          ListTile(
            title: const Text('导入数据库'),
            subtitle: const Text('选择可迁移库文件，按 GUID 合并写入本机（成功前会尝试备份 .preimport 快照）'),
            trailing: const Icon(Icons.folder_open),
            onTap: () => _importDatabase(context),
          ),
          const SizedBox(height: 12),
          _sectionTitle('云同步（S3）'),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              'Endpoint 为服务根（不要把 Bucket 写进域名）。'
              '对象键为「所选文件夹/用户子目录/manifest.v1.json」等；用户子目录由应用根据 PIN 自动生成，无需填写。'
              '「路径寻址」关闭时改为 https://{Bucket}.{Endpoint主机}/对象键（虚拟主机），数据胶囊等常见。'
              'Region 留空时按 us-east-1 参与 SigV4（避免空 region 段导致部分兼容网关 401）；连接 AWS 真 S3 时请填写实际区域。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          SwitchListTile(
            value: s.s3UsePathStyle,
            title: const Text('S3 路径寻址（Path-Style）'),
            subtitle: const Text('关闭后使用虚拟主机风格；数据胶囊等遇 HTTP 401 请先点「测试连接」或尝试关闭此项'),
            onChanged: (v) async {
              await s.setS3UsePathStyle(v);
              if (mounted) setState(() {});
            },
          ),
          _textConfigTile(
            title: 'Endpoint（例如 https://s3.ap-southeast-1.amazonaws.com）',
            value: s.s3Endpoint,
            onSave: s.setS3Endpoint,
            validate: (v) {
              final t = v.trim();
              if (t.isEmpty) return null; // 允许清空
              if (t.startsWith('http://')) {
                return '必须使用 https://：http 会明文暴露 AccessKeyId 与请求签名';
              }
              if (!t.startsWith('https://')) return '须以 https:// 开头';
              return null;
            },
          ),
          _textConfigTile(
            title: 'Region（可留空；留空按 us-east-1 签名；兼容网关填任意占位也可）',
            value: s.s3Region,
            onSave: s.setS3Region,
          ),
          _textConfigTile(
            title: 'Bucket',
            value: s.s3Bucket,
            onSave: s.setS3Bucket,
          ),
          ListTile(
            title: const Text('对象根文件夹'),
            subtitle: Text(
              s.s3FolderBase.isEmpty ? '未设置' : '当前：${s.s3FolderBase}（应用会自动追加用户子目录）',
            ),
            trailing: const Icon(Icons.edit),
            onTap: () async {
              final v = await showDialog<String>(
                context: context,
                builder: (_) => _TextDialog(title: '对象根文件夹（仅一段路径，如 accounts_manager）', initial: s.s3FolderBase),
              );
              if (v == null) return;
              await s.setS3FolderBase(v);
              if (mounted) setState(() {});
            },
          ),
          ListTile(
            title: const Text('AccessKey / SecretKey'),
            subtitle: const Text('保存在系统安全存储中'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              final ok = await showDialog<bool>(context: context, builder: (_) => _S3KeysDialog(state: widget.state));
              if (ok == true) {
                // values are saved inside dialog via callbacks from state
              }
            },
          ),
          ListTile(
            title: const Text('导出配置链接'),
            subtitle: const Text('生成一条用当前主密码加密的链接，可在另一台设备上导入，免去手抄 AK/SK'),
            trailing: const Icon(Icons.ios_share),
            onTap: () async {
              await showSyncConfigExportDialog(context, state: widget.state);
            },
          ),
          ListTile(
            title: const Text('从链接导入'),
            subtitle: const Text('粘贴配置链接或选择 .txt 文件；需与导出时使用同一主密码'),
            trailing: const Icon(Icons.download_outlined),
            onTap: () async {
              final ok = await showSyncConfigImportDialog(context, state: widget.state);
              if (ok != true) return;
              if (!context.mounted) return;
              setState(() {});
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('已导入云同步配置，建议点「测试云同步配置」验证一次')),
              );
            },
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _s3ActionBusy ? null : () => _runS3Sync(context),
            icon: const Icon(Icons.sync),
            label: const Text('立即同步'),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 4),
            child: Text(
              _lastS3SyncLabel(s),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _s3ActionBusy ? null : () => _runS3Test(context),
            icon: const Icon(Icons.cloud_sync_outlined),
            label: const Text('测试云同步配置'),
          ),
        ],
          ),
        ),
      ),
    );
  }

  String _lastS3SyncLabel(SettingsService s) {
    final ms = s.s3LastSyncSuccessEpochMs;
    if (ms == null) return '上次同步成功：尚无记录';
    final local = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
    return '上次同步成功：${DateFormat('yyyy-MM-dd HH:mm:ss').format(local)}';
  }

  Future<RecordMergeDecision> _promptRecordMerge(
    RecordMergeConflict c, {
    required String incomingSideLabel,
    required String cancelLabel,
  }) async {
    if (!context.mounted) throw StateError(cancelLabel);
    final choice = await showRecordMergeConflictDialog(
      context,
      c,
      existingSideLabel: '本地',
      incomingSideLabel: incomingSideLabel,
    );
    if (choice == null) throw StateError(cancelLabel);
    return choice;
  }

  Widget _sectionTitle(String t) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 16,
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            t,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _textConfigTile({
    required String title,
    required String value,
    required Future<void> Function(String) onSave,
    String? Function(String)? validate,
  }) {
    return ListTile(
      title: Text(title),
      subtitle: Text(value.isEmpty ? '未设置' : value),
      trailing: const Icon(Icons.edit),
      onTap: () async {
        final v = await showDialog<String>(
          context: context,
          builder: (_) => _TextDialog(title: title, initial: value),
        );
        if (v == null) return;
        final problem = validate?.call(v);
        if (problem != null) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(problem)));
          return;
        }
        await onSave(v);
        if (mounted) setState(() {});
      },
    );
  }

  Future<void> _exportDatabase(BuildContext context) async {
    final pw = await showPasswordConfirmDialog(
      context,
      title: '导出可迁移库',
      description: '请输入当前主密码确认身份。',
    );
    if (pw == null) return;
    if (!context.mounted) return;

    final path = await FilePicker.platform.saveFile(
      dialogTitle: '导出可迁移数据库',
      fileName: 'accounts_manager.db',
    );
    if (path == null) return;
    try {
      await widget.state.exportPortableDatabase(path, pw);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已导出可迁移库')));
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('导出失败：$e')));
    }
  }

  Future<void> _importDatabase(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('确认导入数据库？'),
        content: const Text(
          '从「可迁移库」合并记录到本机：相同 GUID 且内容一致（忽略更新时间）会自动跳过。\n'
          '内容不一致时会逐项对比并询问处理方式，也可选择对剩余冲突一键处理。\n\n'
          '文件须为本应用「导出数据库」生成，且主密码与当前保险库一致。\n'
          '导入前会尝试将当前用户库文件复制为 .preimport 时间戳备份。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('继续')),
        ],
      ),
    );
    if (ok != true) return;

    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['db'],
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) return;
    final sourcePath = result.files.single.path;
    if (sourcePath == null || sourcePath.isEmpty) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('无法读取所选文件路径')));
      return;
    }

    if (!context.mounted) return;
    final pw = await showPasswordConfirmDialog(
      context,
      title: '导入可迁移库',
      description: '请输入当前主密码确认身份。',
    );
    if (pw == null) return;

    try {
      await widget.state.importPortableDatabase(
        sourcePath,
        pw,
        onConflict: (c) => _promptRecordMerge(
          c,
          incomingSideLabel: '导入',
          cancelLabel: '已取消导入',
        ),
      );
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('导入完成')));
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('导入失败：$e')));
    }
  }
}

class _TextDialog extends StatefulWidget {
  const _TextDialog({required this.title, required this.initial});
  final String title;
  final String initial;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final ctrl = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(controller: ctrl, decoration: const InputDecoration(border: OutlineInputBorder())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(context, ctrl.text.trim()), child: const Text('保存')),
      ],
    );
  }
}

class _NumberPickerDialog extends StatelessWidget {
  const _NumberPickerDialog({required this.title, required this.initial, required this.candidates});
  final String title;
  final int initial;
  final List<int> candidates;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 360,
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final c in candidates)
              ChoiceChip(
                label: Text('$c'),
                selected: c == initial,
                onSelected: (_) => Navigator.pop(context, c),
              ),
          ],
        ),
      ),
    );
  }
}

class _S3KeysDialog extends StatefulWidget {
  const _S3KeysDialog({required this.state});

  final AppState state;

  @override
  State<_S3KeysDialog> createState() => _S3KeysDialogState();
}

class _S3KeysDialogState extends State<_S3KeysDialog> {
  final access = TextEditingController();
  final secret = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    access.text = await widget.state.settings.getS3AccessKey();
    secret.text = await widget.state.settings.getS3SecretKey();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    access.dispose();
    secret.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('S3 密钥'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ObscuringTextField(controller: access, decoration: const InputDecoration(labelText: 'AccessKey', border: OutlineInputBorder())),
            const SizedBox(height: 8),
            ObscuringTextField(controller: secret, decoration: const InputDecoration(labelText: 'SecretKey', border: OutlineInputBorder())),
            const SizedBox(height: 8),
            if (_busy) const LinearProgressIndicator(),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy
              ? null
              : () async {
                  setState(() => _busy = true);
                  await widget.state.settings.clearS3Keys();
                  if (context.mounted) Navigator.pop(context, true);
                },
          child: const Text('清除'),
        ),
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: _busy
              ? null
              : () async {
                  setState(() => _busy = true);
                  await widget.state.settings.setS3AccessKey(access.text);
                  await widget.state.settings.setS3SecretKey(secret.text);
                  if (context.mounted) Navigator.pop(context, true);
                },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

