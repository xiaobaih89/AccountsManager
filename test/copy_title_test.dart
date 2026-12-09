import 'dart:io';

import 'package:accounts_manager/app_state.dart';
import 'package:accounts_manager/ui/pages/accounts_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_path_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;
  late List<String> clipboardWrites;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    supportDir = Directory.systemTemp.createTempSync('am_copy_title_test');
    PathProviderPlatform.instance = FakePathProvider(supportDir.path);
    clipboardWrites = <String>[];

    // 拦截剪贴板平台通道，记录被写入的文本
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        final args = (call.arguments as Map?) ?? const {};
        clipboardWrites.add((args['text'] ?? '').toString());
      }
      return null;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    try {
      if (supportDir.existsSync()) supportDir.deleteSync(recursive: true);
    } catch (_) {/* ignore */}
  });

  Future<AppState> prepare(WidgetTester tester, Future<void> Function(AppState) seed) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await AppState.bootstrap();
      await state.createVault('CorrectHorse1!');
      // 关掉剪贴板定时清空，避免测试结束时残留 Timer
      await state.settings.setClipboardClearSeconds(0);
      await seed(state);
      await state.reload();
    });
    return state;
  }

  testWidgets('点标题旁的复制图标，把网址/应用名写进剪贴板', (WidgetTester tester) async {
    final state = await prepare(tester, (s) async {
      await s.vault.createAccount(
        title: 'https://example.com',
        username: 'u1',
        password: 'p1',
      );
    });

    await tester.pumpWidget(MaterialApp(home: AccountsPage(state: state)));
    await tester.pump();

    expect(find.text('https://example.com'), findsOneWidget);
    expect(find.byIcon(Icons.content_copy_outlined), findsOneWidget, reason: '有标题时应显示复制图标');

    await tester.tap(find.byIcon(Icons.content_copy_outlined));
    await tester.pump();

    expect(clipboardWrites, contains('https://example.com'));
  });

  testWidgets('标题为空时不显示复制图标', (WidgetTester tester) async {
    final state = await prepare(tester, (s) async {
      await s.vault.createAccount(title: '', username: 'u2', password: 'p2');
    });

    await tester.pumpWidget(MaterialApp(home: AccountsPage(state: state)));
    await tester.pump();

    expect(find.text('(未命名)'), findsOneWidget);
    expect(find.byIcon(Icons.content_copy_outlined), findsNothing, reason: '没有可复制的内容就不给按钮');
  });

  testWidgets('非空标题时，菜单里的「复制网址/应用名」可用', (WidgetTester tester) async {
    final state = await prepare(tester, (s) async {
      await s.vault.createAccount(title: '某应用', username: 'u3', password: 'p3');
    });

    await tester.pumpWidget(MaterialApp(home: AccountsPage(state: state)));
    await tester.pump();

    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();

    final item = tester.widget<PopupMenuItem<String>>(
      find.widgetWithText(PopupMenuItem<String>, '复制网址/应用名'),
    );
    expect(item.enabled, isTrue);
  });

  testWidgets('空标题时，菜单里的「复制网址/应用名」置灰', (WidgetTester tester) async {
    final state = await prepare(tester, (s) async {
      await s.vault.createAccount(title: '', username: 'u4', password: 'p4');
    });

    await tester.pumpWidget(MaterialApp(home: AccountsPage(state: state)));
    await tester.pump();

    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();

    final item = tester.widget<PopupMenuItem<String>>(
      find.widgetWithText(PopupMenuItem<String>, '复制网址/应用名'),
    );
    expect(item.enabled, isFalse, reason: '没有内容可复制，应置灰而不是复制空串');
  });
}
