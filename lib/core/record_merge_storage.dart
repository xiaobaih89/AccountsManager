import 'package:cryptography/cryptography.dart';

import 'crypto_service.dart';
import 'db_service.dart';
import 'record_row_aad.dart';

/// 将明文 JSON 加密后写入 [db]（与可迁移导入、云同步「保留两者」共用）。
Future<void> upsertPlainJsonRow({
  required DbService db,
  required CryptoService crypto,
  required SecretKey key,
  required Map<String, Object?> jsonMap,
}) async {
  final guid = jsonMap['guid']!.toString();
  final type = (jsonMap['type'] ?? 'account').toString();
  final updatedAt = (jsonMap['updatedAt'] as num).toInt();
  final deleted = jsonMap['deleted'] == true;
  final aad = recordRowAad(guid, type, updatedAt);
  final blob = await crypto.encryptJson(
    key: key,
    jsonMap: jsonMap,
    nonce: crypto.newNonce(),
    aad: aad,
  );
  db.upsertRow(
    guid: guid,
    type: type,
    updatedAt: updatedAt,
    deleted: deleted,
    nonce: blob.nonce,
    ciphertext: blob.ciphertext,
  );
}
