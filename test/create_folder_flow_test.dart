import 'dart:io';

import 'package:accounts_manager/app_state.dart';
import 'package:accounts_manager/ui/pages/accounts_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_path_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    supportDir = Directory.systemTemp.createTempSync('am_create_folder_test');
    PathProviderPlatform.instance = FakePathProvider(supportDir.path);
  });

  tearDown(() {
    try {
      if (supportDir.existsSync()) supportDir.deleteSync(recursive: true);
    } catch (_) {/* ignore */}
  });

  testWidgets('点「新建文件夹」→ 输入 → 确定 → 分组落库且出现在列表', (WidgetTester tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await AppState.bootstrap();
      await state.createVault('CorrectHorse1!');
    });

    // 复刻 HomePage 的结构：AccountsPage 依赖 state 的 notifyListeners 才会重绘。
    await tester.pumpWidget(MaterialApp(
      home: ListenableBuilder(
        listenable: state,
        builder: (_, __) => AccountsPage(state: state),
      ),
    ));
    await tester.pump();

    expect(state.vault.folders, isEmpty);

    await tester.tap(find.byTooltip('新建文件夹'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget, reason: '应弹出输入框');

    // 只往弹窗里的输入框打字（页面上的搜索框也是 TextField）
    final dialogField = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(dialogField, '测试目录');
    await tester.pump();

    await tester.tap(find.widgetWithText(FilledButton, '确定'));
    await tester.pump();

    // 落库是真实异步，交给 runAsync 推进
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
    await tester.pumpAndSettle();

    expect(
      state.vault.folders.map((f) => f.name).toList(),
      contains('测试目录'),
      reason: '仓储里应出现该文件夹',
    );
    expect(find.text('测试目录'), findsOneWidget, reason: '列表应渲染该分组');
  });
}
