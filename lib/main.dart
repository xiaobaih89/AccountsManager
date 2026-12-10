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

  /// 统一主题：偏蓝紫的冷色调，配合桌面端更克制的视觉。
  ///
  /// 用 [ColorScheme.fromSeed] 生成基线，再对几个关键角色微调，
  /// 让按钮、输入框、卡片、导航栏的整体观感一致，而不是默认 Material 的
  /// 「每个组件各唱各调」。
  ThemeData _buildTheme() {
    const seed = Color(0xFF4F5BD5); // 蓝紫主色
    final scheme = ColorScheme.fromSeed(seedColor: seed).copyWith(
      primary: const Color(0xFF4F5BD5),
      onPrimary: Colors.white,
      secondary: const Color(0xFF5B6BD8),
      surface: const Color(0xFFF7F8FC),
      surfaceContainer: const Color(0xFFFFFFFF),
      surfaceContainerHigh: const Color(0xFFF0F1F7),
      outline: const Color(0xFFD8DCE8),
      outlineVariant: const Color(0xFFE6E9F2),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      // 全局卡片与输入框圆角，替代默认的直角/过大圆角。
      cardTheme: const CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
          side: BorderSide(color: Color(0xFFE6E9F2)),
        ),
        color: Colors.white,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFD8DCE8)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFD8DCE8)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFF4F5BD5), width: 1.6),
        ),
        labelStyle: const TextStyle(color: Color(0xFF6B7280)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          side: const BorderSide(color: Color(0xFFD8DCE8)),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      navigationRailTheme: const NavigationRailThemeData(
        backgroundColor: Colors.white,
        indicatorColor: Color(0xFFEDEFFB),
        selectedIconTheme: IconThemeData(color: Color(0xFF4F5BD5)),
        selectedLabelTextStyle: TextStyle(
          color: Color(0xFF4F5BD5),
          fontWeight: FontWeight.w600,
          fontSize: 13,
        ),
        unselectedLabelTextStyle: TextStyle(color: Color(0xFF6B7280), fontSize: 13),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: Colors.white,
        indicatorColor: const Color(0xFFEDEFFB),
        height: 68,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 12,
            fontWeight: states.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500,
            color: states.contains(WidgetState.selected) ? const Color(0xFF4F5BD5) : const Color(0xFF6B7280),
          ),
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        foregroundColor: Color(0xFF1F2937),
        elevation: 0,
        scrolledUnderElevation: 0.5,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: Color(0xFF1F2937),
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
      ),
      dividerTheme: const DividerThemeData(color: Color(0xFFEDEFF3), thickness: 1),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      dialogTheme: const DialogThemeData(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(16))),
      ),
      listTileTheme: const ListTileThemeData(
        iconColor: Color(0xFF6B7280),
      ),
      textTheme: const TextTheme(
        bodyMedium: TextStyle(fontSize: 14, height: 1.4, color: Color(0xFF374151)),
        bodySmall: TextStyle(fontSize: 12.5, height: 1.4, color: Color(0xFF6B7280)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<AppState>(
      future: _stateFuture,
      builder: (context, snapshot) {
        final state = snapshot.data;
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: '账号管理器',
          theme: _buildTheme(),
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
