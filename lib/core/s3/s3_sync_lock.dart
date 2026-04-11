import 'dart:convert';
import 'dart:typed_data';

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

Future<void> _acquireLease(
  S3BlobStore client,
  String lockObjectKey,
  String holderId,
  int leaseMs,
) async {
  final now = DateTime.now().toUtc().millisecondsSinceEpoch;
  final existing = await client.getObject(lockObjectKey);
  final parsed = _LeaseBody.tryParse(existing);
  if (parsed != null && parsed.untilMs > now && parsed.holder != holderId) {
    throw S3SyncLeaseHeldException(
      '其它客户端正在同步（锁至 ${DateTime.fromMillisecondsSinceEpoch(parsed.untilMs, isUtc: true).toIso8601String()} UTC），请稍后重试。',
    );
  }
  final payload = utf8.encode(jsonEncode({'holder': holderId, 'until': now + leaseMs}));
  await client.putObject(
    lockObjectKey,
    Uint8List.fromList(payload),
    contentType: 'application/json',
  );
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
