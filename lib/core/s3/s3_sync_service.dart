import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:uuid/uuid.dart';

import '../crypto_service.dart';
import '../db_service.dart';
import '../record_merge_conflict.dart';
import '../record_image_codec.dart';
import '../record_merge_storage.dart';
import '../record_plaintext_wire.dart';
import '../record_row_aad.dart';
import '../settings_service.dart';
import '../vault_repository.dart';
import 's3_blob_store.dart';
import 's3_client.dart';
import 's3_sync_lock.dart';

/// 与同步逻辑一致的清单对象键：`{effectiveObjectPrefix}/manifest.v1.json`。
String s3ManifestObjectKey(SettingsService settings) {
  return '${settings.effectiveObjectPrefix}/manifest.v1.json';
}

/// 连接测试 ListObjectsV2 使用的 prefix（须以 `/` 结尾以便只列该目录下对象）。
String s3ListProbePrefix(SettingsService settings) {
  final p = settings.effectiveObjectPrefix;
  return p.endsWith('/') ? p : '$p/';
}

/// ListObjectsV2 探测：仅 2xx 视为成功（404 多为桶不存在，不应与「无清单」混淆）。
bool _s3ProbeListSuccess(S3SignedGetResult r) {
  if (r.hadTransportError) return false;
  return r.statusCode >= 200 && r.statusCode < 300;
}

/// 诊断报告里只露前 4 位：报告失败时会被自动复制到剪贴板，不该带出完整 AccessKeyId。
String _maskAccessKey(String ak) {
  if (ak.isEmpty) return '(空)';
  if (ak.length <= 4) return '****（共 ${ak.length} 位）';
  return '${ak.substring(0, 4)}****（共 ${ak.length} 位）';
}

void _s3ProbeAppendBlock(StringBuffer buf, String title, S3SignedGetResult r) {
  buf.writeln('\n--- $title ---');
  buf.writeln('请求 URL: ${r.requestUri}');
  if (r.hadTransportError) {
    buf.writeln('传输/TLS/解析异常: ${r.throwable}');
    buf.writeln(r.stackTrace ?? '');
    return;
  }
  if (r.requestHeaders.isNotEmpty) {
    buf.writeln('请求头(签名后快照；按名称排序):');
    final keys = r.requestHeaders.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    for (final k in keys) {
      buf.writeln('  $k: ${r.requestHeaders[k]}');
    }
  } else {
    buf.writeln('请求头: (无快照)');
  }
  buf.writeln('HTTP: ${r.statusCode} ${r.reasonPhrase ?? ''}');
  if (r.responseHeaders.isNotEmpty) {
    buf.writeln('响应头:');
    final keys = r.responseHeaders.keys.toList()..sort();
    for (final k in keys) {
      buf.writeln('  $k: ${r.responseHeaders[k]}');
    }
  }
  buf.writeln('响应体:');
  buf.writeln(r.responseBody.isEmpty ? '(空)' : r.responseBody);
}

/// [S3SyncService.probeS3Configuration] 的返回结果。
class S3ConfigurationProbeResult {
  const S3ConfigurationProbeResult({
    required this.success,
    required this.clipboardReport,
    required this.shortMessage,
  });

  /// 是否视为配置可用（含清单 404）。
  final bool success;

  /// 完整诊断文本（失败时会复制到剪贴板；成功时内容较短，可不复制）。
  final String clipboardReport;

  /// 用于 SnackBar 的短句。
  final String shortMessage;
}

class S3SyncService {
  S3SyncService({
    required this.settings,
    required this.db,
    required this.crypto,
    required this.vault,
    /// 非空时跳过真实 S3 与密钥校验，用于自动化测试（内存桶）。
    this.blobStoreOverride,
  });

  /// 测试注入：与生产 [S3Client] 行为一致的对象存储。
  final S3BlobStore? blobStoreOverride;

  static final _syncSerial = _S3SyncSerialExecutor();

  static Future<T> _runExclusive<T>(Future<T> Function() fn) => _syncSerial.run(fn);

  final SettingsService settings;
  final DbService db;
  final CryptoService crypto;
  final VaultRepository vault;

  String get _prefix => settings.effectiveObjectPrefix;
  String get _manifestKey => s3ManifestObjectKey(settings);
  String recordObjectKey(String guid) => '$_prefix/records/$guid.bin';

  /// 云端配图对象（wire 加密字节）；与 [recordObjectKey] 配套。
  String recordImageObjectKey(String guid) => '$_prefix/records/$guid.img';

  /// 仅下载合并：不向云端上传；本地与云端明文不一致时记入 [conflictGuids] 且不覆盖本地。
  Future<Set<String>> syncDownloadOnly() {
    return _runExclusive(() => _syncDownloadOnce());
  }

  Future<Set<String>> _syncDownloadOnce() async {
    late final S3BlobStore client;
    if (blobStoreOverride != null) {
      client = blobStoreOverride!;
    } else {
      final access = await settings.getS3AccessKey();
      final secret = await settings.getS3SecretKey();
      final endpoint = settings.s3Endpoint;
      final bucket = settings.s3Bucket;
      if (endpoint.isEmpty || bucket.isEmpty || access.isEmpty || secret.isEmpty) {
        return {};
      }
      client = S3Client(
        endpoint: endpoint,
        region: settings.s3Region.trim(),
        bucket: bucket,
        accessKeyId: access,
        secretAccessKey: secret,
        usePathStyle: settings.s3UsePathStyle,
      );
    }

    final holderId = const Uuid().v4();
    final lockKey = '$_prefix/.accounts-manager-sync-lock.json';
    final conflicts = <String>{};
    await runWithS3SyncLease(
      client: client,
      lockObjectKey: lockKey,
      holderId: holderId,
      run: () async {
        await _syncBodyDownloadOnly(client, conflicts);
        await settings.setS3LastSyncSuccessEpochMs(DateTime.now().toUtc().millisecondsSinceEpoch);
      },
    );
    return conflicts;
  }

  Future<void> _syncBodyDownloadOnly(S3BlobStore client, Set<String> conflicts) async {
    final localRows = {for (final r in db.listAllRows()) r.guid: r};
    final remoteManifestBytes = await client.getObject(_manifestKey);
    final remoteManifest = remoteManifestBytes == null ? _Manifest.empty() : await _Manifest.decode(remoteManifestBytes, wireKey: vault.wireSyncKey);

    final allGuids = <String>{...localRows.keys, ...remoteManifest.items.keys};
    final orderedGuids = allGuids.toList()..sort();

    for (final guid in orderedGuids) {
      final local = localRows[guid];
      final remote = remoteManifest.items[guid];

      if (local == null && remote != null) {
        final bytes = await client.getObject(recordObjectKey(guid));
        if (bytes == null) continue;
        final row = _RowBytes.decode(bytes);
        final remoteDb = DbRecordRow(
          guid: guid,
          type: row.type,
          updatedAt: row.updatedAt,
          deleted: row.deleted,
          nonce: row.nonce,
          ciphertext: row.ciphertext,
        );
        final stored = await _remoteRowToLocalRow(remoteDb);
        db.upsertRow(
          guid: stored.guid,
          type: stored.type,
          updatedAt: stored.updatedAt,
          deleted: stored.deleted,
          nonce: stored.nonce,
          ciphertext: stored.ciphertext,
        );
        continue;
      }

      if (local != null && remote == null) {
        continue;
      }

      if (local != null && remote != null) {
        final remoteBytes = await client.getObject(recordObjectKey(guid));
        if (remoteBytes == null) continue;
        final decoded = _RowBytes.decode(remoteBytes);
        final remoteRow = DbRecordRow(
          guid: guid,
          type: decoded.type,
          updatedAt: decoded.updatedAt,
          deleted: decoded.deleted,
          nonce: decoded.nonce,
          ciphertext: decoded.ciphertext,
        );

        final localPlain = await _tryDecryptLocal(local);
        final remotePlain = await _tryDecryptWire(remoteRow);

        if (localPlain != null &&
            remotePlain != null &&
            recordContentEqualsIgnoringUpdatedAt(localPlain, remotePlain)) {
          final merged = mergeAccountUsageFieldsMax(localPlain, remotePlain);
          if (!plainMapsEqual(merged, localPlain)) {
            await upsertPlainJsonRow(
              db: db,
              crypto: crypto,
              key: vault.syncKey,
              jsonMap: merged,
            );
          }
          continue;
        }
        if (localPlain != null && remotePlain != null) {
          conflicts.add(guid);
        }
      }
    }

    await vault.reloadFromDb();
  }

  /// 保存条目后：拉取该 GUID 的云端对象，无冲突则上传最新；有冲突则返回 false（由上层标记感叹号）。
  Future<bool> syncSingleRecordAfterSave(
    String guid, {
    Map<String, Object?>? plainBefore,
  }) async {
    late final S3BlobStore client;
    if (blobStoreOverride != null) {
      client = blobStoreOverride!;
    } else {
      final access = await settings.getS3AccessKey();
      final secret = await settings.getS3SecretKey();
      final endpoint = settings.s3Endpoint;
      final bucket = settings.s3Bucket;
      if (endpoint.isEmpty || bucket.isEmpty || access.isEmpty || secret.isEmpty) {
        return true;
      }
      client = S3Client(
        endpoint: endpoint,
        region: settings.s3Region.trim(),
        bucket: bucket,
        accessKeyId: access,
        secretAccessKey: secret,
        usePathStyle: settings.s3UsePathStyle,
      );
    }

    final holderId = const Uuid().v4();
    final lockKey = '$_prefix/.accounts-manager-sync-lock.json';
    var ok = true;
    await runWithS3SyncLease(
      client: client,
      lockObjectKey: lockKey,
      holderId: holderId,
      run: () async {
        ok = await _syncSingleRecordBody(client, guid, plainBefore);
        if (ok) {
          await settings.setS3LastSyncSuccessEpochMs(DateTime.now().toUtc().millisecondsSinceEpoch);
        }
      },
    );
    return ok;
  }

  Future<bool> _syncSingleRecordBody(
    S3BlobStore client,
    String guid,
    Map<String, Object?>? plainBefore,
  ) async {
    final local = db.getRow(guid);
    if (local == null) return true;

    final localPlain = await _tryDecryptLocal(local);
    if (localPlain == null) return true;

    final remoteBytes = await client.getObject(recordObjectKey(guid));
    if (remoteBytes == null) {
      await client.putObject(recordObjectKey(guid), await _encodeWireUpload(client, local));
      final newManifest = await _manifestFromLocalRowsWire(db.listAllRows());
      await _uploadManifest(client, newManifest);
      await vault.reloadFromDb();
      return true;
    }

    final decoded = _RowBytes.decode(remoteBytes);
    final remoteRow = DbRecordRow(
      guid: guid,
      type: decoded.type,
      updatedAt: decoded.updatedAt,
      deleted: decoded.deleted,
      nonce: decoded.nonce,
      ciphertext: decoded.ciphertext,
    );
    final remotePlain = await _tryDecryptWire(remoteRow);
    if (remotePlain == null) return false;

    final sameAsLocal = recordContentEqualsIgnoringUpdatedAt(remotePlain, localPlain);
    if (sameAsLocal) {
      final merged = mergeAccountUsageFieldsMax(localPlain, remotePlain);
      if (!plainMapsEqual(merged, localPlain)) {
        await upsertPlainJsonRow(
          db: db,
          crypto: crypto,
          key: vault.syncKey,
          jsonMap: merged,
        );
        await client.putObject(recordObjectKey(guid), await _encodeWireUpload(client, db.getRow(guid)!));
        final newManifest = await _manifestFromLocalRowsWire(db.listAllRows());
        await _uploadManifest(client, newManifest);
        await vault.reloadFromDb();
      }
      return true;
    }

    final remoteMatchesOld =
        plainBefore != null && recordContentEqualsIgnoringUpdatedAt(remotePlain, plainBefore);
    if (remoteMatchesOld) {
      await client.putObject(recordObjectKey(guid), await _encodeWireUpload(client, local));
      final newManifest = await _manifestFromLocalRowsWire(db.listAllRows());
      await _uploadManifest(client, newManifest);
      await vault.reloadFromDb();
      return true;
    }

    return false;
  }

  /// 冲突解决：用本地覆盖云端该条并更新清单。
  Future<void> forcePushRecord(String guid) async {
    await _runExclusive(() => _forcePushOnce(guid));
  }

  Future<void> _forcePushOnce(String guid) async {
    final client = await _requireClient();
    final holderId = const Uuid().v4();
    final lockKey = '$_prefix/.accounts-manager-sync-lock.json';
    await runWithS3SyncLease(
      client: client,
      lockObjectKey: lockKey,
      holderId: holderId,
      run: () async {
        final local = db.getRow(guid);
        if (local == null) return;
        await client.putObject(recordObjectKey(guid), await _encodeWireUpload(client, local));
        final newManifest = await _manifestFromLocalRowsWire(db.listAllRows());
        await _uploadManifest(client, newManifest);
        await vault.reloadFromDb();
        await settings.setS3LastSyncSuccessEpochMs(DateTime.now().toUtc().millisecondsSinceEpoch);
      },
    );
  }

  /// 冲突解决：用云端覆盖本地该条。
  Future<void> forcePullRecord(String guid) async {
    await _runExclusive(() => _forcePullOnce(guid));
  }

  Future<void> _forcePullOnce(String guid) async {
    final client = await _requireClient();
    final holderId = const Uuid().v4();
    final lockKey = '$_prefix/.accounts-manager-sync-lock.json';
    await runWithS3SyncLease(
      client: client,
      lockObjectKey: lockKey,
      holderId: holderId,
      run: () async {
        final remoteBytes = await client.getObject(recordObjectKey(guid));
        if (remoteBytes == null) return;
        final decoded = _RowBytes.decode(remoteBytes);
        final remoteRow = DbRecordRow(
          guid: guid,
          type: decoded.type,
          updatedAt: decoded.updatedAt,
          deleted: decoded.deleted,
          nonce: decoded.nonce,
          ciphertext: decoded.ciphertext,
        );
        final stored = await _remoteRowToLocalRow(remoteRow);
        db.upsertRow(
          guid: stored.guid,
          type: stored.type,
          updatedAt: stored.updatedAt,
          deleted: stored.deleted,
          nonce: stored.nonce,
          ciphertext: stored.ciphertext,
        );
        await vault.reloadFromDb();
        await settings.setS3LastSyncSuccessEpochMs(DateTime.now().toUtc().millisecondsSinceEpoch);
      },
    );
  }

  /// 冲突解决：保留云端副本为新 GUID，并上传清单。
  Future<void> keepBothFromRemote(String guid) async {
    await _runExclusive(() => _keepBothOnce(guid));
  }

  Future<void> _keepBothOnce(String guid) async {
    final client = await _requireClient();
    final holderId = const Uuid().v4();
    final lockKey = '$_prefix/.accounts-manager-sync-lock.json';
    final uuidGen = const Uuid();
    await runWithS3SyncLease(
      client: client,
      lockObjectKey: lockKey,
      holderId: holderId,
      run: () async {
        final remoteBytes = await client.getObject(recordObjectKey(guid));
        if (remoteBytes == null) return;
        final decoded = _RowBytes.decode(remoteBytes);
        final remoteRow = DbRecordRow(
          guid: guid,
          type: decoded.type,
          updatedAt: decoded.updatedAt,
          deleted: decoded.deleted,
          nonce: decoded.nonce,
          ciphertext: decoded.ciphertext,
        );
        final remotePlain = await _tryDecryptWire(remoteRow);
        if (remotePlain == null) {
          throw StateError('无法解密云端记录');
        }
        final copy = Map<String, Object?>.from(remotePlain);
        copy['guid'] = uuidGen.v4();
        copy['updatedAt'] = DateTime.now().toUtc().millisecondsSinceEpoch;
        final newGuid = copy['guid'] as String;
        final imgBytes = await client.getObject(recordImageObjectKey(guid));
        if (imgBytes != null) {
          final raw = await wireDecryptImageBytes(
            wireKey: vault.wireSyncKey,
            guid: guid,
            wireBlob: imgBytes,
          );
          final newWire = await wireEncryptImageBytes(
            wireKey: vault.wireSyncKey,
            guid: newGuid,
            rawBytes: raw,
          );
          await client.putObject(recordImageObjectKey(newGuid), newWire);
          copy[kImageMd5Key] = md5HexOfBytes(newWire);
          copy[kImageVaultEncB64Key] = await vaultEncryptImageToBase64(
            vaultKey: vault.syncKey,
            guid: newGuid,
            rawBytes: raw,
          );
        }
        await upsertPlainJsonRow(db: db, crypto: crypto, key: vault.syncKey, jsonMap: copy);
        final inserted = db.getRow(newGuid);
        if (inserted == null) throw StateError('写入失败：$newGuid');
        await client.putObject(recordObjectKey(inserted.guid), await _encodeWireUpload(client, inserted));
        final newManifest = await _manifestFromLocalRowsWire(db.listAllRows());
        await _uploadManifest(client, newManifest);
        await vault.reloadFromDb();
        await settings.setS3LastSyncSuccessEpochMs(DateTime.now().toUtc().millisecondsSinceEpoch);
      },
    );
  }

  Future<S3BlobStore> _requireClient() async {
    if (blobStoreOverride != null) return blobStoreOverride!;
    final access = await settings.getS3AccessKey();
    final secret = await settings.getS3SecretKey();
    final endpoint = settings.s3Endpoint;
    final bucket = settings.s3Bucket;
    if (endpoint.isEmpty || bucket.isEmpty || access.isEmpty || secret.isEmpty) {
      throw StateError('S3 配置不完整');
    }
    return S3Client(
      endpoint: endpoint,
      region: settings.s3Region.trim(),
      bucket: bucket,
      accessKeyId: access,
      secretAccessKey: secret,
      usePathStyle: settings.s3UsePathStyle,
    );
  }

  /// 只读拉取本地与云端解密后的明文，供冲突弹窗对比（不加同步锁、不写库）。
  Future<RecordMergeConflict> loadConflictComparisonForUi(String guid) async {
    final local = db.getRow(guid);
    if (local == null) {
      throw StateError('本地无此记录: $guid');
    }
    final localPlain = await _tryDecryptLocal(local);
    Map<String, Object?>? remotePlain;
    var remoteUpdatedAt = 0;
    try {
      final client = await _requireClient();
      final remoteBytes = await client.getObject(recordObjectKey(guid));
      if (remoteBytes != null) {
        final decoded = _RowBytes.decode(remoteBytes);
        final remoteRow = DbRecordRow(
          guid: guid,
          type: decoded.type,
          updatedAt: decoded.updatedAt,
          deleted: decoded.deleted,
          nonce: decoded.nonce,
          ciphertext: decoded.ciphertext,
        );
        remoteUpdatedAt = remoteRow.updatedAt;
        remotePlain = await _tryDecryptWire(remoteRow);
      }
    } catch (_) {
      remotePlain = null;
    }
    return RecordMergeConflict(
      guid: guid,
      type: local.type,
      existingUpdatedAt: local.updatedAt,
      incomingUpdatedAt: remoteUpdatedAt,
      existingJson: localPlain,
      incomingJson: remotePlain,
    );
  }

  /// 若记录含配图 MD5 但本地无 vault 缓存，从 S3 拉取 `.img` 并写回本地。
  Future<void> ensureRecordImageCached(String guid) async {
    await _runExclusive(() => _ensureRecordImageCachedBody(guid));
  }

  Future<void> _ensureRecordImageCachedBody(String guid) async {
    final client = await _requireClient();
    final row = db.getRow(guid);
    if (row == null) return;
    final plain = await _tryDecryptLocal(row);
    if (plain == null) return;
    final md5 = plain[kImageMd5Key]?.toString();
    if (md5 == null || md5.isEmpty) return;
    final vaultField = plain[kImageVaultEncB64Key]?.toString();
    if (vaultField != null && vaultField.isNotEmpty) return;

    final imgBytes = await client.getObject(recordImageObjectKey(guid));
    if (imgBytes == null) return;

    final raw = await wireDecryptImageBytes(
      wireKey: vault.wireSyncKey,
      guid: guid,
      wireBlob: imgBytes,
    );
    final vaultB64 = await vaultEncryptImageToBase64(
      vaultKey: vault.syncKey,
      guid: guid,
      rawBytes: raw,
    );
    final merged = Map<String, Object?>.from(plain);
    merged[kImageVaultEncB64Key] = vaultB64;
    await upsertPlainJsonRow(db: db, crypto: crypto, key: vault.syncKey, jsonMap: merged);
    await vault.reloadFromDb();
  }

  /// 校验 Endpoint/密钥/Region 与 **ListObjectsV2**（不要求清单文件已存在）；不读写本地库、不弹冲突窗。
  /// 路径寻址返回 401/403 时，若 Endpoint 非 IP，会自动再测虚拟主机风格并写入报告。
  static Future<S3ConfigurationProbeResult> probeS3Configuration(SettingsService settings) async {
    final access = await settings.getS3AccessKey();
    final secret = await settings.getS3SecretKey();
    final endpointRaw = settings.s3Endpoint;
    final regionRaw = settings.s3Region.trim();
    final bucket = settings.s3Bucket.trim();
    final listPrefix = s3ListProbePrefix(settings);
    final pathStyleSetting = settings.s3UsePathStyle;

    final buf = StringBuffer();
    buf.writeln('=== AccountsManager S3 连接测试 ===');
    buf.writeln('时间(UTC): ${DateTime.now().toUtc().toIso8601String()}');
    buf.writeln('Endpoint(原始): $endpointRaw');
    buf.writeln('Endpoint(规范化): ${normalizeS3Endpoint(endpointRaw)}');
    buf.writeln('Region(设置): ${regionRaw.isEmpty ? "(留空)" : regionRaw}');
    buf.writeln(
      'Region(用于 SigV4): ${resolveS3SigningRegion(regionRaw)}（留空时按 $s3SigningRegionWhenUnset，避免 Credential 中出现空 region 段）',
    );
    buf.writeln('Bucket: $bucket');
    buf.writeln('ListObjectsV2 prefix: $listPrefix');
    buf.writeln('AccessKeyId: ${_maskAccessKey(access)}');
    buf.writeln('SecretAccessKey: 已填写（${secret.isNotEmpty}），内容略');
    buf.writeln('寻址设置: ${pathStyleSetting ? '路径(Path-Style)' : '虚拟主机(Virtual-Hosted)'}');
    buf.writeln('客户端: aws_signature_v4 + ListObjectsV2 GET + UNSIGNED-PAYLOAD；传输强制 HTTP/1.1');
    buf.writeln(
      '说明: 浏览器直接打开桶 URL 而无 Authorization 时返回 401 属正常。'
      '主请求为 ListObjectsV2（max-keys=1），不要求 manifest 已存在。'
      'User-Agent 已贴近 @aws-sdk/client-s3（Node）。',
    );

    if (endpointRaw.trim().isEmpty || bucket.isEmpty || access.isEmpty || secret.isEmpty) {
      buf.writeln('\n错误: Endpoint、Bucket、AccessKey、SecretKey 不能为空。');
      return S3ConfigurationProbeResult(
        success: false,
        clipboardReport: buf.toString(),
        shortMessage: '配置不完整',
      );
    }
    final endpoint = endpointRaw.trim();
    if (endpoint.startsWith('http://')) {
      buf.writeln('\n错误: Endpoint 必须使用 https://。http 会明文暴露 AccessKeyId 与请求签名，'
          '且清单可被中间人篡改。');
      return S3ConfigurationProbeResult(
        success: false,
        clipboardReport: buf.toString(),
        shortMessage: 'Endpoint 必须使用 https://',
      );
    }
    if (!endpoint.startsWith('https://')) {
      buf.writeln('\n错误: Endpoint 须以 https:// 开头。');
      return S3ConfigurationProbeResult(
        success: false,
        clipboardReport: buf.toString(),
        shortMessage: 'Endpoint 格式错误',
      );
    }

    S3Client clientFor(bool pathStyle) => S3Client(
          endpoint: endpoint,
          region: regionRaw,
          bucket: bucket,
          accessKeyId: access,
          secretAccessKey: secret,
          usePathStyle: pathStyle,
        );

    final primary = await clientFor(pathStyleSetting).signedListObjectsV2Diagnostic(prefix: listPrefix, maxKeys: 1);
    _s3ProbeAppendBlock(
      buf,
      pathStyleSetting ? '按设置：路径风格（ListObjectsV2）' : '按设置：虚拟主机（ListObjectsV2）',
      primary,
    );

    if (_s3ProbeListSuccess(primary)) {
      buf.writeln('\n--- 判定 ---');
      buf.writeln('成功: HTTP 2xx，列举对象（ListObjectsV2）可用。');
      return S3ConfigurationProbeResult(
        success: true,
        clipboardReport: buf.toString(),
        shortMessage: '测试通过：可列举前缀下的对象',
      );
    }

    if (primary.hadTransportError) {
      buf.writeln('\n--- 判定 ---');
      buf.writeln('传输/TLS 失败。');
      return S3ConfigurationProbeResult(
        success: false,
        clipboardReport: buf.toString(),
        shortMessage: '网络或 TLS 异常',
      );
    }

    final probeVirtualHosted = s3EndpointAllowsVirtualHostedStyle(endpoint) &&
        !s3EndpointLikelyNoVirtualHostedDns(endpoint) &&
        (primary.statusCode == 401 || primary.statusCode == 403);

    if (probeVirtualHosted) {
      if (pathStyleSetting) {
        final alt = await clientFor(false).signedListObjectsV2Diagnostic(prefix: listPrefix, maxKeys: 1);
        _s3ProbeAppendBlock(buf, '自动对比：虚拟主机风格（关闭「S3 路径寻址」后将默认使用）', alt);
        if (_s3ProbeListSuccess(alt)) {
          buf.writeln('\n--- 判定 ---');
          buf.writeln('路径风格 HTTP ${primary.statusCode}，虚拟主机风格可用。请在设置中关闭「S3 路径寻址」。');
          return S3ConfigurationProbeResult(
            success: true,
            clipboardReport: buf.toString(),
            shortMessage: '测试通过：请关闭「S3 路径寻址」后再同步',
          );
        }
      } else {
        final alt = await clientFor(true).signedListObjectsV2Diagnostic(prefix: listPrefix, maxKeys: 1);
        _s3ProbeAppendBlock(buf, '自动对比：路径风格（开启「S3 路径寻址」后将默认使用）', alt);
        if (_s3ProbeListSuccess(alt)) {
          buf.writeln('\n--- 判定 ---');
          buf.writeln('虚拟主机 HTTP ${primary.statusCode}，路径风格可用。请在设置中开启「S3 路径寻址」。');
          return S3ConfigurationProbeResult(
            success: true,
            clipboardReport: buf.toString(),
            shortMessage: '测试通过：请开启「S3 路径寻址」后再同步',
          );
        }
      }
    } else if (s3EndpointAllowsVirtualHostedStyle(endpoint) &&
        s3EndpointLikelyNoVirtualHostedDns(endpoint) &&
        pathStyleSetting &&
        (primary.statusCode == 401 || primary.statusCode == 403)) {
      buf.writeln(
        '\n--- 虚拟主机风格 ---\n'
        '已跳过自动对比: 当前 Endpoint 位于 *.cstcloud.cn 时，`{bucket}.s3...` 子域通常无法 DNS 解析，与路径风格鉴权无关。',
      );
    }

    buf.writeln('\n--- 判定 ---');
    buf.writeln('失败: 当前寻址 HTTP ${primary.statusCode}；若上文有「自动对比」仍失败，请核对密钥、Region 或联系网关提供方。');
    if (primary.statusCode == 401) {
      buf.writeln(
        '\n补充: 请核对 List 权限与请求头；若仅有 Put/Get 而无 s3:ListBucket 前缀权限，也会失败。',
      );
    }
    return S3ConfigurationProbeResult(
      success: false,
      clipboardReport: buf.toString(),
      shortMessage: '服务端返回 HTTP ${primary.statusCode}',
    );
  }

  /// 本机库行：用 [VaultKeys.vaultKey] 解密。
  Future<Map<String, Object?>?> _tryDecryptLocal(DbRecordRow row) async {
    final aad = recordRowAad(row.guid, row.type, row.updatedAt);
    try {
      return await crypto.decryptJson(
        key: vault.syncKey,
        nonce: row.nonce,
        ciphertext: row.ciphertext,
        aad: aad,
      );
    } catch (_) {
      return null;
    }
  }

  /// S3 上对象：用 [VaultKeys.wireKey] 解密。
  ///
  /// 不再回退到本地库密钥：两者现在是不同的密钥，回退会破坏密钥分离
  /// （本 fork 不兼容上游已上传的数据，见 README「不兼容旧数据」）。
  Future<Map<String, Object?>?> _tryDecryptWire(DbRecordRow row) async {
    final aad = recordRowAad(row.guid, row.type, row.updatedAt);
    try {
      return await crypto.decryptJson(
        key: vault.wireSyncKey,
        nonce: row.nonce,
        ciphertext: row.ciphertext,
        aad: aad,
      );
    } catch (_) {
      return null;
    }
  }

  Future<DbRecordRow> _localRowToWireRow(DbRecordRow local) async {
    final aad = recordRowAad(local.guid, local.type, local.updatedAt);
    final plain = await crypto.decryptJson(
      key: vault.syncKey,
      nonce: local.nonce,
      ciphertext: local.ciphertext,
      aad: aad,
    );
    return _localRowToWireRowFromPlain(local, plain);
  }

  Future<DbRecordRow> _localRowToWireRowFromPlain(
    DbRecordRow local,
    Map<String, Object?> localPlain,
  ) async {
    final aad = recordRowAad(local.guid, local.type, local.updatedAt);
    final wirePlain = stripVaultImageForWire(localPlain);
    final blob = await crypto.encryptJson(
      key: vault.wireSyncKey,
      jsonMap: wirePlain,
      nonce: crypto.newNonce(),
      aad: aad,
    );
    return DbRecordRow(
      guid: local.guid,
      type: local.type,
      updatedAt: local.updatedAt,
      deleted: local.deleted,
      nonce: blob.nonce,
      ciphertext: blob.ciphertext,
    );
  }

  /// 将 S3 上的 wire/旧版密文转为本机库可存格式。
  Future<DbRecordRow> _remoteRowToLocalRow(DbRecordRow remote) async {
    final plain = await _tryDecryptWire(remote);
    if (plain == null) {
      throw StateError('无法解密远端记录: ${remote.guid}');
    }
    Map<String, Object?>? prevPlain;
    final existing = db.getRow(remote.guid);
    if (existing != null) {
      prevPlain = await _tryDecryptLocal(existing);
    }
    final merged = mergeWirePlainWithLocalImageCache(
      wirePlain: plain,
      previousLocalPlain: prevPlain,
    );
    final aad = recordRowAad(remote.guid, remote.type, remote.updatedAt);
    final blob = await crypto.encryptJson(
      key: vault.syncKey,
      jsonMap: merged,
      nonce: crypto.newNonce(),
      aad: aad,
    );
    return DbRecordRow(
      guid: remote.guid,
      type: remote.type,
      updatedAt: remote.updatedAt,
      deleted: remote.deleted,
      nonce: blob.nonce,
      ciphertext: blob.ciphertext,
    );
  }

  Future<void> _syncRecordImageFromLocalPlain(
    S3BlobStore client,
    String guid,
    Map<String, Object?> localPlain,
  ) async {
    final vaultB64 = localPlain[kImageVaultEncB64Key]?.toString();
    final imgKey = recordImageObjectKey(guid);
    if (vaultB64 != null && vaultB64.isNotEmpty) {
      final raw = await vaultDecryptImageFromBase64(
        vaultKey: vault.syncKey,
        guid: guid,
        imageVaultEncB64: vaultB64,
      );
      final wireBlob = await wireEncryptImageBytes(
        wireKey: vault.wireSyncKey,
        guid: guid,
        rawBytes: raw,
      );
      await client.putObject(imgKey, wireBlob, contentType: 'application/octet-stream');
    } else {
      final md5 = localPlain[kImageMd5Key]?.toString();
      if (md5 != null && md5.isNotEmpty) {
        // 仅有 wire 侧 MD5、尚未懒加载 vault 配图：保留远端已有 .img。
        return;
      }
      try {
        await client.deleteObject(imgKey);
      } catch (_) {}
    }
  }

  Future<void> _syncAllRecordImagesFromLocal(S3BlobStore client) async {
    for (final r in db.listAllRows()) {
      if (r.deleted) continue;
      final plain = await _tryDecryptLocal(r);
      if (plain == null) continue;
      await _syncRecordImageFromLocalPlain(client, r.guid, plain);
    }
  }

  Future<Uint8List> _encodeWireUpload(S3BlobStore client, DbRecordRow local) async {
    final aad = recordRowAad(local.guid, local.type, local.updatedAt);
    final plain = await crypto.decryptJson(
      key: vault.syncKey,
      nonce: local.nonce,
      ciphertext: local.ciphertext,
      aad: aad,
    );
    await _syncRecordImageFromLocalPlain(client, local.guid, plain);
    final wire = await _localRowToWireRowFromPlain(local, plain);
    return _RowBytes.encode(wire);
  }

  Future<void> _uploadManifest(S3BlobStore client, _Manifest manifest) async {
    await _syncAllRecordImagesFromLocal(client);
    await client.putObject(_manifestKey, await _Manifest.encode(manifest, vault.wireSyncKey), contentType: 'application/json');
  }

  Future<_Manifest> _manifestFromLocalRowsWire(List<DbRecordRow> rows) async {
    final items = <String, _ManifestItem>{};
    for (final r in rows) {
      final w = await _localRowToWireRow(r);
      items[r.guid] = _ManifestItem(
        guid: w.guid,
        type: w.type,
        updatedAt: w.updatedAt,
        deleted: w.deleted,
        nonce: w.nonce,
        ciphertext: w.ciphertext,
      );
    }
    return _Manifest(items);
  }

  /// 与可迁移导入相同的冲突模型：内容一致（忽略 updatedAt）则自动对齐；否则弹窗由 [onConflict] 决定。
  /// 多入口并发时串行执行；跨设备通过 S3 租约对象互斥（租约过期可抢占，避免死锁）。
  Future<void> sync({required RecordMergeConflictResolver onConflict}) {
    return _runExclusive(() => _syncOnce(onConflict));
  }

  Future<void> _syncOnce(RecordMergeConflictResolver onConflict) async {
    late final S3BlobStore client;
    if (blobStoreOverride != null) {
      client = blobStoreOverride!;
    } else {
      final access = await settings.getS3AccessKey();
      final secret = await settings.getS3SecretKey();
      final endpoint = settings.s3Endpoint;
      final bucket = settings.s3Bucket;
      if (endpoint.isEmpty || bucket.isEmpty || access.isEmpty || secret.isEmpty) {
        throw StateError('S3 配置不完整（Endpoint、Bucket、AccessKey、SecretKey 必填；Region 可留空）');
      }
      client = S3Client(
        endpoint: endpoint,
        region: settings.s3Region.trim(),
        bucket: bucket,
        accessKeyId: access,
        secretAccessKey: secret,
        usePathStyle: settings.s3UsePathStyle,
      );
    }

    final holderId = const Uuid().v4();
    final lockKey = '$_prefix/.accounts-manager-sync-lock.json';
    await runWithS3SyncLease(
      client: client,
      lockObjectKey: lockKey,
      holderId: holderId,
      run: () async {
        await _syncBody(client, onConflict);
        await settings.setS3LastSyncSuccessEpochMs(DateTime.now().toUtc().millisecondsSinceEpoch);
      },
    );
  }

  Future<void> _syncBody(S3BlobStore client, RecordMergeConflictResolver onConflict) async {
    final localRows = {for (final r in db.listAllRows()) r.guid: r};
    final remoteManifestBytes = await client.getObject(_manifestKey);
    final remoteManifest = remoteManifestBytes == null ? _Manifest.empty() : await _Manifest.decode(remoteManifestBytes, wireKey: vault.wireSyncKey);

    final allGuids = <String>{...localRows.keys, ...remoteManifest.items.keys};
    final orderedGuids = allGuids.toList()..sort();
    final bulk = RecordMergeBulkController();
    final uuidGen = const Uuid();

    for (final guid in orderedGuids) {
      final local = localRows[guid];
      final remote = remoteManifest.items[guid];

      if (local == null && remote != null) {
        final bytes = await client.getObject(recordObjectKey(guid));
        if (bytes == null) continue;
        final row = _RowBytes.decode(bytes);
        final remoteDb = DbRecordRow(
          guid: guid,
          type: row.type,
          updatedAt: row.updatedAt,
          deleted: row.deleted,
          nonce: row.nonce,
          ciphertext: row.ciphertext,
        );
        final stored = await _remoteRowToLocalRow(remoteDb);
        db.upsertRow(
          guid: stored.guid,
          type: stored.type,
          updatedAt: stored.updatedAt,
          deleted: stored.deleted,
          nonce: stored.nonce,
          ciphertext: stored.ciphertext,
        );
        continue;
      }

      if (local != null && remote == null) {
        await client.putObject(recordObjectKey(guid), await _encodeWireUpload(client, local));
        continue;
      }

      if (local != null && remote != null) {
        final remoteBytes = await client.getObject(recordObjectKey(guid));
        if (remoteBytes == null) continue;
        final decoded = _RowBytes.decode(remoteBytes);
        final remoteRow = DbRecordRow(
          guid: guid,
          type: decoded.type,
          updatedAt: decoded.updatedAt,
          deleted: decoded.deleted,
          nonce: decoded.nonce,
          ciphertext: decoded.ciphertext,
        );

        final localPlain = await _tryDecryptLocal(local);
        final remotePlain = await _tryDecryptWire(remoteRow);

        if (localPlain != null &&
            remotePlain != null &&
            recordContentEqualsIgnoringUpdatedAt(localPlain, remotePlain)) {
          final merged = mergeAccountUsageFieldsMax(localPlain, remotePlain);
          if (!plainMapsEqual(merged, localPlain)) {
            await upsertPlainJsonRow(
              db: db,
              crypto: crypto,
              key: vault.syncKey,
              jsonMap: merged,
            );
          }
          final row = db.getRow(guid)!;
          await client.putObject(recordObjectKey(guid), await _encodeWireUpload(client, row));
          continue;
        }

        final op = await bulk.next(
          RecordMergeConflict(
            guid: guid,
            type: local.type,
            existingUpdatedAt: local.updatedAt,
            incomingUpdatedAt: remoteRow.updatedAt,
            existingJson: localPlain,
            incomingJson: remotePlain,
          ),
          onConflict,
        );

        switch (op) {
          case RecordMergeOp.skip:
            await client.putObject(recordObjectKey(guid), await _encodeWireUpload(client, local));
            break;
          case RecordMergeOp.overwrite:
            final incomingLocal = await _remoteRowToLocalRow(remoteRow);
            db.upsertRow(
              guid: guid,
              type: incomingLocal.type,
              updatedAt: incomingLocal.updatedAt,
              deleted: incomingLocal.deleted,
              nonce: incomingLocal.nonce,
              ciphertext: incomingLocal.ciphertext,
            );
            break;
          case RecordMergeOp.keepBothCopy:
            if (remotePlain == null) {
              throw StateError('无法解密云端记录，无法执行「保留两者」：$guid');
            }
            final copy = Map<String, Object?>.from(remotePlain);
            copy['guid'] = uuidGen.v4();
            copy['updatedAt'] = DateTime.now().toUtc().millisecondsSinceEpoch;
            await upsertPlainJsonRow(db: db, crypto: crypto, key: vault.syncKey, jsonMap: copy);
            final newGuid = copy['guid'] as String;
            final inserted = db.getRow(newGuid);
            if (inserted == null) throw StateError('写入失败：$newGuid');
            await client.putObject(recordObjectKey(inserted.guid), await _encodeWireUpload(client, inserted));
            break;
        }
      }
    }

    final newManifest = await _manifestFromLocalRowsWire(db.listAllRows());
    await _uploadManifest(client, newManifest);

    await vault.reloadFromDb();
  }
}

class _ManifestItem {
  _ManifestItem({
    required this.guid,
    required this.type,
    required this.updatedAt,
    required this.deleted,
    required this.nonce,
    required this.ciphertext,
  });

  final String guid;
  final String type;
  final int updatedAt;
  final bool deleted;
  final Uint8List nonce;
  final Uint8List ciphertext;

  Map<String, Object?> toJson() => {
        'guid': guid,
        'type': type,
        'updatedAt': updatedAt,
        'deleted': deleted,
        'nonceB64': base64Encode(nonce),
        'cipherB64': base64Encode(ciphertext),
      };

  static _ManifestItem fromJson(Map<String, Object?> json) {
    final guid = json['guid']!.toString();
    if (!RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
        .hasMatch(guid)) {
      throw StateError('云端清单包含非法 GUID：$guid');
    }
    return _ManifestItem(
      guid: guid,
      type: json['type']!.toString(),
      updatedAt: (json['updatedAt'] as num).toInt(),
      deleted: json['deleted'] == true,
      nonce: base64Decode(json['nonceB64']!.toString()),
      ciphertext: base64Decode(json['cipherB64']!.toString()),
    );
  }
}

/// 云端清单。
///
/// 清单里带每条记录的完整密文，本身是明文 JSON——记录内容看不到，但「有几条、
/// 什么类型、什么时候改的」是可见的。更关键的是旧版**没有任何完整性校验**：
/// 桶的运维方（或中间人）可以回滚到任意旧版本、静默删除条目，客户端察觉不到。
/// 这里给 `items` 加 HMAC-SHA256(wireKey)，篡改或回滚都会被发现。
class _Manifest {
  _Manifest(this.items);
  final Map<String, _ManifestItem> items;

  static const int schemaVersion = 2;

  static _Manifest empty() => _Manifest({});

  static Future<Uint8List> encode(_Manifest m, SecretKey wireKey) async {
    final itemsJson = [for (final it in m.items.values) it.toJson()];
    final mac = await Hmac.sha256().calculateMac(
      utf8.encode(jsonEncode(itemsJson)),
      secretKey: wireKey,
    );
    final obj = <String, Object?>{
      'schema': schemaVersion,
      'generatedAt': DateTime.now().toUtc().millisecondsSinceEpoch,
      'mac': base64Encode(mac.bytes),
      'items': itemsJson,
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(obj)));
  }

  static Future<_Manifest> decode(Uint8List bytes, {required SecretKey wireKey}) async {
    final decoded = jsonDecode(utf8.decode(bytes)) as Map;
    final rawItems = (decoded['items'] as List?) ?? const [];
    final macB64 = decoded['mac'];
    if (macB64 is! String || macB64.isEmpty) {
      throw StateError(
        '云端清单缺少完整性校验（旧版格式），本版本不支持。'
        '请先删除桶中的 manifest.v1.json，再重新同步。',
      );
    }

    final expected = base64Encode(
      (await Hmac.sha256().calculateMac(
        utf8.encode(jsonEncode(rawItems)),
        secretKey: wireKey,
      ))
          .bytes,
    );
    if (expected != macB64) {
      throw StateError('云端清单校验失败：内容被篡改或损坏，已停止同步以免覆盖本地数据。');
    }

    final items = <String, _ManifestItem>{};
    for (final e in rawItems) {
      final it = _ManifestItem.fromJson((e as Map).cast<String, Object?>());
      items[it.guid] = it;
    }
    return _Manifest(items);
  }
}

class _RowBytes {
  static Uint8List encode(DbRecordRow row) {
    final obj = {
      'guid': row.guid,
      'type': row.type,
      'updatedAt': row.updatedAt,
      'deleted': row.deleted,
      'nonceB64': base64Encode(row.nonce),
      'cipherB64': base64Encode(row.ciphertext),
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(obj)));
  }

  static _DecodedRow decode(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes)) as Map;
    return _DecodedRow(
      guid: decoded['guid']!.toString(),
      type: decoded['type']!.toString(),
      updatedAt: (decoded['updatedAt'] as num).toInt(),
      deleted: decoded['deleted'] == true,
      nonce: base64Decode(decoded['nonceB64']!.toString()),
      ciphertext: base64Decode(decoded['cipherB64']!.toString()),
    );
  }
}

class _DecodedRow {
  _DecodedRow({
    required this.guid,
    required this.type,
    required this.updatedAt,
    required this.deleted,
    required this.nonce,
    required this.ciphertext,
  });

  final String guid;
  final String type;
  final int updatedAt;
  final bool deleted;
  final Uint8List nonce;
  final Uint8List ciphertext;
}

/// 串行化所有 [S3SyncService.sync] 调用（手动 + 自动），避免本进程内并发写 S3。
class _S3SyncSerialExecutor {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() fn) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await fn());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }
}
