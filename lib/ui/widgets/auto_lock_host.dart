import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_state.dart';

/// 自动锁定宿主。
///
/// 旧实现只有设置页里一个「锁定」按钮，人离开后明文会一直留在内存里。
/// 这里补两条：
/// 1. 闲置计时：超过设置的分钟数没有指针/键盘/滚动活动就自动锁定；
/// 2. 切后台：应用进入 paused/hidden（Windows 最小化、Android 切走）时立即锁定。
class AutoLockHost extends StatefulWidget {
  const AutoLockHost({super.key, required this.state, required this.child});

  final AppState state;
  final Widget child;

  @override
  State<AutoLockHost> createState() => _AutoLockHostState();
}

class _AutoLockHostState extends State<AutoLockHost> with WidgetsBindingObserver {
  Timer? _ticker;
  DateTime _lastActivity = DateTime.now();
  bool _keyboardBound = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bindKeyboard();
    _ticker = Timer.periodic(const Duration(seconds: 10), (_) => _checkIdle());
  }

  void _bindKeyboard() {
    if (_keyboardBound) return;
    HardwareKeyboard.instance.addHandler(_onKey);
    _keyboardBound = true;
  }

  bool _onKey(KeyEvent event) {
    _touch();
    return false; // 不拦截，继续向下分发
  }

  @override
  void dispose() {
    _ticker?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (_keyboardBound) {
      HardwareKeyboard.instance.removeHandler(_onKey);
      _keyboardBound = false;
    }
    super.dispose();
  }

  void _touch() => _lastActivity = DateTime.now();

  void _checkIdle() {
    if (!widget.state.isUnlocked) {
      _touch();
      return;
    }
    final minutes = widget.state.settings.autoLockMinutes;
    if (minutes <= 0) return; // 关闭闲置锁定
    if (DateTime.now().difference(_lastActivity) >= Duration(minutes: minutes)) {
      _lock('闲置 ${minutes} 分钟，已自动锁定');
    }
  }

  void _lock(String reason) {
    _touch();
    if (!widget.state.isUnlocked) return;
    widget.state.lock();
    final ctx = context;
    if (!mounted || !ctx.mounted) return;
    ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(SnackBar(content: Text(reason)));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        if (widget.state.isUnlocked && widget.state.settings.lockOnBackground) {
          _lock('应用切到后台，已自动锁定');
        }
        break;
      case AppLifecycleState.resumed:
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        _touch();
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _touch(),
      onPointerMove: (_) => _touch(),
      onPointerSignal: (_) => _touch(),
      onPointerHover: (_) => _touch(),
      child: NotificationListener<ScrollNotification>(
        onNotification: (_) {
          _touch();
          return false;
        },
        child: widget.child,
      ),
    );
  }
}
