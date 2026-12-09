import 'dart:io';

import 'package:accounts_manager/app_state.dart';
import 'package:accounts_manager/core/records.dart';
import 'package:accounts_manager/ui/pages/notes_page.dart';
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
    supportDir = Directory.systemTemp.createTempSync('am_note_folders_test');
    PathProviderPlatform.instance = FakePathProvider(supportDir.path);
  });

  tearDown(() {
    try {
      if (supportDir.existsSync()) supportDir.deleteSync(recursive: true);
    } catch (_) {/* ignore */}
  });

  group('笔记文件夹：数据层', () {
    test('新建 / 改色 / 重命名后落盘仍在', () async {
      final state = await AppState.bootstrap();
      await state.createVault('CorrectHorse1!');
      final vault = state.vault;

      final f = await vault.createNoteFolder('资料');
      expect(f.color, isNull);
      await vault.setNoteFolderColor(f.id, 0xFF43A047);
      await vault.renameNoteFolder(f.id, '资料库');

      await vault.reloadFromDb();
      expect(vault.noteFolders.single.name, '资料库');
      expect(vault.noteFolders.single.color, 0xFF43A047);
    });

    test('笔记文件夹与账号文件夹互不影响', () async {
      final state = await AppState.bootstrap();
      await state.createVault('CorrectHorse1!');
      final vault = state.vault;

      await vault.createFolder('账号组');
      await vault.createNoteFolder('笔记组');
      await vault.reloadFromDb();

      expect(vault.folders.map((f) => f.name), ['账号组']);
      expect(vault.noteFolders.map((f) => f.name), ['笔记组']);
    });

    test('笔记可以移动进文件夹，删除文件夹后退回未分类', () async {
      final state = await AppState.bootstrap();
      await state.createVault('CorrectHorse1!');
      final vault = state.vault;

      final f = await vault.createNoteFolder('临时');
      final n = await vault.createNote(title: '一条', content: '内容');
      await vault.moveNoteToFolder(n.guid, f.id);
      await vault.reloadFromDb();
      expect(vault.notes.single.folderId, f.id);

      await vault.deleteNoteFolder(f.id);
      await vault.reloadFromDb();
      expect(vault.notes.single.folderId, isNull, reason: '笔记本身不删，只退回未分类');
      expect(vault.notes.single.title, '一条');
    });

    test('老笔记没有 folderId / sortIndex，读出来是未分类且不写回多余字段', () {
      final legacy = PrivateNote.fromJson({
        'type': 'note',
        'guid': 'g1',
        'updatedAt': 1,
        'title': 't',
        'content': 'c',
        'tags': <String>[],
        'isPinned': false,
      });
      expect(legacy.folderId, isNull);
      expect(legacy.sortIndex, 0);

      final json = legacy.toJson();
      expect(json.containsKey('folderId'), isFalse);
      expect(json.containsKey('sortIndex'), isFalse);
    });
  });

  group('笔记文件夹：界面', () {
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

    testWidgets('有文件夹时按组渲染，默认折叠', (WidgetTester tester) async {
      final state = await prepare(tester, (s) async {
        final f = await s.vault.createNoteFolder('工作笔记');
        final n = await s.vault.createNote(title: '组内笔记', content: 'x');
        await s.vault.moveNoteToFolder(n.guid, f.id);
      });

      await tester.pumpWidget(MaterialApp(home: NotesPage(state: state)));
      await tester.pump();

      expect(find.text('工作笔记'), findsOneWidget, reason: '文件夹标题');
      expect(find.text('未分类'), findsOneWidget, reason: '未分类标题');
      expect(find.text('组内笔记'), findsNothing, reason: '默认折叠');

      await tester.tap(find.byTooltip('展开').first);
      await tester.pump();
      expect(find.text('组内笔记'), findsOneWidget, reason: '展开后可见');
    });

    testWidgets('没有文件夹时退化成平铺列表', (WidgetTester tester) async {
      final state = await prepare(tester, (s) async {
        await s.vault.createNote(title: '唯一笔记', content: 'x');
      });

      await tester.pumpWidget(MaterialApp(home: NotesPage(state: state)));
      await tester.pump();

      expect(find.text('唯一笔记'), findsOneWidget);
      expect(find.text('未分类'), findsNothing, reason: '没有文件夹时不显示分组头');
    });
  });
}
