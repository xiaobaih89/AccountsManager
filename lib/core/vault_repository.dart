import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:uuid/uuid.dart';

import 'crypto_service.dart';
import 'db_service.dart';
import 'record_image_codec.dart';
import 'record_row_aad.dart';
import 'records.dart';
import 'vault_keys.dart';

/// 已解锁保险库：持有密钥与内存中的明文列表。
///
/// 密钥来自 [VaultKeys]（由主密码一次派生），本类不参与派生；
/// 本地行用 [VaultKeys.vaultKey] 加密，云端对象与可迁移库用 [VaultKeys.wireKey]。
class VaultRepository {
  VaultRepository({required this.db, required VaultKeys keys}) : _keys = keys;

  final DbService db;
  final CryptoService crypto = const CryptoService();

  VaultKeys? _keys;

  final _uuid = const Uuid();

  bool get isUnlocked => _keys != null;

  VaultKeys _requireKeys() {
    final k = _keys;
    if (k == null) throw StateError('Vault is locked');
    return k;
  }

  /// 当前用户标识（16 位十六进制）。
  String get uid => _requireKeys().uid;

  /// 本次会话的完整密钥材料（供可迁移库导入导出复用）。
  VaultKeys get keys => _requireKeys();

  /// 本地库行加密密钥。
  SecretKey get syncKey => _requireKeys().vaultKey;

  /// 云端对象 / 可迁移库加密密钥。
  SecretKey get wireSyncKey => _requireKeys().wireKey;

  List<AccountRecord> accounts = [];
  List<PrivateNote> notes = [];

  /// 用刚派生的密钥解锁（同一实例可先 [lock] 再重新解锁）。
  void unlockWith(VaultKeys keys) => _keys = keys;

  Future<void> lock() async {
    _keys = null;
    accounts = [];
    notes = [];
  }

  Future<void> reloadFromDb() async {
    accounts = [];
    notes = [];
    if (_keys == null) return;
    final key = syncKey;

    for (final row in db.listAllRows()) {
      if (row.deleted) continue;
      final aad = recordRowAad(row.guid, row.type, row.updatedAt);
      try {
        final jsonMap = await crypto.decryptJson(
          key: key,
          nonce: row.nonce,
          ciphertext: row.ciphertext,
          aad: aad,
        );
        final type = (jsonMap['type'] ?? row.type).toString();
        if (type == 'note') {
          notes.add(PrivateNote.fromJson(jsonMap));
        } else {
          accounts.add(AccountRecord.fromJson(jsonMap));
        }
      } catch (_) {
        // Wrong key or corrupted record: ignore (treat as not decryptable).
        continue;
      }
    }
  }

  Future<AccountRecord> createAccount({
    required String title,
    required String username,
    required String password,
    String phone = '',
    String email = '',
    List<String> tags = const [],
    String remark = '',
  }) async {
    final key = syncKey;
    final guid = _uuid.v4();
    final updatedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    final record = AccountRecord(
      guid: guid,
      updatedAt: updatedAt,
      title: title,
      username: username,
      password: password,
      phone: phone,
      email: email,
      tags: tags,
      remark: remark,
      isPinned: false,
      useCount: 0,
      lastUsedAt: null,
    );

    await _saveEncrypted(
      guid: guid,
      type: 'account',
      updatedAt: updatedAt,
      deleted: false,
      jsonMap: record.toJson(),
      key: key,
    );
    accounts.insert(0, record);
    return record;
  }

  Future<void> updateAccount(AccountRecord record) async {
    final key = syncKey;
    final updatedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    final updated = record.copyWith(updatedAt: updatedAt);
    await _saveEncrypted(
      guid: updated.guid,
      type: 'account',
      updatedAt: updatedAt,
      deleted: false,
      jsonMap: updated.toJson(),
      key: key,
    );
    accounts = [
      for (final a in accounts) if (a.guid == updated.guid) updated else a,
    ];
  }

  Future<void> deleteAccount(String guid) async {
    final key = syncKey;
    final updatedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    // Tombstone: keep ciphertext as encrypted empty payload.
    await _saveEncrypted(
      guid: guid,
      type: 'account',
      updatedAt: updatedAt,
      deleted: true,
      jsonMap: {'type': 'account', 'guid': guid, 'updatedAt': updatedAt, 'deleted': true},
      key: key,
    );
    accounts.removeWhere((a) => a.guid == guid);
  }

  Future<PrivateNote> createNote({
    required String title,
    required String content,
    List<String> tags = const [],
  }) async {
    final key = syncKey;
    final guid = _uuid.v4();
    final updatedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    final note = PrivateNote(
      guid: guid,
      updatedAt: updatedAt,
      title: title,
      content: content,
      tags: tags,
      isPinned: false,
    );
    await _saveEncrypted(
      guid: guid,
      type: 'note',
      updatedAt: updatedAt,
      deleted: false,
      jsonMap: note.toJson(),
      key: key,
    );
    notes.insert(0, note);
    return note;
  }

  Future<void> updateNote(PrivateNote note) async {
    final key = syncKey;
    final updatedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    final updated = note.copyWith(updatedAt: updatedAt);
    await _saveEncrypted(
      guid: updated.guid,
      type: 'note',
      updatedAt: updatedAt,
      deleted: false,
      jsonMap: updated.toJson(),
      key: key,
    );
    notes = [
      for (final n in notes) if (n.guid == updated.guid) updated else n,
    ];
  }

  Future<void> deleteNote(String guid) async {
    final key = syncKey;
    final updatedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    await _saveEncrypted(
      guid: guid,
      type: 'note',
      updatedAt: updatedAt,
      deleted: true,
      jsonMap: {'type': 'note', 'guid': guid, 'updatedAt': updatedAt, 'deleted': true},
      key: key,
    );
    notes.removeWhere((n) => n.guid == guid);
  }

  Future<void> markAccountUsed(AccountRecord record) async {
    final updated = record.copyWith(
      useCount: record.useCount + 1,
      lastUsedAt: DateTime.now().toUtc().millisecondsSinceEpoch,
    );
    await updateAccount(updated);
  }

  Future<void> togglePinnedAccount(AccountRecord record) async {
    await updateAccount(record.copyWith(isPinned: !record.isPinned));
  }

  Future<void> togglePinnedNote(PrivateNote note) async {
    final key = syncKey;
    final updatedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    final updated = note.copyWith(updatedAt: updatedAt, isPinned: !note.isPinned);
    await _saveEncrypted(
      guid: updated.guid,
      type: 'note',
      updatedAt: updatedAt,
      deleted: false,
      jsonMap: updated.toJson(),
      key: key,
    );
    notes = [for (final n in notes) if (n.guid == updated.guid) updated else n];
  }

  /// 设置账号配图（原始字节）；清除请用 [clearAccountImage]。
  Future<AccountRecord> setAccountImageFromBytes(AccountRecord record, Uint8List rawBytes) async {
    final vaultB64 = await vaultEncryptImageToBase64(
      vaultKey: syncKey,
      guid: record.guid,
      rawBytes: rawBytes,
    );
    final wireBlob = await wireEncryptImageBytes(
      wireKey: wireSyncKey,
      guid: record.guid,
      rawBytes: rawBytes,
    );
    final updated = record.copyWith(
      imageVaultEncB64: vaultB64,
      imageMd5: md5HexOfBytes(wireBlob),
    );
    await updateAccount(updated);
    return accounts.firstWhere((a) => a.guid == record.guid);
  }

  Future<AccountRecord> clearAccountImage(AccountRecord record) async {
    final updated = record.copyWith(imageMd5: null, imageVaultEncB64: null);
    await updateAccount(updated);
    return accounts.firstWhere((a) => a.guid == record.guid);
  }

  Future<PrivateNote> setNoteImageFromBytes(PrivateNote note, Uint8List rawBytes) async {
    final vaultB64 = await vaultEncryptImageToBase64(
      vaultKey: syncKey,
      guid: note.guid,
      rawBytes: rawBytes,
    );
    final wireBlob = await wireEncryptImageBytes(
      wireKey: wireSyncKey,
      guid: note.guid,
      rawBytes: rawBytes,
    );
    final updated = note.copyWith(
      imageVaultEncB64: vaultB64,
      imageMd5: md5HexOfBytes(wireBlob),
    );
    await updateNote(updated);
    return notes.firstWhere((n) => n.guid == note.guid);
  }

  Future<PrivateNote> clearNoteImage(PrivateNote note) async {
    final updated = note.copyWith(imageMd5: null, imageVaultEncB64: null);
    await updateNote(updated);
    return notes.firstWhere((n) => n.guid == note.guid);
  }

  Future<Uint8List?> decryptAccountImageBytes(AccountRecord a) async {
    final b64 = a.imageVaultEncB64;
    if (b64 == null || b64.isEmpty) return null;
    return vaultDecryptImageFromBase64(
      vaultKey: syncKey,
      guid: a.guid,
      imageVaultEncB64: b64,
    );
  }

  Future<Uint8List?> decryptNoteImageBytes(PrivateNote n) async {
    final b64 = n.imageVaultEncB64;
    if (b64 == null || b64.isEmpty) return null;
    return vaultDecryptImageFromBase64(
      vaultKey: syncKey,
      guid: n.guid,
      imageVaultEncB64: b64,
    );
  }

  Future<void> _saveEncrypted({
    required String guid,
    required String type,
    required int updatedAt,
    required bool deleted,
    required Map<String, Object?> jsonMap,
    required SecretKey key,
  }) async {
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
}
