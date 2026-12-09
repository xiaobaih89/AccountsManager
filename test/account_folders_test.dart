import 'dart:io';

import 'package:accounts_manager/core/crypto_service.dart';
import 'package:accounts_manager/core/db_service.dart';
import 'package:accounts_manager/core/records.dart';
import 'package:accounts_manager/core/record_row_aad.dart';
import 'package:accounts_manager/core/vault_keys.dart';
import 'package:accounts_manager/core/vault_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 旧版本（加文件夹功能之前）保存下来的记录 JSON：没有 folderId / sortIndex。
Map<String, Object?> _legacyAccountJson({String guid = 'legacy-1'}) => {
      'type': 'account',
      'guid': guid,
      'updatedAt': 1730000000000,
      'title': '老账号',
      'username': 'u1',
      'password': 'p1',
      'phone': '',
      'email': '',
      'tags': <String>[],
      'remark': '',
      'isPinned': false,
      'useCount': 0,
      'lastUsedAt': null,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('am_folders_test');
  });

  tearDown(() {
    try {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    } catch (_) {/* ignore */}
  });

  Future<(DbService, VaultRepository)> openVault(String name) async {
    final db = DbService(databaseFilePathOverride: p.join(tempRoot.path, '$name.db'));
    await db.open();
    final keys = await VaultKeys.derive('CorrectHorse1!', iterations: 1000);
    final vault = VaultRepository(db: db, keys: keys);
    await vault.reloadFromDb();
    return (db, vault);
  }

  group('旧数据兼容', () {
    test('旧 JSON 读出来是「未分类 + 未手动排序」', () {
      final rec = AccountRecord.fromJson(_legacyAccountJson());
      expect(rec.folderId, isNull);
      expect(rec.sortIndex, 0);
    });

    test('旧记录重新保存不会凭空多出 folderId / sortIndex 字段', () {
      final rec = AccountRecord.fromJson(_legacyAccountJson());
      final json = rec.toJson();
      expect(json.containsKey('folderId'), isFalse);
      expect(json.containsKey('sortIndex'), isFalse);
    });

    test('显式归入文件夹后才写入这两个字段', () {
      final rec = AccountRecord.fromJson(_legacyAccountJson())
          .copyWith(folderId: 'f1', sortIndex: 3);
      final json = rec.toJson();
      expect(json['folderId'], 'f1');
      expect(json['sortIndex'], 3);
    });

    test('folderId 为空字符串时按未分类处理', () {
      final map = _legacyAccountJson()..['folderId'] = '';
      expect(AccountRecord.fromJson(map).folderId, isNull);
    });
  });

  group('文件夹读写', () {
    test('新建 / 重命名 / 排序位递增', () async {
      final (_, vault) = await openVault('a');
      final f1 = await vault.createFolder('  工作  ');
      expect(f1.name, '工作', reason: '首尾空白应被裁掉');
      expect(f1.sortIndex, 1);

      final f2 = await vault.createFolder('个人');
      expect(f2.sortIndex, 2);

      await vault.renameFolder(f1.id, '工作账号');
      await vault.reloadFromDb();
      expect(vault.folders.map((f) => f.name), ['工作账号', '个人']);
    });

    test('文件夹名不能为空', () async {
      final (_, vault) = await openVault('b');
      expect(() => vault.createFolder('   '), throwsStateError);
    });

    test('文件夹颜色：可设置、可恢复默认、落盘后仍在', () async {
      final (_, vault) = await openVault('color1');
      final f = await vault.createFolder('带色');
      expect(f.color, isNull, reason: '默认不带颜色');

      await vault.setFolderColor(f.id, 0xFF1E88E5);
      await vault.reloadFromDb();
      expect(vault.folders.single.color, 0xFF1E88E5);

      // 恢复默认：字段要真的消失，而不是写成 0
      await vault.setFolderColor(f.id, null);
      await vault.reloadFromDb();
      expect(vault.folders.single.color, isNull);
    });

    test('没有 color 字段的旧文件夹记录读进来是 null', () {
      final legacy = AccountFolder.fromJson({'id': 'x', 'name': '旧', 'sortIndex': 1});
      expect(legacy.color, isNull);
      // 未设置颜色时不写 color 键，避免旧版本读到未知字段
      expect(legacy.toJson().containsKey('color'), isFalse);
    });

    test('删除文件夹后账号退回未分类，账号本身不丢', () async {
      final (_, vault) = await openVault('c');
      final folder = await vault.createFolder('临时');
      final acc = await vault.createAccount(
        title: 'A',
        username: 'u',
        password: 'p',
        folderId: folder.id,
      );
      expect(acc.folderId, folder.id);

      await vault.deleteFolder(folder.id);
      await vault.reloadFromDb();

      expect(vault.folders, isEmpty);
      expect(vault.accounts.length, 1);
      expect(vault.accounts.single.folderId, isNull);
    });
  });

  group('排序与跨组移动', () {
    test('未手动排序的文件夹里，新账号 sortIndex 保持 0（沿用自动排序）', () async {
      final (_, vault) = await openVault('d');
      final a = await vault.createAccount(title: 'A', username: 'u', password: 'p');
      final b = await vault.createAccount(title: 'B', username: 'u', password: 'p');
      expect(a.sortIndex, 0);
      expect(b.sortIndex, 0);
    });

    test('已手动排序的文件夹里，新账号排到末尾', () async {
      final (_, vault) = await openVault('e');
      final folder = await vault.createFolder('F');
      final a = await vault.createAccount(
        title: 'A',
        username: 'u',
        password: 'p',
        folderId: folder.id,
      );
      await vault.applyLayout(
        folderOrder: [folder.id],
        accountsByFolder: {folder.id: [a.guid]},
      );
      await vault.reloadFromDb();
      expect(vault.accounts.single.sortIndex, 1);

      final b = await vault.createAccount(
        title: 'B',
        username: 'u',
        password: 'p',
        folderId: folder.id,
      );
      expect(b.sortIndex, 2);
    });

    test('applyLayout 可以同时改归属和顺序', () async {
      final (_, vault) = await openVault('f');
      final f1 = await vault.createFolder('F1');
      final f2 = await vault.createFolder('F2');
      final a = await vault.createAccount(title: 'A', username: 'u', password: 'p', folderId: f1.id);
      final b = await vault.createAccount(title: 'B', username: 'u', password: 'p', folderId: f1.id);
      final c = await vault.createAccount(title: 'C', username: 'u', password: 'p');

      // 把 B 移到 F2 末尾，A 留在 F1，C 进 F1 排在 A 后。
      await vault.applyLayout(
        folderOrder: [f2.id, f1.id],
        accountsByFolder: {
          f1.id: [b.guid, a.guid],
          f2.id: [c.guid],
        },
      );
      await vault.reloadFromDb();

      final byGuid = {for (final x in vault.accounts) x.guid: x};
      expect(byGuid[b.guid]!.folderId, f1.id);
      expect(byGuid[b.guid]!.sortIndex, 1);
      expect(byGuid[a.guid]!.folderId, f1.id);
      expect(byGuid[a.guid]!.sortIndex, 2);
      expect(byGuid[c.guid]!.folderId, f2.id);
      expect(byGuid[c.guid]!.sortIndex, 1);
      expect(vault.folders.map((f) => f.id).toList(), [f2.id, f1.id]);
    });

    test('moveAccountToFolder 把账号挪到指定文件夹末尾', () async {
      final (_, vault) = await openVault('g');
      final folder = await vault.createFolder('F');
      final a = await vault.createAccount(title: 'A', username: 'u', password: 'p');
      await vault.moveAccountToFolder(a.guid, folder.id);
      await vault.reloadFromDb();
      expect(vault.accounts.single.folderId, folder.id);
    });
  });

  group('落盘与重开', () {
    test('文件夹与归属关系在重新打开后仍在', () async {
      final (db, vault) = await openVault('h');
      final folder = await vault.createFolder('持久化');
      await vault.createAccount(title: 'A', username: 'u', password: 'p', folderId: folder.id);
      db.close();

      final (_, reopened) = await openVault('h');
      expect(reopened.folders.single.name, '持久化');
      expect(reopened.accounts.single.folderId, folder.id);
    });

    test('旧库（没有任何文件夹记录）打开后 folders 为空且账号可读', () async {
      final db = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'legacy.db'));
      await db.open();
      final keys = await VaultKeys.derive('CorrectHorse1!', iterations: 1000);
      // 手动写一条旧格式记录，模拟升级前的库。
      final plain = _legacyAccountJson();
      final aad = recordRowAad('legacy-1', 'account', plain['updatedAt']! as int);
      final blob = await const CryptoService().encryptJson(
        key: keys.vaultKey,
        jsonMap: plain,
        nonce: const CryptoService().newNonce(),
        aad: aad,
      );
      db.upsertRow(
        guid: 'legacy-1',
        type: 'account',
        updatedAt: plain['updatedAt']! as int,
        deleted: false,
        nonce: blob.nonce,
        ciphertext: blob.ciphertext,
      );

      final vault = VaultRepository(db: db, keys: keys);
      await vault.reloadFromDb();
      expect(vault.folders, isEmpty);
      expect(vault.accounts.single.title, '老账号');
      expect(vault.accounts.single.folderId, isNull);
    });
  });
}
