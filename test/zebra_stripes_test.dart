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
    supportDir = Directory.systemTemp.createTempSync('am_zebra_test');
    PathProviderPlatform.instance = FakePathProvider(supportDir.path);
  });

  tearDown(() {
    try {
      if (supportDir.existsSync()) supportDir.deleteSync(recursive: true);
    } catch (_) {/* ignore */}
  });

  /// 取页面上所有「账号行」的 tileColor，按渲染顺序返回。
  /// 分组标题的 ListTile 标题不是账号名，据此过滤掉。
  ///
  /// 注意：账号行的 title 现在是 Row（标题文字 + 复制图标），
  /// 所以要把里面的 Text 取出来比对。
  List<Color?> accountTileColors(WidgetTester tester) {
    const accountTitles = ['A1', 'A2', 'A3', 'A4'];
    bool matches(Widget? title) {
      if (title is Text) return accountTitles.contains(title.data);
      if (title is Row) {
        for (final child in title.children) {
          if (child is Flexible) {
            final inner = child.child;
            if (inner is Text && accountTitles.contains(inner.data)) return true;
          }
        }
      }
      return false;
    }

    final tiles = tester.widgetList<ListTile>(find.byType(ListTile)).toList();
    return [
      for (final t in tiles)
        if (matches(t.title)) t.tileColor,
    ];
  }

  testWidgets('账号列表按行交替底色，且首行为默认背景', (WidgetTester tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await AppState.bootstrap();
      await state.createVault('CorrectHorse1!');
      for (var i = 1; i <= 4; i++) {
        await state.vault.createAccount(
          title: 'A$i',
          username: 'u$i',
          password: 'p$i',
        );
      }
      await state.reload();
    });

    await tester.pumpWidget(MaterialApp(home: AccountsPage(state: state)));
    await tester.pump();

    final colors = accountTileColors(tester);
    expect(colors.length, 4, reason: '应有 4 个账号行');

    expect(colors[0], isNull, reason: '第 1 行保持默认背景');
    expect(colors[1], isNotNull, reason: '第 2 行加底色');
    expect(colors[2], isNull, reason: '第 3 行回到默认');
    expect(colors[3], isNotNull, reason: '第 4 行加底色');
  });

  testWidgets('文件夹设置了颜色后，标题行显示对应强调色', (WidgetTester tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await AppState.bootstrap();
      await state.createVault('CorrectHorse1!');
      final f = await state.vault.createFolder('工作');
      await state.vault.setFolderColor(f.id, 0xFF1E88E5);
      await state.vault.createAccount(
        title: 'A1',
        username: 'u1',
        password: 'p1',
        folderId: f.id,
      );
      await state.reload();
    });

    await tester.pumpWidget(MaterialApp(home: AccountsPage(state: state)));
    await tester.pump();

    final icon = tester.widget<Icon>(
      find.descendant(of: find.byType(ListTile), matching: find.byIcon(Icons.folder)).first,
    );
    expect(icon.color, const Color(0xFF1E88E5), reason: '文件夹图标应使用设置的颜色');
  });

  testWidgets('分组默认折叠，点箭头后才展开', (WidgetTester tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await AppState.bootstrap();
      await state.createVault('CorrectHorse1!');
      final f = await state.vault.createFolder('工作');
      await state.vault.createAccount(
        title: 'A1',
        username: 'u1',
        password: 'p1',
        folderId: f.id,
      );
      await state.reload();
    });

    await tester.pumpWidget(MaterialApp(home: AccountsPage(state: state)));
    await tester.pump();

    expect(find.text('工作'), findsOneWidget, reason: '分组标题应可见');
    expect(find.text('A1'), findsNothing, reason: '默认折叠，组内账号不显示');

    // 「工作」与「未分类」各有一个展开按钮，取第一个（工作）
    await tester.tap(find.byTooltip('展开').first);
    await tester.pump();

    expect(find.text('A1'), findsOneWidget, reason: '展开后应显示组内账号');
  });
}
