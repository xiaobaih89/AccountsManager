import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:accounts_manager/core/db_service.dart';
import 'package:accounts_manager/main.dart';

import 'support/fake_path_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    supportDir = Directory.systemTemp.createTempSync('accounts_manager_widget_test');
    PathProviderPlatform.instance = FakePathProvider(supportDir.path);
  });

  test('DbService.open 不挂起', () async {
    final db = DbService();
    await db.open();
    db.close();
  });

  testWidgets('应用可启动并进入解锁页', (WidgetTester tester) async {
    await tester.pumpWidget(const AccountsManagerApp());
    await tester.pump();
    // bootstrap 使用真实异步；在 fake async 的 widget 测试里用 runAsync 让 Future 能走完
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();

    expect(find.textContaining('启动失败'), findsNothing);
    expect(find.textContaining('账号管理器'), findsWidgets);
    expect(find.textContaining('主密码'), findsWidgets);
    expect(find.text('解锁'), findsWidgets);
    expect(find.text('首次使用？新建保险库'), findsWidgets);
  });
}
