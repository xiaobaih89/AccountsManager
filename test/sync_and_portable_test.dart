import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:accounts_manager/core/crypto_service.dart';
import 'package:accounts_manager/core/db_service.dart';
import 'package:accounts_manager/core/portable_database.dart';
import 'package:accounts_manager/core/record_merge_conflict.dart';
import 'package:accounts_manager/core/settings_service.dart';
import 'package:accounts_manager/core/s3/s3_sync_lock.dart';
import 'package:accounts_manager/core/s3/s3_sync_service.dart';
import 'package:accounts_manager/core/vault_repository.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_path_provider.dart';
import 'support/memory_s3_blob_store.dart';

Future<RecordMergeDecision> _alwaysOverwrite(RecordMergeConflict _) async =>
    RecordMergeDecision.overwrite;

Uint8List _randomSalt16() {
  final rnd = Random.secure();
  final b = Uint8List(16);
  for (var i = 0; i < b.length; i++) {
    b[i] = rnd.nextInt(256);
  }
  return b;
}

void _setSaltB64(SharedPreferences prefs, Uint8List salt) {
  prefs.setString('crypto.salt.b64', base64Encode(salt));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late MemoryS3BlobStore sharedBlob;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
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

  test('可迁移库：export 后换本机盐再 import，明文一致', () async {
    final prefs = await SharedPreferences.getInstance();
    const secure = FlutterSecureStorage();
    final settings = SettingsService(prefs, secure);
    _setSaltB64(prefs, _randomSalt16());

    final db1 = DbService(
      databaseFilePathOverride: p.join(tempRoot.path, 'main_a.db'),
    );
    await db1.open();
    final crypto1 = CryptoService(salt: settings.getOrCreateSalt());
    final vault1 = VaultRepository(db: db1, crypto: crypto1);
    await vault1.unlockWithPin('123456');
    await vault1.createAccount(title: '导出标题', username: 'u1', password: 'p1');

    final exportPath = p.join(tempRoot.path, 'portable_export.db');
    await PortableDatabase.exportToPath(
      mainDb: db1,
      localCrypto: crypto1,
      pin: '123456',
      destinationPath: exportPath,
    );
    db1.close();

    _setSaltB64(prefs, _randomSalt16());
    final db2 = DbService(
      databaseFilePathOverride: p.join(tempRoot.path, 'main_b.db'),
    );
    await db2.open();
    final crypto2 = CryptoService(salt: settings.getOrCreateSalt());
    final vault2 = VaultRepository(db: db2, crypto: crypto2);
    await vault2.unlockWithPin('123456');

    await PortableDatabase.importFromPath(
      mainDb: db2,
      localCrypto: crypto2,
      pin: '123456',
      sourcePath: exportPath,
      onConflict: _alwaysOverwrite,
    );
    await vault2.reloadFromDb();

    expect(vault2.accounts, hasLength(1));
    expect(vault2.accounts.single.title, '导出标题');
    expect(vault2.accounts.single.username, 'u1');
    db2.close();
  });

  test('双「设备」共享内存桶：A 推送后 B 拉取，账号明文一致', () async {
    final prefs = await SharedPreferences.getInstance();
    const secure = FlutterSecureStorage();
    final settings = SettingsService(prefs, secure);
    await settings.setS3Prefix('accounts_manager');

    _setSaltB64(prefs, _randomSalt16());
    final dbA = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'dev_a.db'));
    await dbA.open();
    final cryptoA = CryptoService(salt: settings.getOrCreateSalt());
    final vaultA = VaultRepository(db: dbA, crypto: cryptoA);
    await vaultA.unlockWithPin('9999');
    await vaultA.createAccount(title: '云端一条', username: 'sync_u', password: 'sync_p');

    final syncA = S3SyncService(
      settings: settings,
      db: dbA,
      crypto: cryptoA,
      vault: vaultA,
      blobStoreOverride: sharedBlob,
    );
    await syncA.sync(onConflict: _alwaysOverwrite);

    dbA.close();

    _setSaltB64(prefs, _randomSalt16());
    final dbB = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'dev_b.db'));
    await dbB.open();
    final cryptoB = CryptoService(salt: settings.getOrCreateSalt());
    final vaultB = VaultRepository(db: dbB, crypto: cryptoB);
    await vaultB.unlockWithPin('9999');

    final syncB = S3SyncService(
      settings: settings,
      db: dbB,
      crypto: cryptoB,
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

  test('S3 租约未过期且非本持有者时 sync 抛出 S3SyncLeaseHeldException', () async {
    final prefs = await SharedPreferences.getInstance();
    const secure = FlutterSecureStorage();
    final settings = SettingsService(prefs, secure);
    await settings.setS3Prefix('accounts_manager');

    final lockKey = 'accounts_manager/.accounts-manager-sync-lock.json';
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await sharedBlob.putObject(
      lockKey,
      Uint8List.fromList(
        utf8.encode(jsonEncode({'holder': 'other-device', 'until': now + 3600000})),
      ),
      contentType: 'application/json',
    );

    _setSaltB64(prefs, _randomSalt16());
    final db = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'lease.db'));
    await db.open();
    final crypto = CryptoService(salt: settings.getOrCreateSalt());
    final vault = VaultRepository(db: db, crypto: crypto);
    await vault.unlockWithPin('1111');

    final sync = S3SyncService(
      settings: settings,
      db: db,
      crypto: crypto,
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
    final prefs = await SharedPreferences.getInstance();
    const secure = FlutterSecureStorage();
    final settings = SettingsService(prefs, secure);
    await settings.setS3Prefix('accounts_manager');

    _setSaltB64(prefs, _randomSalt16());
    final dbA = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'par_a.db'));
    await dbA.open();
    final cryptoA = CryptoService(salt: settings.getOrCreateSalt());
    final vaultA = VaultRepository(db: dbA, crypto: cryptoA);
    await vaultA.unlockWithPin('7777');
    await vaultA.createAccount(title: '队列-A', username: 'a', password: 'a');

    final syncA = S3SyncService(
      settings: settings,
      db: dbA,
      crypto: cryptoA,
      vault: vaultA,
      blobStoreOverride: sharedBlob,
    );

    _setSaltB64(prefs, _randomSalt16());
    final dbB = DbService(databaseFilePathOverride: p.join(tempRoot.path, 'par_b.db'));
    await dbB.open();
    final cryptoB = CryptoService(salt: settings.getOrCreateSalt());
    final vaultB = VaultRepository(db: dbB, crypto: cryptoB);
    await vaultB.unlockWithPin('7777');

    final syncB = S3SyncService(
      settings: settings,
      db: dbB,
      crypto: cryptoB,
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
