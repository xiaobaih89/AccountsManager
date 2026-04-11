import 'package:flutter/foundation.dart';

import 'core/crypto_service.dart';
import 'core/db_service.dart';
import 'core/portable_database.dart';
import 'core/record_merge_conflict.dart';
import 'core/security_service.dart';
import 'core/settings_service.dart';
import 'core/vault_repository.dart';

class AppState extends ChangeNotifier {
  AppState({
    required this.settings,
    required this.db,
    required this.vault,
  });

  final SettingsService settings;
  final DbService db;
  final VaultRepository vault;

  bool _isReady = false;
  bool get isReady => _isReady;

  bool _isUnlocked = false;
  bool get isUnlocked => _isUnlocked;

  static Future<AppState> bootstrap() async {
    final settings = await SettingsService.load();
    final db = DbService();
    await db.open();

    final salt = settings.getOrCreateSalt();
    final crypto = CryptoService(salt: salt);
    final vault = VaultRepository(db: db, crypto: crypto);

    final state = AppState(settings: settings, db: db, vault: vault);
    await SecurityService.applyScreenshotProtection(settings.blockScreenshot);
    state._isReady = true;
    return state;
  }

  Future<void> unlock(String pin) async {
    await vault.unlockWithPin(pin);
    _isUnlocked = true;
    notifyListeners();
  }

  Future<void> lock() async {
    await vault.lock();
    _isUnlocked = false;
    notifyListeners();
  }

  Future<void> changePin(String newPin) async {
    await vault.changePin(newPin);
    notifyListeners();
  }

  Future<void> reload() async {
    await vault.reloadFromDb();
    notifyListeners();
  }

  /// 导出可迁移库：用固定盐 `whosyourdaddy` + [pin] 重加密后写入目标路径（本机 SharedPreferences 盐不变）。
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

  /// 导入可迁移库：用固定盐 + [pin] 解密后，按 GUID 合并写入（冲突由 [onConflict] 决定）；会锁定。
  Future<void> importPortableDatabase(
    String sourcePath,
    String pin, {
    required RecordMergeConflictResolver onConflict,
  }) async {
    await lock();
    await PortableDatabase.importFromPath(
      mainDb: db,
      localCrypto: vault.crypto,
      pin: pin,
      sourcePath: sourcePath,
      onConflict: onConflict,
    );
    notifyListeners();
  }

  @override
  void dispose() {
    db.close();
    super.dispose();
  }
}

