import 'dart:io';

import 'package:accounts_manager/app_state.dart';
import 'package:accounts_manager/ui/pages/accounts_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_path_provider.dart';

/// 说明：`testWidgets` 默认跑在 FakeAsync 区域里，真实文件/数据库的 Future
/// 永远不会完成，直接 await 会挂死。所以所有建库、写数据的步骤都放进
/// `tester.runAsync`，只有 pump 与断言留在外面。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    supportDir = Directory.systemTemp.createTempSync('am_accounts_page_test');
    PathProviderPlatform.instance = FakePathProvider(supportDir.path);
  });

  tearDown(() {
    try {
      if (supportDir.existsSync()) supportDir.deleteSync(recursive: true);
    } catch (_) {/* ignore */}
  });

  Future<AppState> prepare(WidgetTester tester, Future<void> Function(AppState) seed) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await AppState.bootstrap();
      await state.createVault('CorrectHorse1!');
      await seed(state);
      await state.reload();
    });
    return state;
  }

  testWidgets('有文件夹时按组渲染，未分类单独成组', (WidgetTester tester) async {
    final state = await prepare(tester, (s) async {
      final vault = s.vault;
      final work = await vault.createFolder('工作');
      await vault.createAccount(
        title: '工作账号',
        username: 'u1',
        password: 'p1',
        folderId: work.id,
      );
      await vault.createAccount(title: '私人账号', username: 'u2', password: 'p2');
    });

    await tester.pumpWidget(MaterialApp(home: AccountsPage(state: state)));
    await tester.pump();

    expect(find.text('工作'), findsOneWidget, reason: '文件夹标题');
    expect(find.text('未分类'), findsOneWidget, reason: '未分类分组标题');
    expect(find.text('1 项'), findsNWidgets(2), reason: '两个组各 1 项');
    // 分组默认折叠，展开前看不到组内账号
    expect(find.text('工作账号'), findsNothing, reason: '默认折叠');
    expect(find.text('私人账号'), findsNothing, reason: '默认折叠');

    await tester.tap(find.byTooltip('展开').first);
    await tester.pump();
    await tester.tap(find.byTooltip('展开').first);
    await tester.pump();

    expect(find.text('工作账号'), findsOneWidget, reason: '展开后可见');
    expect(find.text('私人账号'), findsOneWidget, reason: '展开后可见');
  });

  testWidgets('没有文件夹时退化成平铺列表，不出现分组标题', (WidgetTester tester) async {
    final state = await prepare(tester, (s) async {
      await s.vault.createAccount(title: '唯一账号', username: 'u', password: 'p');
    });

    await tester.pumpWidget(MaterialApp(home: AccountsPage(state: state)));
    await tester.pump();

    expect(find.text('唯一账号'), findsOneWidget);
    expect(find.text('未分类'), findsNothing, reason: '没有文件夹时不显示分组头，保持旧观感');
  });

  testWidgets('展开后再折叠，该组账号重新隐藏、标题仍在', (WidgetTester tester) async {
    final state = await prepare(tester, (s) async {
      final f = await s.vault.createFolder('折叠我');
      await s.vault.createAccount(title: '组内账号', username: 'u', password: 'p', folderId: f.id);
    });

    await tester.pumpWidget(MaterialApp(home: AccountsPage(state: state)));
    await tester.pump();
    expect(find.text('组内账号'), findsNothing, reason: '默认折叠');

    await tester.tap(find.byTooltip('展开').first);
    await tester.pump();
    expect(find.text('组内账号'), findsOneWidget);

    await tester.tap(find.byTooltip('折叠').first);
    await tester.pump();

    expect(find.text('组内账号'), findsNothing);
    expect(find.text('折叠我'), findsOneWidget);
  });
}
