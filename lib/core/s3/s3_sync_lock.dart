import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 's3_blob_store.dart';

/// 远端已有未过期的租约且持有者不是本机本次会话。
class S3SyncLeaseHeldException implements Exception {
  S3SyncLeaseHeldException(this.message);
  final String message;
  @override
  String toString() => message;
}

class _LeaseBody {
  _LeaseBody(this.holder, this.untilMs);

  final String holder;
  final int untilMs;

  static _LeaseBody? tryParse(Uint8List? bytes) {
    if (bytes == null || bytes.isEmpty) return null;
    try {
      final m = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      final h = m['holder']?.toString();
      final u = m['until'];
      if (h == null || h.isEmpty || u is! num) return null;
      return _LeaseBody(h, u.toInt());
    } catch (_) {
      return null;
    }
  }
}

/// 使用 S3 上的 JSON 小对象作租约：过期后其它端可覆盖；本端在 [finally] 中释放，避免长期占锁。
Future<void> runWithS3SyncLease({
  required S3BlobStore client,
  required String lockObjectKey,
  required String holderId,
  required Future<void> Function() run,
  int leaseMs = 180000,
}) async {
  await _acquireLease(client, lockObjectKey, holderId, leaseMs);
  try {
    await run();
  } finally {
    await _releaseLease(client, lockObjectKey, holderId);
  }
}

/// 抢占租约。
///
/// 旧实现是「GET 判断 → PUT 写入」，两步之间没有原子性，两台设备可以同时判定
/// 「没有有效租约」然后都写进去。现在改为条件写（`If-None-Match: *`）：
/// 只有对象不存在时才写得进去，天然互斥。
///
/// 过期租约的接管仍需「读 → 写 → 回读确认」，属于有界的不精确：并发时最多一方
/// 抢到，另一方在回读时发现持有者不是自己而失败。
Future<void> _acquireLease(
  S3BlobStore client,
  String lockObjectKey,
  String holderId,
  int leaseMs,
) async {
  final now = DateTime.now().toUtc().millisecondsSinceEpoch;
  final payload = Uint8List.fromList(
    utf8.encode(jsonEncode({'holder': holderId, 'until': now + leaseMs})),
  );

  try {
    final acquired = await client.putObjectIfAbsent(
      lockObjectKey,
      payload,
      contentType: 'application/json',
    );
    if (acquired) return;
  } on S3ConditionalWriteUnsupported catch (e) {
    debugPrint('S3 租约：网关不支持条件写，退化为读后写。$e');
    await _acquireLeaseBestEffort(client, lockObjectKey, holderId, now, payload);
    return;
  }

  final parsed = _LeaseBody.tryParse(await client.getObject(lockObjectKey));
  if (parsed != null && parsed.untilMs > now && parsed.holder != holderId) {
    throw S3SyncLeaseHeldException(
      '其它客户端正在同步（锁至 ${DateTime.fromMillisecondsSinceEpoch(parsed.untilMs, isUtc: true).toIso8601String()} UTC），请稍后重试。',
    );
  }

  // 租约已过期（或本来就是我持有）：接管后回读确认，避免两端同时接管。
  await client.putObject(lockObjectKey, payload, contentType: 'application/json');
  final verified = _LeaseBody.tryParse(await client.getObject(lockObjectKey));
  if (verified == null || verified.holder != holderId) {
    throw S3SyncLeaseHeldException('其它客户端同时抢占了同步锁，请稍后重试。');
  }
}

/// 网关不支持条件写时的退化路径：行为与旧实现一致（GET 判断后 PUT）。
Future<void> _acquireLeaseBestEffort(
  S3BlobStore client,
  String lockObjectKey,
  String holderId,
  int now,
  Uint8List payload,
) async {
  final parsed = _LeaseBody.tryParse(await client.getObject(lockObjectKey));
  if (parsed != null && parsed.untilMs > now && parsed.holder != holderId) {
    throw S3SyncLeaseHeldException(
      '其它客户端正在同步（锁至 ${DateTime.fromMillisecondsSinceEpoch(parsed.untilMs, isUtc: true).toIso8601String()} UTC），请稍后重试。',
    );
  }
  await client.putObject(lockObjectKey, payload, contentType: 'application/json');
}

Future<void> _releaseLease(S3BlobStore client, String lockObjectKey, String holderId) async {
  try {
    final bytes = await client.getObject(lockObjectKey);
    final parsed = _LeaseBody.tryParse(bytes);
    if (parsed != null && parsed.holder == holderId) {
      await client.deleteObject(lockObjectKey);
    }
  } catch (_) {
    // 释放失败不向上抛，避免掩盖同步结果；租约会自然过期。
  }
}
