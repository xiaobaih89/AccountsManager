import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:accounts_manager/core/crypto_service.dart';
import 'package:accounts_manager/core/db_service.dart';
import 'package:accounts_manager/core/portable_database.dart';
import 'package:accounts_manager/core/record_merge_conflict.dart';
import 'package:accounts_manager/core/record_row_aad.dart';
import 'package:accounts_manager/core/settings_service.dart';
import 'package:accounts_manager/core/s3/s3_sync_lock.dart';
import 'package:accounts_manager/core/s3/s3_sync_service.dart';
import 'package:accounts_manager/core/vault_keys.dart';
import 'package:accounts_manager/core/vault_repository.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_path_provider.dart';
import 'support/memory_s3_blob_store.dart';

/// 单测里把 PBKDF2 迭代压到 1000，避免每次派生跑满 31 万次。
const int kTestIterations = 1000;

/// 最小 1×1 PNG，用于配图同步/可迁移测试。
final Uint8List kTinyPngBytes = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  ),
);

const CryptoService kCrypto = CryptoService();

Future<RecordMergeDecision> _alwaysOverwrite(RecordMergeConflict _) async =>
    RecordMergeDecision.overwrite;

Future<VaultKeys> _deriveKeys(String password) =>
    VaultKeys.derive(password, iterations: kTestIterations);

Future<({SettingsService settings, SharedPreferences prefs, VaultKeys keys})> _testSettings(
  String password,
) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  const secure = FlutterSecureStorage();
  final keys = await _deriveKeys(password);
  final settings = await SettingsService.loadForUser(prefs, secure, keys.uid);
  return (settings: settings, prefs: prefs, keys: keys);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late MemoryS3BlobStore sharedBlob;

  setUp(() async {
    tempRoot = Directory.systemTemp.createTempSync('am_sync_portable_test');
    PathProviderPlatform.instance = FakePathProvider(tempRoot.path);
    sharedBlob = MemoryS3BlobStore();
  });

  tearDown(() async {
    try {
      if (tempRoot.existsSync()) {
        tempRoot.deleteSync(recursive: true);
      }
    } catch (_) {/* ignore */}
  });

  test('可迁移库：export 再 import，明文一致', () async {
    final t = await _testSettings('123456');
    final keys = t.keys;

    final db1 = DbService(
      databaseFilePathOverride: p.join(tempRoot.path, 'main_a.db'),
    );
    await db1.open();
    final vault1 = VaultRepository(db: db1, keys: keys);
    await vault1.createAccount(title: '导出标题', username: 'u1', password: 'p1');
    await vault1.setAccountImageFromBytes(vault1.accounts.single, kTinyPngBytes);
    final exportedMd5 = vault1.accounts.single.imageMd5;
    final exportedVaultB64 = vault1.accounts.single.imageVaultEncB64;
    expect(exportedMd5, isNotNull);
    expect(exportedVaultB64, isNotNull);

    final exportPath = p.join(tempRoot.path, 'portable_export.db');
    await PortableDatabase.exportToPath(
      mainDb: db1,
      keys: keys,
      destinationPath: exportPath,
    );
    db1.close();

    final db2 = DbService(
      databaseFilePathOverride: p.join(tempRoot.path, 'main_b.db'),
    );
    await db2.open();
    final vault2 = VaultRepository(db: db2, keys: keys);

    await PortableDatabase.importFromPath(
      mainDb: db2,
      keys: keys,
      sourcePath: exportPath,
      onConflict: _alwaysOverwrite,
    );
    await vault2.reloadFromDb();

    expect(vault2.accounts, hasLength(1));
    expect(vault2.accounts.single.title, '导出标题');
    expect(vault2.accounts.single.username, 'u1');
    expect(vault2.accounts.single.imageMd5, exportedMd5);
    expect(vault2.accounts.single.imageVaultEncB64, exportedVaultB64);
    db2.close();
  });

  test('双「设备」共享内存桶：A 推送后 B 拉取，账号明文一致', () async {
    final t = await _testSettings('9999');
    final settings = t.settings;
    final keys = t.keys;
    await settings.setS3FolderBase('accounts_manager');

    final dbA = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'dev_a.db'));
    await dbA.open();
    final vaultA = VaultRepository(db: dbA, keys: keys);
    await vaultA.createAccount(title: '云端一条', username: 'sync_u', password: 'sync_p');

    final syncA = S3SyncService(
      settings: settings,
      db: dbA,
      crypto: kCrypto,
      vault: vaultA,
      blobStoreOverride: sharedBlob,
    );
    await syncA.sync(onConflict: _alwaysOverwrite);

    dbA.close();

    final dbB = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'dev_b.db'));
    await dbB.open();
    final vaultB = VaultRepository(db: dbB, keys: keys);

    final syncB = S3SyncService(
      settings: settings,
      db: dbB,
      crypto: kCrypto,
      vault: vaultB,
      blobStoreOverride: sharedBlob,
    );
    await syncB.sync(onConflict: _alwaysOverwrite);
    await vaultB.reloadFromDb();

    expect(vaultB.accounts, hasLength(1));
    expect(vaultB.accounts.single.title, '云端一条');
    expect(vaultB.accounts.single.username, 'sync_u');
    dbB.close();
  });

  test('双设备 S3：.img 上传；B 全量同步不拉 .img；ensure 拉取一次后再次 ensure 不重复 GET', () async {
    final t = await _testSettings('8888');
    final settings = t.settings;
    final keys = t.keys;
    await settings.setS3FolderBase('accounts_manager');
    final prefix = settings.effectiveObjectPrefix;

    final dbA = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'img_a.db'));
    await dbA.open();
    final vaultA = VaultRepository(db: dbA, keys: keys);
    await vaultA.createAccount(title: '带图', username: 'u', password: 'p');
    final guid = vaultA.accounts.single.guid;
    await vaultA.setAccountImageFromBytes(vaultA.accounts.single, kTinyPngBytes);

    final syncA = S3SyncService(
      settings: settings,
      db: dbA,
      crypto: kCrypto,
      vault: vaultA,
      blobStoreOverride: sharedBlob,
    );
    await syncA.sync(onConflict: _alwaysOverwrite);

    final imgKey = '$prefix/records/$guid.img';
    expect(sharedBlob.snapshot.containsKey(imgKey), isTrue);

    final binKey = '$prefix/records/$guid.bin';
    final binOuter = jsonDecode(utf8.decode(sharedBlob.snapshot[binKey]!)) as Map<String, dynamic>;
    final wireNonce = base64Decode(binOuter['nonceB64']! as String);
    final wireCipher = base64Decode(binOuter['cipherB64']! as String);
    final binUpdatedAt = (binOuter['updatedAt'] as num).toInt();
    final wirePlainProbe = await kCrypto.decryptJson(
      key: keys.wireKey,
      nonce: wireNonce,
      ciphertext: wireCipher,
      aad: recordRowAad(guid, 'account', binUpdatedAt),
    );
    expect(wirePlainProbe['imageMd5'], isNotNull, reason: 'wire 明文须含 imageMd5');

    // 云端对象必须用 wireKey 加密：用本地库密钥解不开（密钥分离）。
    expect(
      () => kCrypto.decryptJson(
        key: keys.vaultKey,
        nonce: wireNonce,
        ciphertext: wireCipher,
        aad: recordRowAad(guid, 'account', binUpdatedAt),
      ),
      throwsA(anything),
    );

    dbA.close();

    sharedBlob.getObjectCounts.clear();

    final dbB = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'img_b.db'));
    await dbB.open();
    final vaultB = VaultRepository(db: dbB, keys: keys);

    final syncB = S3SyncService(
      settings: settings,
      db: dbB,
      crypto: kCrypto,
      vault: vaultB,
      blobStoreOverride: sharedBlob,
    );
    await syncB.sync(onConflict: _alwaysOverwrite);
    await vaultB.reloadFromDb();

    expect(vaultB.accounts.single.imageMd5, isNotNull);
    expect(vaultB.accounts.single.imageVaultEncB64, isNull);
    expect(await vaultB.decryptAccountImageBytes(vaultB.accounts.single), isNull);

    final getsAfterSync = sharedBlob.getObjectCounts[imgKey] ?? 0;
    expect(getsAfterSync, 0);

    await syncB.ensureRecordImageCached(guid);
    await vaultB.reloadFromDb();

    expect(vaultB.accounts.single.imageVaultEncB64, isNotNull);
    expect(await vaultB.decryptAccountImageBytes(vaultB.accounts.single), isNotNull);

    final getsAfterFirstEnsure = sharedBlob.getObjectCounts[imgKey] ?? 0;
    expect(getsAfterFirstEnsure, 1);

    await syncB.ensureRecordImageCached(guid);
    expect(sharedBlob.getObjectCounts[imgKey] ?? 0, 1);

    dbB.close();
  });

  test('S3 租约未过期且非本持有者时 sync 抛出 S3SyncLeaseHeldException', () async {
    final t = await _testSettings('1111');
    final settings = t.settings;
    final keys = t.keys;
    await settings.setS3FolderBase('accounts_manager');

    final lockKey = '${settings.effectiveObjectPrefix}/.accounts-manager-sync-lock.json';
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await sharedBlob.putObject(
      lockKey,
      Uint8List.fromList(
        utf8.encode(jsonEncode({'holder': 'other-device', 'until': now + 3600000})),
      ),
      contentType: 'application/json',
    );

    final db = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'lease.db'));
    await db.open();
    final vault = VaultRepository(db: db, keys: keys);

    final sync = S3SyncService(
      settings: settings,
      db: db,
      crypto: kCrypto,
      vault: vault,
      blobStoreOverride: sharedBlob,
    );

    expect(
      () => sync.sync(onConflict: _alwaysOverwrite),
      throwsA(isA<S3SyncLeaseHeldException>()),
    );
    db.close();
  });

  test('同一进程内多次 sync 经静态队列串行，Future.wait 仍全部成功', () async {
    final t = await _testSettings('7777');
    final settings = t.settings;
    final keys = t.keys;
    await settings.setS3FolderBase('accounts_manager');

    final dbA = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'par_a.db'));
    await dbA.open();
    final vaultA = VaultRepository(db: dbA, keys: keys);
    await vaultA.createAccount(title: '队列-A', username: 'a', password: 'a');

    final syncA = S3SyncService(
      settings: settings,
      db: dbA,
      crypto: kCrypto,
      vault: vaultA,
      blobStoreOverride: sharedBlob,
    );

    final dbB = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'par_b.db'));
    await dbB.open();
    final vaultB = VaultRepository(db: dbB, keys: keys);

    final syncB = S3SyncService(
      settings: settings,
      db: dbB,
      crypto: kCrypto,
      vault: vaultB,
      blobStoreOverride: sharedBlob,
    );

    await Future.wait<void>([
      syncA.sync(onConflict: _alwaysOverwrite),
      syncB.sync(onConflict: _alwaysOverwrite),
    ]);

    await vaultB.reloadFromDb();
    expect(vaultB.accounts, hasLength(1));
    expect(vaultB.accounts.single.title, '队列-A');
    dbA.close();
    dbB.close();
  });
}
