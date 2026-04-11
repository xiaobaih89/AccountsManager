import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SettingsService {
  SettingsService(this._prefs, this._secure);

  final SharedPreferences _prefs;
  final FlutterSecureStorage _secure;

  static Future<SettingsService> load() async {
    final prefs = await SharedPreferences.getInstance();
    const secure = FlutterSecureStorage();
    return SettingsService(prefs, secure);
  }

  static const _kSalt = 'crypto.salt.b64';
  static const _kScreenshotBlock = 'security.block_screenshot';
  static const _kClipboardClearSeconds = 'security.clipboard_clear_seconds';
  static const _kS3Endpoint = 's3.endpoint';
  static const _kS3Region = 's3.region';
  static const _kS3Bucket = 's3.bucket';
  static const _kS3Prefix = 's3.prefix';
  static const _kS3PathStyle = 's3.path_style';
  static const _kS3AutoSync = 's3.auto_sync';
  static const _kS3LastSyncOkMs = 's3.last_sync_ok_epoch_ms';
  static const _kS3AccessKey = 's3.access_key';
  static const _kS3SecretKey = 's3.secret_key';

  Uint8List getOrCreateSalt() {
    final b64 = _prefs.getString(_kSalt);
    if (b64 != null) return base64Decode(b64);
    final rnd = Random.secure();
    final bytes = Uint8List(16);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = rnd.nextInt(256);
    }
    _prefs.setString(_kSalt, base64Encode(bytes));
    return bytes;
  }

  bool get blockScreenshot => _prefs.getBool(_kScreenshotBlock) ?? false;
  Future<void> setBlockScreenshot(bool v) => _prefs.setBool(_kScreenshotBlock, v);

  int get clipboardClearSeconds => _prefs.getInt(_kClipboardClearSeconds) ?? 15;
  Future<void> setClipboardClearSeconds(int seconds) => _prefs.setInt(_kClipboardClearSeconds, seconds);

  String get s3Endpoint => _prefs.getString(_kS3Endpoint) ?? '';
  Future<void> setS3Endpoint(String v) => _prefs.setString(_kS3Endpoint, v.trim());

  String get s3Region => _prefs.getString(_kS3Region) ?? '';
  Future<void> setS3Region(String v) => _prefs.setString(_kS3Region, v.trim());

  String get s3Bucket => _prefs.getString(_kS3Bucket) ?? '';
  Future<void> setS3Bucket(String v) => _prefs.setString(_kS3Bucket, v.trim());

  String get s3Prefix => _prefs.getString(_kS3Prefix) ?? 'accounts_manager';
  Future<void> setS3Prefix(String v) => _prefs.setString(_kS3Prefix, v.trim().isEmpty ? 'accounts_manager' : v.trim());

  /// true：路径风格 `endpoint/bucket/key`；false：虚拟主机 `bucket.endpoint/key`（部分国内网关仅支持后者）。
  bool get s3UsePathStyle => _prefs.getBool(_kS3PathStyle) ?? true;
  Future<void> setS3UsePathStyle(bool v) => _prefs.setBool(_kS3PathStyle, v);

  /// 启动/回到前台时自动同步（有 1 分钟最小间隔；仅在前台生命周期触发）。
  bool get s3AutoSync => _prefs.getBool(_kS3AutoSync) ?? false;
  Future<void> setS3AutoSync(bool v) => _prefs.setBool(_kS3AutoSync, v);

  /// 最近一次**成功**完成 S3 同步的 UTC 毫秒时间戳（Epoch ms）。
  int? get s3LastSyncSuccessEpochMs {
    final v = _prefs.getInt(_kS3LastSyncOkMs);
    if (v == null || v <= 0) return null;
    return v;
  }

  Future<void> setS3LastSyncSuccessEpochMs(int utcMs) => _prefs.setInt(_kS3LastSyncOkMs, utcMs);

  Future<void> setS3AccessKey(String v) => _secure.write(key: _kS3AccessKey, value: v.trim());
  Future<void> setS3SecretKey(String v) => _secure.write(key: _kS3SecretKey, value: v.trim());

  Future<String> getS3AccessKey() async => (await _secure.read(key: _kS3AccessKey))?.trim() ?? '';
  Future<String> getS3SecretKey() async => (await _secure.read(key: _kS3SecretKey))?.trim() ?? '';

  Future<void> clearS3Keys() async {
    await _secure.delete(key: _kS3AccessKey);
    await _secure.delete(key: _kS3SecretKey);
  }
}

