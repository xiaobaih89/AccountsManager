import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_store_plus/media_store_plus.dart';
import 'package:sqlite3_flutter_libs/sqlite3_flutter_libs.dart';

import 'app_state.dart';
import 'ui/home_page.dart';
import 'ui/unlock_page.dart';
import 'ui/widgets/auto_lock_host.dart';
import 'ui/widgets/record_image_viewer.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) {
    await applyWorkaroundToOpenSqlite3OnOldAndroidVersions();
    await MediaStore.ensureInitialized();
    // media_store_plus 要求非空；保存到公共「下载」目录时配合 FilePath.root 使用。
    MediaStore.appFolder = 'accounts_manager';
  }
  // 清理上次运行遗留的明文配图临时文件。
  await cleanupStaleImageTemps();
  runApp(const AccountsManagerApp());
}

class AccountsManagerApp extends StatefulWidget {
  const AccountsManagerApp({super.key});

  @override
  State<AccountsManagerApp> createState() => _AccountsManagerAppState();
}

class _AccountsManagerAppState extends State<AccountsManagerApp> {
  late final Future<AppState> _stateFuture = AppState.bootstrap();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<AppState>(
      future: _stateFuture,
      builder: (context, snapshot) {
        final state = snapshot.data;
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: '账号管理器',
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
            useMaterial3: true,
          ),
          home: snapshot.hasError
              ? Scaffold(
                  body: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: SelectableText('启动失败：${snapshot.error}'),
                    ),
                  ),
                )
              : state == null
              ? const Scaffold(body: Center(child: CircularProgressIndicator()))
              : AnimatedBuilder(
                  animation: state,
                  builder: (context, _) {
                    return state.isUnlocked
                        ? AutoLockHost(state: state, child: HomePage(state: state))
                        : UnlockPage(state: state);
                  },
                ),
        );
      },
    );
  }
}
