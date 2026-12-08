import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sync_config_link.dart';

/// 按主密码派生的 [userId]（16 位十六进制）隔离配置与安全存储键。
///
/// 注意：本类**不参与密钥派生**。密钥（含本地库与云端两把）统一由
/// `VaultKeys.derive` 从主密码派生，见 `vault_keys.dart`。
class SettingsService {
  SettingsService(this._prefs, this._secure, this._userId);

  final SharedPreferences _prefs;
  final FlutterSecureStorage _secure;
  final String _userId;

  static Future<SettingsService> loadForUser(
    SharedPreferences prefs,
    FlutterSecureStorage secure,
    String userId,
  ) async {
    return SettingsService(prefs, secure, userId);
  }

  String _k(String key) => 'u_${_userId}_$key';

  static const _kScreenshotBlock = 'security.block_screenshot';
  static const _kClipboardClearSeconds = 'security.clipboard_clear_seconds';
  static const _kAutoLockMinutes = 'security.auto_lock_minutes';
  static const _kLockOnBackground = 'security.lock_on_background';
  static const _kS3Endpoint = 's3.endpoint';
  static const _kS3Region = 's3.region';
  static const _kS3Bucket = 's3.bucket';
  /// 仅保存「文件夹名」一段，如 `accounts_manager`，不含用户 ID。
  static const _kS3FolderBase = 's3.prefix';
  static const _kS3PathStyle = 's3.path_style';
  static const _kS3LastSyncOkMs = 's3.last_sync_ok_epoch_ms';

  String _secureKey(String base) => 'u_${_userId}_$base';

  /// 是否已保存过对象前缀中的「文件夹」配置。
  bool get hasUserS3FolderBaseKey => _prefs.containsKey(_k(_kS3FolderBase));

  /// 用户可编辑的云上「根文件夹」名（默认 `accounts_manager`），实际对象路径见 [effectiveObjectPrefix]。
  String get s3FolderBase {
    final v = _prefs.getString(_k(_kS3FolderBase));
    if (v != null && v.trim().isNotEmpty) {
      return _normalizeFolderSegment(v);
    }
    return 'accounts_manager';
  }

  Future<void> setS3FolderBase(String v) async {
    await _prefs.setString(_k(_kS3FolderBase), _normalizeFolderSegment(v));
  }

  /// 实际 S3 对象键前缀：`{文件夹}/{16位用户ID}`，用户不可见 ID 段。
  String get effectiveObjectPrefix {
    final b = s3FolderBase;
    return '$b/$_userId';
  }

  static String _normalizeFolderSegment(String v) {
    var s = v.trim().replaceAll(r'\', '/');
    while (s.startsWith('/')) {
      s = s.substring(1);
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s.isEmpty ? 'accounts_manager' : s;
  }

  bool get blockScreenshot => _prefs.getBool(_k(_kScreenshotBlock)) ?? false;
  Future<void> setBlockScreenshot(bool v) => _prefs.setBool(_k(_kScreenshotBlock), v);

  int get clipboardClearSeconds => _prefs.getInt(_k(_kClipboardClearSeconds)) ?? 15;
  Future<void> setClipboardClearSeconds(int seconds) => _prefs.setInt(_k(_kClipboardClearSeconds), seconds);

  /// 闲置多少分钟后自动锁定；0 表示关闭。默认 5 分钟。
  int get autoLockMinutes => _prefs.getInt(_k(_kAutoLockMinutes)) ?? 5;
  Future<void> setAutoLockMinutes(int minutes) => _prefs.setInt(_k(_kAutoLockMinutes), minutes);

  /// 切到后台（Windows 最小化 / Android 切走）时是否立即锁定。默认开启。
  bool get lockOnBackground => _prefs.getBool(_k(_kLockOnBackground)) ?? true;
  Future<void> setLockOnBackground(bool v) => _prefs.setBool(_k(_kLockOnBackground), v);

  String get s3Endpoint => _prefs.getString(_k(_kS3Endpoint)) ?? '';
  Future<void> setS3Endpoint(String v) => _prefs.setString(_k(_kS3Endpoint), v.trim());

  String get s3Region => _prefs.getString(_k(_kS3Region)) ?? '';
  Future<void> setS3Region(String v) => _prefs.setString(_k(_kS3Region), v.trim());

  String get s3Bucket => _prefs.getString(_k(_kS3Bucket)) ?? '';
  Future<void> setS3Bucket(String v) => _prefs.setString(_k(_kS3Bucket), v.trim());

  bool get s3UsePathStyle => _prefs.getBool(_k(_kS3PathStyle)) ?? true;
  Future<void> setS3UsePathStyle(bool v) => _prefs.setBool(_k(_kS3PathStyle), v);

  int? get s3LastSyncSuccessEpochMs {
    final v = _prefs.getInt(_k(_kS3LastSyncOkMs));
    if (v == null || v <= 0) return null;
    return v;
  }

  Future<void> setS3LastSyncSuccessEpochMs(int utcMs) => _prefs.setInt(_k(_kS3LastSyncOkMs), utcMs);

  static const _kS3AccessKey = 's3.access_key';
  static const _kS3SecretKey = 's3.secret_key';

  Future<void> setS3AccessKey(String v) => _secure.write(key: _secureKey(_kS3AccessKey), value: v.trim());
  Future<void> setS3SecretKey(String v) => _secure.write(key: _secureKey(_kS3SecretKey), value: v.trim());

  Future<String> getS3AccessKey() async => (await _secure.read(key: _secureKey(_kS3AccessKey)))?.trim() ?? '';
  Future<String> getS3SecretKey() async => (await _secure.read(key: _secureKey(_kS3SecretKey)))?.trim() ?? '';

  Future<void> clearS3Keys() async {
    await _secure.delete(key: _secureKey(_kS3AccessKey));
    await _secure.delete(key: _secureKey(_kS3SecretKey));
  }

  /// 读出当前用户的完整云同步配置（含安全存储里的 AK/SK），用于生成导出链接。
  Future<S3SyncConfig> readS3Config() async => S3SyncConfig(
        endpoint: s3Endpoint,
        region: s3Region,
        bucket: s3Bucket,
        accessKey: await getS3AccessKey(),
        secretKey: await getS3SecretKey(),
        folderBase: s3FolderBase,
        usePathStyle: s3UsePathStyle,
      );

  /// 用导入的配置覆盖本机设置。
  Future<void> applyS3Config(S3SyncConfig c) async {
    await setS3Endpoint(c.endpoint);
    await setS3Region(c.region);
    await setS3Bucket(c.bucket);
    await setS3FolderBase(c.folderBase);
    await setS3UsePathStyle(c.usePathStyle);
    await setS3AccessKey(c.accessKey);
    await setS3SecretKey(c.secretKey);
  }

  /// 将 [fromUserId] 的本机偏好与安全存储（S3 密钥等）复制到当前用户（目标用户）。
  /// 用于「切换到新 PIN」且目标在本机尚无可识别账户时，沿用当前会话的连接与选项。
  Future<void> copySettingsFromUser(String fromUserId) async {
    final src = SettingsService(_prefs, _secure, fromUserId);
    await setBlockScreenshot(src.blockScreenshot);
    await setClipboardClearSeconds(src.clipboardClearSeconds);
    await setAutoLockMinutes(src.autoLockMinutes);
    await setLockOnBackground(src.lockOnBackground);
    await setS3Endpoint(src.s3Endpoint);
    await setS3Region(src.s3Region);
    await setS3Bucket(src.s3Bucket);
    await setS3UsePathStyle(src.s3UsePathStyle);
    if (src.hasUserS3FolderBaseKey) {
      await setS3FolderBase(src.s3FolderBase);
    }
    final last = src.s3LastSyncSuccessEpochMs;
    if (last != null && last > 0) {
      await setS3LastSyncSuccessEpochMs(last);
    }
    final ak = await src.getS3AccessKey();
    final sk = await src.getS3SecretKey();
    await setS3AccessKey(ak);
    await setS3SecretKey(sk);
  }

  static Future<void> clearAllKeysForUser(SharedPreferences prefs, String userId) async {
    final prefix = 'u_${userId}_';
    for (final k in prefs.getKeys().toList()) {
      if (k.startsWith(prefix)) {
        await prefs.remove(k);
      }
    }
  }
}
