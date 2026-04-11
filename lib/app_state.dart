import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/crypto_service.dart';
import 'core/db_service.dart';
import 'core/portable_database.dart';
import 'core/record_merge_conflict.dart';
import 'core/record_merge_storage.dart';
import 'core/record_row_aad.dart';
import 'core/security_service.dart';
import 'core/settings_service.dart';
import 'core/s3/s3_sync_lock.dart';
import 'core/s3/s3_sync_service.dart';
import 'core/user_identity.dart';
import 'core/vault_repository.dart';

class AppState extends ChangeNotifier {
  AppState._(this._prefs, this._secure);

  final SharedPreferences _prefs;
  final FlutterSecureStorage _secure;

  String? _userId;
  SettingsService? _settings;
  DbService? _db;
  VaultRepository? _vault;

  /// 与云端明文不一致、待用户处理的 GUID（账号/笔记）。
  final Set<String> cloudConflictGuids = <String>{};

  SettingsService get settings => _settings ?? (throw StateError('未登录'));
  DbService get db => _db ?? (throw StateError('未登录'));
  VaultRepository get vault => _vault ?? (throw StateError('未登录'));

  String? get userId => _userId;

  bool _isReady = false;
  bool get isReady => _isReady;

  bool _isUnlocked = false;
  bool get isUnlocked => _isUnlocked;

  static Future<AppState> bootstrap() async {
    final prefs = await SharedPreferences.getInstance();
    const secure = FlutterSecureStorage();
    final state = AppState._(prefs, secure);
    state._isReady = true;
    return state;
  }

  Future<String> _databasePathForUser(String uid) async {
    final dir = await getApplicationSupportDirectory();
    return p.join(dir.path, 'accounts_$uid.db');
  }

  Future<void> _disposeFullSession() async {
    await _vault?.lock();
    _db?.close();
    _userId = null;
    _settings = null;
    _db = null;
    _vault = null;
    cloudConflictGuids.clear();
    _isUnlocked = false;
  }

  Future<bool> get isS3Configured async {
    if (_settings == null) return false;
    final s = _settings!;
    if (s.s3Endpoint.isEmpty || s.s3Bucket.isEmpty) return false;
    final ak = await s.getS3AccessKey();
    final sk = await s.getS3SecretKey();
    return ak.isNotEmpty && sk.isNotEmpty;
  }

  /// 输入 PIN：同一用户则仅解锁保险库；否则关闭旧会话并以新用户打开库文件。
  Future<void> unlock(String pin) async {
    final uid = userIdFromPin(pin);
    if (_db != null && _settings != null && _vault != null) {
      if (_userId == uid) {
        await _vault!.unlockWithPin(pin);
        _isUnlocked = true;
        await SecurityService.applyScreenshotProtection(_settings!.blockScreenshot);
        notifyListeners();
        return;
      }
      await _disposeFullSession();
    }

    final settings = await SettingsService.loadForUser(_prefs, _secure, uid);
    if (!settings.hasUserS3FolderBaseKey) {
      await settings.setS3FolderBase('accounts_manager');
    }

    final userDbPath = await _databasePathForUser(uid);
    final db = DbService(databaseFilePathOverride: userDbPath);
    await db.open();
    final crypto = CryptoService(salt: SettingsService.fixedLocalSalt);
    final vault = VaultRepository(db: db, crypto: crypto);
    await vault.unlockWithPin(pin);

    _userId = uid;
    _settings = settings;
    _db = db;
    _vault = vault;
    cloudConflictGuids.clear();
    _isUnlocked = true;
    await SecurityService.applyScreenshotProtection(settings.blockScreenshot);
    notifyListeners();
  }

  Future<void> lock() async {
    await _vault?.lock();
    _isUnlocked = false;
    notifyListeners();
  }

  Future<void> migrateToNewPin(String newPin) async {
    final oldVault = vault;
    final oldDb = db;
    final oldUserId = _userId ?? (throw StateError('未登录'));
    final newUserId = userIdFromPin(newPin);
    if (newUserId == oldUserId) return;

    final plains = <Map<String, Object?>>[];
    for (final row in oldDb.listAllRows()) {
      final aad = recordRowAad(row.guid, row.type, row.updatedAt);
      try {
        final m = await oldVault.crypto.decryptJson(
          key: oldVault.syncKey,
          nonce: row.nonce,
          ciphertext: row.ciphertext,
          aad: aad,
        );
        plains.add(m);
      } catch (_) {}
    }

    await oldVault.lock();
    oldDb.close();

    final newDbPath = await _databasePathForUser(newUserId);
    final newUserAccountIsNewOnDevice = !File(newDbPath).existsSync();

    final newSettings = await SettingsService.loadForUser(_prefs, _secure, newUserId);
    if (newUserAccountIsNewOnDevice) {
      await newSettings.copySettingsFromUser(oldUserId);
    } else if (!newSettings.hasUserS3FolderBaseKey) {
      await newSettings.setS3FolderBase('accounts_manager');
    }

    final newPath = await _databasePathForUser(newUserId);
    final newDb = DbService(databaseFilePathOverride: newPath);
    await newDb.open();
    final newCrypto = CryptoService(salt: SettingsService.fixedLocalSalt);
    final newVault = VaultRepository(db: newDb, crypto: newCrypto);
    await newVault.unlockWithPin(newPin);

    for (final jsonMap in plains) {
      await upsertPlainJsonRow(
        db: newDb,
        crypto: newCrypto,
        key: newVault.syncKey,
        jsonMap: jsonMap,
      );
    }
    await newVault.reloadFromDb();

    try {
      await File(await _databasePathForUser(oldUserId)).delete();
    } catch (_) {}

    await SettingsService.clearAllKeysForUser(_prefs, oldUserId);

    _userId = newUserId;
    _settings = newSettings;
    _db = newDb;
    _vault = newVault;
    cloudConflictGuids.clear();
    _isUnlocked = true;
    await SecurityService.applyScreenshotProtection(newSettings.blockScreenshot);
    notifyListeners();
  }

  Future<void> reload() async {
    await vault.reloadFromDb();
    notifyListeners();
  }

  /// 仅下载云端并合并；返回的冲突 GUID 写入 [cloudConflictGuids]。
  /// 成功或未配置 S3 时返回 null；若远端租约被其他客户端占用则返回可展示给用户的提示文案。
  Future<String?> runCloudDownloadOnly() async {
    if (!await isS3Configured) return null;
    final svc = S3SyncService(
      settings: settings,
      db: db,
      crypto: vault.crypto,
      vault: vault,
    );
    try {
      final more = await svc.syncDownloadOnly();
      cloudConflictGuids.addAll(more);
      await reload();
      notifyListeners();
      return null;
    } on S3SyncLeaseHeldException catch (e) {
      return e.message;
    }
  }

  /// 写入记录后尝试同步该条；失败则加入冲突集合。
  /// 正常完成返回 null；若被同步租约拒绝则返回提示文案（未更新冲突标记）。
  Future<String?> afterRecordSaved(String guid, {Map<String, Object?>? plainBefore}) async {
    if (!await isS3Configured) return null;
    final svc = S3SyncService(
      settings: settings,
      db: db,
      crypto: vault.crypto,
      vault: vault,
    );
    try {
      final ok = await svc.syncSingleRecordAfterSave(guid, plainBefore: plainBefore);
      if (!ok) {
        cloudConflictGuids.add(guid);
        notifyListeners();
      } else {
        if (cloudConflictGuids.remove(guid)) notifyListeners();
      }
      return null;
    } on S3SyncLeaseHeldException catch (e) {
      return e.message;
    }
  }

  void removeConflictFlag(String guid) {
    if (cloudConflictGuids.remove(guid)) notifyListeners();
  }

  /// 拉取本地与云端明文，用于冲突弹窗对比（需已配置 S3）。
  /// 详情展示前：若仅有 [imageMd5] 而无本地 vault 缓存，从 S3 拉取 `.img`。
  Future<void> ensureRecordImageLocal(String guid) async {
    if (!await isS3Configured) return;
    final svc = S3SyncService(
      settings: settings,
      db: db,
      crypto: vault.crypto,
      vault: vault,
    );
    await svc.ensureRecordImageCached(guid);
    await reload();
    notifyListeners();
  }

  Future<RecordMergeConflict?> loadCloudConflictComparison(String guid) async {
    if (!await isS3Configured) return null;
    final svc = S3SyncService(
      settings: settings,
      db: db,
      crypto: vault.crypto,
      vault: vault,
    );
    try {
      return await svc.loadConflictComparisonForUi(guid);
    } catch (_) {
      return null;
    }
  }

  Future<void> resolveConflictApplyLocal(String guid) async {
    final svc = S3SyncService(
      settings: settings,
      db: db,
      crypto: vault.crypto,
      vault: vault,
    );
    await svc.forcePushRecord(guid);
    cloudConflictGuids.remove(guid);
    await reload();
    notifyListeners();
  }

  Future<void> resolveConflictApplyRemote(String guid) async {
    final svc = S3SyncService(
      settings: settings,
      db: db,
      crypto: vault.crypto,
      vault: vault,
    );
    await svc.forcePullRecord(guid);
    cloudConflictGuids.remove(guid);
    await reload();
    notifyListeners();
  }

  Future<void> resolveConflictKeepBoth(String guid) async {
    final svc = S3SyncService(
      settings: settings,
      db: db,
      crypto: vault.crypto,
      vault: vault,
    );
    await svc.keepBothFromRemote(guid);
    cloudConflictGuids.remove(guid);
    await reload();
    notifyListeners();
  }

  Future<void> exportPortableDatabase(String destinationPath, String pin) async {
    await PortableDatabase.exportToPath(
      mainDb: db,
      localCrypto: vault.crypto,
      pin: pin,
      destinationPath: destinationPath,
    );
    if (_isUnlocked) {
      await vault.reloadFromDb();
    }
    notifyListeners();
  }

  Future<void> importPortableDatabase(
    String sourcePath,
    String pin, {
    required RecordMergeConflictResolver onConflict,
  }) async {
    await vault.lock();
    _isUnlocked = false;
    notifyListeners();

    await PortableDatabase.importFromPath(
      mainDb: db,
      localCrypto: vault.crypto,
      pin: pin,
      sourcePath: sourcePath,
      onConflict: onConflict,
    );

    await vault.unlockWithPin(pin);
    _isUnlocked = true;
    await vault.reloadFromDb();
    notifyListeners();
  }

  @override
  void dispose() {
    _db?.close();
    super.dispose();
  }
}
