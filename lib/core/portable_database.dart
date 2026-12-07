import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import 'crypto_service.dart';
import 'db_service.dart';
import 'record_merge_conflict.dart';
import 'record_merge_storage.dart';
import 'record_row_aad.dart';
import 'vault_keys.dart';

enum _ImportOp { skip, insert, overwrite, keepBothCopy }

/// 可迁移导出库。
///
/// 导出文件用 [VaultKeys.wireKey] 加密（与云端同一把密钥），因此跨设备恢复只需
/// 同一个主密码——主密码派生出的 uid 相同，本地库路径也相同。
/// 本机库侧一律使用 [VaultKeys.vaultKey]，两侧密钥不同，互不替代。
abstract final class PortableDatabase {
  static const CryptoService _crypto = CryptoService();

  static Future<void> exportToPath({
    required DbService mainDb,
    required VaultKeys keys,
    required String destinationPath,
  }) async {
    if (!await _keyDecryptsAnyRow(mainDb, keys.vaultKey)) {
      throw StateError('主密码不正确或无法解密当前库');
    }

    final tmpDir = await getTemporaryDirectory();
    final tmpPath = p.join(
      tmpDir.path,
      'accounts_manager_portable_${DateTime.now().millisecondsSinceEpoch}.db',
    );
    final out = sqlite3.open(tmpPath);
    try {
      _createRecordsSchema(out);

      for (final row in mainDb.listAllRows()) {
        final aad = recordRowAad(row.guid, row.type, row.updatedAt);
        late final Map<String, Object?> jsonMap;
        try {
          jsonMap = await _crypto.decryptJson(
            key: keys.vaultKey,
            nonce: row.nonce,
            ciphertext: row.ciphertext,
            aad: aad,
          );
        } catch (_) {
          continue;
        }
        final blob = await _crypto.encryptJson(
          key: keys.wireKey,
          jsonMap: jsonMap,
          nonce: _crypto.newNonce(),
          aad: aad,
        );
        out.execute(
          '''
INSERT INTO records (guid, type, updated_at, deleted, nonce, ciphertext)
VALUES (?, ?, ?, ?, ?, ?)
ON CONFLICT(guid) DO UPDATE SET
  type=excluded.type,
  updated_at=excluded.updated_at,
  deleted=excluded.deleted,
  nonce=excluded.nonce,
  ciphertext=excluded.ciphertext;
''',
          [row.guid, row.type, row.updatedAt, row.deleted ? 1 : 0, blob.nonce, blob.ciphertext],
        );
      }
    } finally {
      out.dispose();
    }

    await File(tmpPath).copy(destinationPath);
    try {
      await File(tmpPath).delete();
    } catch (_) {/* ignore */}
  }

  /// 用 [keys] 解密导入文件，再按 GUID 合并写入当前库（相同内容跳过；冲突走 [onConflict]）。
  static Future<void> importFromPath({
    required DbService mainDb,
    required VaultKeys keys,
    required String sourcePath,
    required RecordMergeConflictResolver onConflict,
  }) async {
    final src = File(sourcePath);
    if (!await src.exists()) {
      throw StateError('文件不存在');
    }

    final importDb = sqlite3.open(sourcePath, mode: OpenMode.readOnly);
    try {
      final rs = importDb.select(
        'SELECT guid, type, updated_at, deleted, nonce, ciphertext FROM records ORDER BY updated_at DESC;',
      );
      if (rs.isEmpty) {
        throw StateError('导入文件中没有记录');
      }

      final importDecrypted = <String, Map<String, Object?>>{};
      for (final row in rs) {
        final r = _rowFromSql(row);
        final aad = recordRowAad(r.guid, r.type, r.updatedAt);
        try {
          importDecrypted[r.guid] = await _crypto.decryptJson(
            key: keys.wireKey,
            nonce: r.nonce,
            ciphertext: r.ciphertext,
            aad: aad,
          );
        } catch (_) {}
      }
      if (importDecrypted.isEmpty) {
        throw StateError('主密码不正确或文件不是本应用生成的可迁移库');
      }

      final localPlain = <String, Map<String, Object?>>{};
      for (final row in mainDb.listAllRows()) {
        final aad = recordRowAad(row.guid, row.type, row.updatedAt);
        try {
          localPlain[row.guid] = await _crypto.decryptJson(
            key: keys.vaultKey,
            nonce: row.nonce,
            ciphertext: row.ciphertext,
            aad: aad,
          );
        } catch (_) {}
      }

      final orderedGuids = importDecrypted.keys.toList()..sort();
      final decisions = <String, _ImportOp>{};
      final bulk = RecordMergeBulkController();

      for (final guid in orderedGuids) {
        final importJson = importDecrypted[guid]!;
        final hasLocal = mainDb.getRow(guid) != null;
        final localJson = localPlain[guid];

        if (!hasLocal) {
          decisions[guid] = _ImportOp.insert;
          continue;
        }
        if (localJson != null && recordContentEqualsIgnoringUpdatedAt(localJson, importJson)) {
          decisions[guid] = _ImportOp.skip;
          continue;
        }

        final rowMeta = mainDb.getRow(guid)!;
        final type = (importJson['type'] ?? rowMeta.type).toString();
        final existingUpdatedAt =
            (localJson?['updatedAt'] as num?)?.toInt() ?? rowMeta.updatedAt;
        final incomingUpdatedAt = (importJson['updatedAt'] as num?)?.toInt() ?? 0;

        final op = await bulk.next(
          RecordMergeConflict(
            guid: guid,
            type: type,
            existingUpdatedAt: existingUpdatedAt,
            incomingUpdatedAt: incomingUpdatedAt,
            existingJson: localJson,
            incomingJson: importJson,
          ),
          onConflict,
        );

        switch (op) {
          case RecordMergeOp.skip:
            decisions[guid] = _ImportOp.skip;
            break;
          case RecordMergeOp.overwrite:
            decisions[guid] = _ImportOp.overwrite;
            break;
          case RecordMergeOp.keepBothCopy:
            decisions[guid] = _ImportOp.keepBothCopy;
            break;
        }
      }

      final local = mainDb.db;
      final dbPath = await mainDb.databaseFilePath;
      final bakPath = '$dbPath.preimport.${DateTime.now().millisecondsSinceEpoch}';
      try {
        await File(dbPath).copy(bakPath);
      } catch (_) {/* 占用中则跳过备份 */}

      local.execute('BEGIN IMMEDIATE');
      try {
        final uuidGen = const Uuid();
        for (final guid in orderedGuids) {
          final op = decisions[guid]!;
          final rawImport = Map<String, Object?>.from(importDecrypted[guid]!);
          switch (op) {
            case _ImportOp.skip:
              break;
            case _ImportOp.insert:
            case _ImportOp.overwrite:
              await upsertPlainJsonRow(
                db: mainDb,
                crypto: _crypto,
                key: keys.vaultKey,
                jsonMap: rawImport,
              );
              break;
            case _ImportOp.keepBothCopy:
              final copy = Map<String, Object?>.from(rawImport);
              copy['guid'] = uuidGen.v4();
              copy['updatedAt'] = DateTime.now().toUtc().millisecondsSinceEpoch;
              await upsertPlainJsonRow(
                db: mainDb,
                crypto: _crypto,
                key: keys.vaultKey,
                jsonMap: copy,
              );
              break;
          }
        }
        local.execute('COMMIT');
      } catch (e) {
        try {
          local.execute('ROLLBACK');
        } catch (_) {/* ignore */}
        rethrow;
      }
    } finally {
      importDb.dispose();
    }
  }

  static void _createRecordsSchema(Database db) {
    db.execute('''
CREATE TABLE IF NOT EXISTS records (
  guid TEXT PRIMARY KEY,
  type TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  deleted INTEGER NOT NULL DEFAULT 0,
  nonce BLOB NOT NULL,
  ciphertext BLOB NOT NULL
);
''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_records_type ON records(type);');
    db.execute('CREATE INDEX IF NOT EXISTS idx_records_updated_at ON records(updated_at);');
  }

  static DbRecordRow _rowFromSql(Row row) {
    return DbRecordRow(
      guid: row['guid'] as String,
      type: row['type'] as String,
      updatedAt: row['updated_at'] as int,
      deleted: (row['deleted'] as int) != 0,
      nonce: row['nonce'] as Uint8List,
      ciphertext: row['ciphertext'] as Uint8List,
    );
  }

  static Future<bool> _keyDecryptsAnyRow(DbService mainDb, SecretKey key) async {
    final rows = mainDb.listAllRows();
    if (rows.isEmpty) return true;
    for (final row in rows) {
      final aad = recordRowAad(row.guid, row.type, row.updatedAt);
      try {
        await _crypto.decryptJson(
          key: key,
          nonce: row.nonce,
          ciphertext: row.ciphertext,
          aad: aad,
        );
        return true;
      } catch (_) {}
    }
    return false;
  }
}
