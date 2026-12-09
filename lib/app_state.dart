import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/clipboard_guard.dart';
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
import 'core/vault_keys.dart';
import 'core/vault_repository.dart';

/// 主密码下没有对应保险库（输错密码、或从未创建）。
class VaultNotFoundException implements Exception {
  const VaultNotFoundException();
  @override
  String toString() => '主密码不正确，或该主密码下还没有保险库';
}

/// 该主密码下已经有保险库（创建时不该走到这里）。
class VaultAlreadyExistsException implements Exception {
  const VaultAlreadyExistsException();
  @override
  String toString() => '该主密码下已存在保险库，请直接解锁';
}

/// 应用状态。
///
/// 关键约束：**解锁绝不新建库**。旧实现里任何密码都会算出 uid 并打开/新建一个
/// 库文件，导致输错密码时用户看到一个空库并以为数据丢了。现在解锁若找不到
/// 库文件就抛 [VaultNotFoundException]，新建必须显式走 [createVault]。
class AppState extends ChangeNotifier {
  AppState._(this._prefs, this._secure);

  final SharedPreferences _prefs;
  final FlutterSecureStorage _secure;

  static const CryptoService _crypto = CryptoService();

  String? _userId;
  SettingsService? _settings;
  DbService? _db;
  VaultRepository? _vault;

  /// 与云端明文不一致、待用户处理的 GUID（账号/笔记）。
  final Set<String> cloudConflictGuids = <String>{};

  SettingsService get settings => _settings ?? (throw StateError('未登录'));
  DbService get db => _db ?? (throw StateError('未登录'));

  /// 数据库打开时写探测失败的说明；为空表示可写。
  ///
  /// 打开阶段不再因为"写不进去"而拒绝解锁（那样会把用户挡在数据外面），
  /// 改为在这里暴露状态，界面提示"当前只读"。
  String? get dbOpenDiagnosis => _db?.openDiagnosis;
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

  /// 本机已存在的保险库 uid 列表（用于提示「已有保险库，请直接解锁」）。
  Future<List<String>> listLocalVaultUids() async {
    final dir = await getApplicationSupportDirectory();
    if (!await dir.exists()) return const [];
    final re = RegExp(r'^accounts_([0-9a-f]{16})\.db$');
    final out = <String>[];
    await for (final entity in dir.list()) {
      final m = re.firstMatch(p.basename(entity.path));
      if (m != null) out.add(m.group(1)!);
    }
    return out;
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

  /// 用已派生的密钥打开（或新建）保险库并进入会话。
  Future<void> _attach(VaultKeys keys) async {
    await _disposeFullSession();

    final settings = await SettingsService.loadForUser(_prefs, _secure, keys.uid);
    if (!settings.hasUserS3FolderBaseKey) {
      await settings.setS3FolderBase('accounts_manager');
    }

    final db = DbService(databaseFilePathOverride: await _databasePathForUser(keys.uid));
    await db.open();
    final vault = VaultRepository(db: db, keys: keys);
    await vault.reloadFromDb();

    _userId = keys.uid;
    _settings = settings;
    _db = db;
    _vault = vault;
    cloudConflictGuids.clear();
    _isUnlocked = true;
    await SecurityService.applyScreenshotProtection(settings.blockScreenshot);
    notifyListeners();
  }

  /// 解锁已有保险库。主密码不对（无对应库文件）时抛 [VaultNotFoundException]，**不新建库**。
  Future<void> unlock(String masterPassword) async {
    final keys = await VaultKeys.derive(masterPassword);
    final path = await _databasePathForUser(keys.uid);
    if (!await File(path).exists()) {
      throw const VaultNotFoundException();
    }
    await _attach(keys);
  }

  /// 新建保险库。该主密码下已有库时抛 [VaultAlreadyExistsException]。
  Future<void> createVault(String masterPassword) async {
    final keys = await VaultKeys.derive(masterPassword);
    final path = await _databasePathForUser(keys.uid);
    if (await File(path).exists()) {
      throw const VaultAlreadyExistsException();
    }
    await _attach(keys);
  }

  Future<void> lock() async {
    await _vault?.lock();
    _isUnlocked = false;
    // 锁定时顺手清掉本应用写进剪贴板的敏感内容（若是我们写的）。
    await ClipboardGuard.clearIfOurs();
    notifyListeners();
  }

  Future<bool> get isS3Configured async {
    if (_settings == null) return false;
    final s = _settings!;
    if (s.s3Endpoint.isEmpty || s.s3Bucket.isEmpty) return false;
    final ak = await s.getS3AccessKey();
    final sk = await s.getS3SecretKey();
    return ak.isNotEmpty && sk.isNotEmpty;
  }

  /// 修改主密码：先把整库解密到内存，再用新密钥写入临时库并逐条回读校验，
  /// 校验通过才原子替换；旧库改名为 `.bak.<时间戳>` 保留，不删除。
  Future<void> changeMasterPassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final oldKeys = vault.keys;
    final oldDb = db;
    final oldUserId = _userId ?? (throw StateError('未登录'));

    final verify = await VaultKeys.derive(currentPassword);
    if (verify.uid != oldUserId) {
      throw StateError('当前主密码不正确');
    }

    final newKeys = await VaultKeys.derive(newPassword);
    if (newKeys.uid == oldUserId) {
      throw StateError('新主密码不能与当前主密码相同');
    }
    final newPath = await _databasePathForUser(newKeys.uid);
    if (await File(newPath).exists()) {
      throw StateError('该主密码下已存在另一个保险库，请换一个主密码');
    }

    // 1. 整库解密到内存。
    final plains = <Map<String, Object?>>[];
    for (final row in oldDb.listAllRows()) {
      final aad = recordRowAad(row.guid, row.type, row.updatedAt);
      try {
        plains.add(await _crypto.decryptJson(
          key: oldKeys.vaultKey,
          nonce: row.nonce,
          ciphertext: row.ciphertext,
          aad: aad,
        ));
      } catch (_) {
        // 无法解密的行（历史损坏）跳过，不阻断换密。
      }
    }

    final oldPath = await _databasePathForUser(oldUserId);

    // 2. 旧库关闭（Windows 下文件被占用无法改名）。
    await vault.lock();
    _isUnlocked = false;
    _db?.close();
    _db = null;
    _vault = null;
    notifyListeners();

    final tmpPath = '$newPath.tmp';
    try {
      final tmp = File(tmpPath);
      if (await tmp.exists()) await tmp.delete();

      final tmpDb = DbService(databaseFilePathOverride: tmpPath);
      await tmpDb.open();
      try {
        for (final plain in plains) {
          await upsertPlainJsonRow(
            db: tmpDb,
            crypto: _crypto,
            key: newKeys.vaultKey,
            jsonMap: plain,
          );
        }
        // 3. 回读校验：每一条都必须能用新密钥解开。
        for (final row in tmpDb.listAllRows()) {
          await _crypto.decryptJson(
            key: newKeys.vaultKey,
            nonce: row.nonce,
            ciphertext: row.ciphertext,
            aad: recordRowAad(row.guid, row.type, row.updatedAt),
          );
        }
      } finally {
        tmpDb.close();
      }

      // 4. 原子替换 + 旧库留档。
      await File(tmpPath).rename(newPath);
      try {
        await File(oldPath).rename('$oldPath.bak.${DateTime.now().millisecondsSinceEpoch}');
      } catch (_) {
        // 改名失败也继续：新库已就绪，旧库原样保留在旧路径，不会丢数据。
      }
    } catch (e) {
      // 失败回滚：删掉半成品，重开旧库恢复会话。
      try {
        final tmp = File(tmpPath);
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      final settings = await SettingsService.loadForUser(_prefs, _secure, oldUserId);
      final db = DbService(databaseFilePathOverride: oldPath);
      await db.open();
      final v = VaultRepository(db: db, keys: oldKeys);
      await v.reloadFromDb();
      _userId = oldUserId;
      _settings = settings;
      _db = db;
      _vault = v;
      _isUnlocked = true;
      notifyListeners();
      rethrow;
    }

    // 5. 切换到新库：沿用本机的 S3 等设置。
    final newSettings = await SettingsService.loadForUser(_prefs, _secure, newKeys.uid);
    await newSettings.copySettingsFromUser(oldUserId);
    if (!newSettings.hasUserS3FolderBaseKey) {
      await newSettings.setS3FolderBase('accounts_manager');
    }

    final newDb = DbService(databaseFilePathOverride: newPath);
    await newDb.open();
    final newVault = VaultRepository(db: newDb, keys: newKeys);
    await newVault.reloadFromDb();

    _userId = newKeys.uid;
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

  /// 完整同步（设置页「立即同步」）结束后调用：本轮枚举到的冲突都已处理，
  /// 清空标记。
  ///
  /// 以前只有"单条解决"才会 remove，完整同步从不清理这个集合，
  /// 于是账号/笔记上的 ⚠️ 图标一直留着，必须重启才消失。
  void clearCloudConflicts() {
    if (cloudConflictGuids.isEmpty) return;
    cloudConflictGuids.clear();
    notifyListeners();
  }

  /// 仅下载云端并合并；返回的冲突 GUID 写入 [cloudConflictGuids]。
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

  /// 导出可迁移库。[currentPassword] 用于二次确认身份。
  Future<void> exportPortableDatabase(String destinationPath, String currentPassword) async {
    final verify = await VaultKeys.derive(currentPassword);
    if (verify.uid != userId) {
      throw StateError('主密码不正确');
    }
    await PortableDatabase.exportToPath(
      mainDb: db,
      keys: vault.keys,
      destinationPath: destinationPath,
    );
    if (_isUnlocked) {
      await vault.reloadFromDb();
    }
    notifyListeners();
  }

  /// 导入可迁移库。[currentPassword] 用于二次确认身份。
  Future<void> importPortableDatabase(
    String sourcePath,
    String currentPassword, {
    required RecordMergeConflictResolver onConflict,
  }) async {
    final verify = await VaultKeys.derive(currentPassword);
    if (verify.uid != userId) {
      throw StateError('主密码不正确');
    }
    final keys = vault.keys;
    await vault.lock();
    _isUnlocked = false;
    notifyListeners();

    try {
      await PortableDatabase.importFromPath(
        mainDb: db,
        keys: keys,
        sourcePath: sourcePath,
        onConflict: onConflict,
      );
    } finally {
      vault.unlockWith(keys);
      _isUnlocked = true;
      await vault.reloadFromDb();
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _db?.close();
    super.dispose();
  }
}
