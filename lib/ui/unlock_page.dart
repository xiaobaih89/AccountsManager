import 'package:flutter/material.dart';

import '../app_state.dart';
import 'widgets/obscuring_text_field.dart';
import 'widgets/password_dialog.dart';

/// 解锁页。
///
/// 刻意把「解锁已有保险库」与「新建保险库」分成两条路径：
/// 解锁时若该主密码下没有库文件，**明确报错并停在这里**，绝不静默新建。
/// 旧实现里任何密码都会打开/新建一个空库，用户会误以为数据丢失。
class UnlockPage extends StatefulWidget {
  const UnlockPage({super.key, required this.state});

  final AppState state;

  @override
  State<UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends State<UnlockPage> {
  final _pwCtrl = TextEditingController();
  bool _busy = false;
  String? _error;
  int _vaultCount = 0;

  @override
  void initState() {
    super.initState();
    _refreshVaultCount();
  }

  @override
  void dispose() {
    _pwCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshVaultCount() async {
    try {
      final uids = await widget.state.listLocalVaultUids();
      if (mounted) setState(() => _vaultCount = uids.length);
    } catch (_) {
      // 列目录失败不影响解锁，忽略。
    }
  }

  Future<void> _unlock() async {
    if (_busy) return;
    final pw = _pwCtrl.text;
    if (pw.isEmpty) {
      setState(() => _error = '请输入主密码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.state.unlock(pw);
    } on VaultNotFoundException catch (e) {
      final hint = _vaultCount > 0
          ? '本机已有 $_vaultCount 个保险库。若这些库是旧版本（v0.0.3d 及更早）创建的，'
              '本版本无法打开——主密码派生方式已更换，旧数据不兼容。'
          : '首次使用请点下方「新建保险库」。';
      if (mounted) setState(() => _error = '$e。$hint');
    } catch (e) {
      if (mounted) setState(() => _error = '解锁失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() async {
    if (_busy) return;
    final pw = await showCreateMasterPasswordDialog(
      context,
      title: '新建保险库',
      confirmLabel: '创建',
      note: '主密码决定这个保险库的全部安全性。它只存在于你的记忆里，'
          '不会上传、不会备份，忘记后无法找回。',
    );
    if (pw == null || !mounted) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.state.createVault(pw);
    } on VaultAlreadyExistsException catch (e) {
      if (mounted) setState(() => _error = '$e');
    } catch (e) {
      if (mounted) setState(() => _error = '创建失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refreshVaultCount();
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasVault = _vaultCount > 0;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 品牌图标
                Center(
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [scheme.primary, scheme.secondary],
                      ),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: const Icon(Icons.shield_outlined, color: Colors.white, size: 34),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  '账号管理器',
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF1F2937),
                      ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  hasVault
                      ? '本机已有 $_vaultCount 个保险库，输入对应主密码解锁。'
                      : '还没有保险库。首次使用请点下方「新建保险库」。',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: const Color(0xFF6B7280)),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 28),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ObscuringTextField(
                          controller: _pwCtrl,
                          autofocus: true,
                          decoration: const InputDecoration(
                            labelText: '主密码',
                            prefixIcon: Icon(Icons.lock_outline, size: 20),
                          ),
                          onSubmitted: (_) => _unlock(),
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            _error!,
                            style: TextStyle(
                              color: scheme.error,
                              fontSize: 13,
                              height: 1.4,
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: _busy ? null : _unlock,
                          child: _busy
                              ? const SizedBox(
                                  height: 18,
                                  width: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Text('解锁'),
                        ),
                        const SizedBox(height: 4),
                        TextButton(
                          onPressed: _busy ? null : _create,
                          child: const Text('首次使用？新建保险库'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  '主密码至少 10 位，需包含大小写字母、数字和特殊字符。\n'
                  '忘记主密码将无法恢复数据。',
                  style: Theme.of(context).textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
