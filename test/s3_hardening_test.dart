import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:accounts_manager/core/crypto_service.dart';
import 'package:accounts_manager/core/db_service.dart';
import 'package:accounts_manager/core/record_merge_conflict.dart';
import 'package:accounts_manager/core/s3/s3_client.dart';
import 'package:accounts_manager/core/s3/s3_sync_service.dart';
import 'package:accounts_manager/core/settings_service.dart';
import 'package:accounts_manager/core/vault_keys.dart';
import 'package:accounts_manager/core/vault_repository.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_path_provider.dart';
import 'support/memory_s3_blob_store.dart';

const int _kIters = 1000;
const CryptoService _crypto = CryptoService();

Future<RecordMergeDecision> _alwaysOverwrite(RecordMergeConflict _) async =>
    RecordMergeDecision.overwrite;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late MemoryS3BlobStore blob;
  late SettingsService settings;
  late VaultKeys keys;

  setUp(() async {
    tempRoot = Directory.systemTemp.createTempSync('am_s3_hardening');
    PathProviderPlatform.instance = FakePathProvider(tempRoot.path);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    keys = await VaultKeys.derive('7777', iterations: _kIters);
    settings = await SettingsService.loadForUser(prefs, const FlutterSecureStorage(), keys.uid);
    await settings.setS3FolderBase('accounts_manager');
    blob = MemoryS3BlobStore();
  });

  tearDown(() {
    try {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    } catch (_) {/* ignore */}
  });

  String manifestKey() => '${settings.effectiveObjectPrefix}/manifest.v1.json';

  Future<VaultRepository> openVault(String name) async {
    final db = DbService(databaseFilePathOverride: p.join(tempRoot.path, '$name.db'));
    await db.open();
    return VaultRepository(db: db, keys: keys);
  }

  S3SyncService syncFor(DbService db, VaultRepository vault) => S3SyncService(
        settings: settings,
        db: db,
        crypto: _crypto,
        vault: vault,
        blobStoreOverride: blob,
      );

  test('清单被篡改（改某条 updatedAt）时拒绝同步', () async {
    final vault = await openVault('a');
    await vault.createAccount(title: '原件', username: 'u', password: 'p');
    await syncFor(vault.db, vault).sync(onConflict: _alwaysOverwrite);

    // 篡改清单：把第一条的 updatedAt 加一
    final raw = jsonDecode(utf8.decode(blob.snapshot[manifestKey()]!)) as Map<String, dynamic>;
    final items = (raw['items'] as List).cast<Map<String, dynamic>>();
    items.first['updatedAt'] = (items.first['updatedAt'] as num).toInt() + 1;
    raw['items'] = items;
    await blob.putObject(
      manifestKey(),
      Uint8List.fromList(utf8.encode(jsonEncode(raw))),
      contentType: 'application/json',
    );

    final vaultB = await openVault('b');
    await expectLater(
      syncFor(vaultB.db, vaultB).sync(onConflict: _alwaysOverwrite),
      throwsA(
        predicate((e) => e is StateError && e.toString().contains('校验失败')),
      ),
    );
  });

  test('清单缺少 mac（旧版格式）时拒绝同步并给出明确提示', () async {
    final payload = {
      'schema': 1,
      'generatedAt': DateTime.now().toUtc().millisecondsSinceEpoch,
      'items': <Object>[],
    };
    await blob.putObject(
      manifestKey(),
      Uint8List.fromList(utf8.encode(jsonEncode(payload))),
      contentType: 'application/json',
    );

    final vault = await openVault('c');
    await expectLater(
      syncFor(vault.db, vault).sync(onConflict: _alwaysOverwrite),
      throwsA(
        predicate((e) => e is StateError && e.toString().contains('缺少完整性校验')),
      ),
    );
  });

  test('正常的 mac 清单可以正常往返（不误报）', () async {
    final vault = await openVault('d');
    await vault.createAccount(title: '往返', username: 'u', password: 'p');
    await syncFor(vault.db, vault).sync(onConflict: _alwaysOverwrite);

    final raw = jsonDecode(utf8.decode(blob.snapshot[manifestKey()]!)) as Map<String, dynamic>;
    expect(raw['schema'], 2);
    expect(raw['mac'], isA<String>());

    final vaultB = await openVault('e');
    await syncFor(vaultB.db, vaultB).sync(onConflict: _alwaysOverwrite);
    await vaultB.reloadFromDb();
    expect(vaultB.accounts.single.title, '往返');
  });

  test('过期租约可被接管，未过期租约拒绝', () async {
    final lockKey = '${settings.effectiveObjectPrefix}/.accounts-manager-sync-lock.json';
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;

    // 未过期：拒绝
    await blob.putObject(
      lockKey,
      Uint8List.fromList(utf8.encode(jsonEncode({'holder': 'other', 'until': now + 60000}))),
      contentType: 'application/json',
    );
    final vault1 = await openVault('f');
    await expectLater(
      syncFor(vault1.db, vault1).sync(onConflict: _alwaysOverwrite),
      throwsA(isA<Exception>()),
    );

    // 已过期：接管成功
    await blob.putObject(
      lockKey,
      Uint8List.fromList(utf8.encode(jsonEncode({'holder': 'other', 'until': now - 60000}))),
      contentType: 'application/json',
    );
    final vault2 = await openVault('g');
    await vault2.createAccount(title: '接管', username: 'u', password: 'p');
    await syncFor(vault2.db, vault2).sync(onConflict: _alwaysOverwrite);
    expect(blob.snapshot.containsKey(manifestKey()), isTrue);
  });

  group('Endpoint 必须 https', () {
    S3Client clientWith(String endpoint) => S3Client(
          endpoint: endpoint,
          region: 'us-east-1',
          bucket: 'b',
          accessKeyId: 'ak',
          secretAccessKey: 'sk',
        );

    test('http 被拒绝', () async {
      final r = await clientWith('http://s3.example.com')
          .signedListObjectsV2Diagnostic(prefix: 'p/');
      expect(r.throwable, isNotNull);
      expect(r.throwable.toString(), contains('https'));
    });

    test('没有协议头被拒绝', () async {
      final r = await clientWith('s3.example.com').signedListObjectsV2Diagnostic(prefix: 'p/');
      expect(r.throwable, isNotNull);
      expect(r.throwable.toString(), contains('https'));
    });
  });
}
