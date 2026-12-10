import 'package:flutter/material.dart';

import '../app_state.dart';
import 'pages/accounts_page.dart';
import 'pages/notes_page.dart';
import 'pages/settings_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.state});

  final AppState state;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _idx = 0;
  bool _enteredDownloaded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _tryInitialDownload());
  }

  Future<void> _tryInitialDownload() async {
    if (_enteredDownloaded) return;
    _enteredDownloaded = true;
    if (!widget.state.isUnlocked) return;
    if (!await widget.state.isS3Configured) return;
    try {
      final leaseMsg = await widget.state.runCloudDownloadOnly();
      if (!mounted) return;
      if (leaseMsg != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(leaseMsg)));
      }
    } catch (_) {/* 网络等其它错误，启动时静默 */}
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      AccountsPage(state: widget.state),
      NotesPage(state: widget.state),
      SettingsPage(state: widget.state),
    ];

    return ListenableBuilder(
      listenable: widget.state,
      builder: (context, _) {
        // 桌面端（窗口足够宽）用侧边导航栏，更符合 Windows 桌面应用习惯；
        // 窄窗口/移动端退回底部导航。
        final wide = MediaQuery.sizeOf(context).width >= 720;
        if (!wide) {
          return Scaffold(
            body: pages[_idx],
            bottomNavigationBar: NavigationBar(
              selectedIndex: _idx,
              onDestinationSelected: (v) => setState(() => _idx = v),
              destinations: const [
                NavigationDestination(icon: Icon(Icons.vpn_key), label: '账号'),
                NavigationDestination(icon: Icon(Icons.lock), label: '私密笔记'),
                NavigationDestination(icon: Icon(Icons.settings), label: '设置'),
              ],
            ),
          );
        }
        return Scaffold(
          body: Row(
            children: [
              NavigationRail(
                selectedIndex: _idx,
                onDestinationSelected: (v) => setState(() => _idx = v),
                labelType: NavigationRailLabelType.all,
                leading: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Icon(
                    Icons.shield_outlined,
                    size: 28,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
                destinations: const [
                  NavigationRailDestination(icon: Icon(Icons.vpn_key_outlined), selectedIcon: Icon(Icons.vpn_key), label: Text('账号')),
                  NavigationRailDestination(icon: Icon(Icons.lock_outline), selectedIcon: Icon(Icons.lock), label: Text('私密笔记')),
                  NavigationRailDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: Text('设置')),
                ],
              ),
              const VerticalDivider(thickness: 1, width: 1),
              Expanded(child: pages[_idx]),
            ],
          ),
        );
      },
    );
  }
}
