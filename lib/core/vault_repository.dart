import 'package:cryptography/cryptography.dart';
import 'package:uuid/uuid.dart';

import 'crypto_service.dart';
import 'db_service.dart';
import 'portable_database.dart';
import 'record_row_aad.dart';
import 'records.dart';

class VaultRepository {
  VaultRepository({
    required this.db,
    required this.crypto,
  });

  final DbService db;
  final CryptoService crypto;

  SecretKey? _key;

  /// 与 [PortableDatabase.exportSalt]（固定盐 `whosyourdaddy`）一致，用于 S3 上对象与可迁移库互通的加解密。
  SecretKey? _wireKey;

  final _uuid = const Uuid();

  bool get isUnlocked => _key != null;

  SecretKey get syncKey => _requireKey();

  /// 云同步 / 与可迁移库相同的 PBKDF2 盐；未解锁时不可用。
  SecretKey get wireSyncKey => _wireKey ?? (throw StateError('未解锁'));

  List<AccountRecord> accounts = [];
  List<PrivateNote> notes = [];

  Future<void> unlockWithPin(String pin) async {
    _key = await crypto.deriveKeyFromPin(pin);
    _wireKey = await CryptoService(salt: PortableDatabase.exportSalt).deriveKeyFromPin(pin);
    await reloadFromDb();
  }

  Future<void> lock() async {
    _key = null;
    _wireKey = null;
    accounts = [];
    notes = [];
  }

  Future<void> changePin(String newPin) async {
    final oldKey = _requireKey();
    final newKey = await crypto.deriveKeyFromPin(newPin);

    // Re-encrypt all decryptable records using new key.
    for (final row in db.listAllRows()) {
      final aad = recordRowAad(row.guid, row.type, row.updatedAt);
      try {
        final jsonMap = await crypto.decryptJson(
          key: oldKey,
          nonce: row.nonce,
          ciphertext: row.ciphertext,
          aad: aad,
        );

        final nonce = crypto.newNonce();
        final newBlob = await crypto.encryptJson(
          key: newKey,
          jsonMap: jsonMap,
          nonce: nonce,
          aad: aad,
        );

        db.upsertRow(
          guid: row.guid,
          type: row.type,
          updatedAt: row.updatedAt,
          deleted: row.deleted,
          nonce: newBlob.nonce,
          ciphertext: newBlob.ciphertext,
        );
      } catch (_) {
        // Skip records not decryptable with old key (wrong pin earlier).
        continue;
      }
    }

    _key = newKey;
    _wireKey = await CryptoService(salt: PortableDatabase.exportSalt).deriveKeyFromPin(newPin);
    await reloadFromDb();
  }

  Future<void> reloadFromDb() async {
    final key = _key;
    accounts = [];
    notes = [];
    if (key == null) return;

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
        // Wrong PIN or corrupted record: ignore (treat as not decryptable).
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
    final key = _requireKey();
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
    final key = _requireKey();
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
    final key = _requireKey();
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
    final key = _requireKey();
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
    final key = _requireKey();
    final updatedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    final updated = PrivateNote(
      guid: note.guid,
      updatedAt: updatedAt,
      title: note.title,
      content: note.content,
      tags: note.tags,
      isPinned: note.isPinned,
    );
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
    final key = _requireKey();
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
    final key = _requireKey();
    final updatedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    final updated = PrivateNote(
      guid: note.guid,
      updatedAt: updatedAt,
      title: note.title,
      content: note.content,
      tags: note.tags,
      isPinned: !note.isPinned,
    );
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

  Future<void> _saveEncrypted({
    required String guid,
    required String type,
    required int updatedAt,
    required bool deleted,
    required Map<String, Object?> jsonMap,
    required SecretKey key,
  }) async {
    final nonce = crypto.newNonce();
    final aad = recordRowAad(guid, type, updatedAt);
    final blob = await crypto.encryptJson(
      key: key,
      jsonMap: jsonMap,
      nonce: nonce,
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

  SecretKey _requireKey() {
    final key = _key;
    if (key == null) throw StateError('Vault is locked');
    return key;
  }

}

