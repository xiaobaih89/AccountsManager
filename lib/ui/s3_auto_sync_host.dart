import 'package:flutter/widgets.dart';

import '../app_state.dart';
import '../core/record_merge_conflict.dart';
import '../core/s3/s3_sync_lock.dart';
import '../core/s3/s3_sync_service.dart';

/// 在已解锁主页挂载：按设置「自动同步」，于启动首帧与 [AppLifecycleState.resumed] 时触发；
/// 仅当生命周期为 [AppLifecycleState.resumed] 时执行；两次自动同步启动间隔不少于 1 分钟。
class S3AutoSyncHost extends StatefulWidget {
  const S3AutoSyncHost({super.key, required this.state, required this.child});

  final AppState state;
  final Widget child;

  @override
  State<S3AutoSyncHost> createState() => _S3AutoSyncHostState();
}

class _S3AutoSyncHostState extends State<S3AutoSyncHost> with WidgetsBindingObserver {
  static DateTime? _lastAutoStartAt;
  bool _inFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _tryAutoSync());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _tryAutoSync();
    }
  }

  Future<void> _tryAutoSync() async {
    if (!mounted) return;
    if (!widget.state.settings.s3AutoSync) return;
    if (!widget.state.isUnlocked) return;
    if (_inFlight) return;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;

    final ep = widget.state.settings.s3Endpoint;
    final bk = widget.state.settings.s3Bucket;
    final ak = await widget.state.settings.getS3AccessKey();
    final sk = await widget.state.settings.getS3SecretKey();
    if (ep.isEmpty || bk.isEmpty || ak.isEmpty || sk.isEmpty) return;

    final now = DateTime.now();
    if (_lastAutoStartAt != null && now.difference(_lastAutoStartAt!) < const Duration(minutes: 1)) {
      return;
    }
    _lastAutoStartAt = now;

    _inFlight = true;
    try {
      final svc = S3SyncService(
        settings: widget.state.settings,
        db: widget.state.db,
        crypto: widget.state.vault.crypto,
        vault: widget.state.vault,
      );
      await svc.sync(onConflict: (_) async => RecordMergeDecision.overwrite);
      if (!mounted) return;
      await widget.state.reload();
    } on S3SyncLeaseHeldException {
      // 其它端占用，静默跳过
    } catch (_) {
      // 自动同步失败不打扰用户
    } finally {
      _inFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
