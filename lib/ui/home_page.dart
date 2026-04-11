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
      },
    );
  }
}
