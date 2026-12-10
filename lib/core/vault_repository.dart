import 'dart:math' as math;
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

  /// 账号文件夹，按 [AccountFolder.sortIndex] 升序。
  List<AccountFolder> folders = [];

  /// 笔记文件夹，与账号文件夹**各自独立**（两套互不影响）。
  List<AccountFolder> noteFolders = [];

  /// 上次 [reloadFromDb] 中解密失败的记录条数。
  ///
  /// 这类记录**不会**被删掉，只是暂时读不出来（密钥不匹配或数据损坏）。
  /// 以前是静默跳过，用户只看到"数据没了"却没有任何线索，所以在界面上提示一句。
  int undecryptableRows = 0;

  /// 文件夹清单存成**单条**记录：改名、排序都是一次原子覆盖，不必逐条更新，
  /// 也不会把一次拖拽拆成 N 条待同步记录。
  static const String kFolderListGuid = 'f0000000-0000-4000-8000-000000000001';
  static const String kFolderListType = 'folders';

  /// 笔记文件夹清单：同样的单条记录结构，只是另一条 guid。
  static const String kNoteFolderListGuid = 'f0000000-0000-4000-8000-000000000002';
  static const String kNoteFolderListType = 'note_folders';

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
    folders = [];
    noteFolders = [];
    undecryptableRows = 0;
    if (_keys == null) return;
    final key = syncKey;

    List<AccountFolder> parseFolders(Object? raw) => [
          for (final e in (raw as List?) ?? const [])
            AccountFolder.fromJson((e as Map).cast<String, Object?>()),
        ]..sort((a, b) => a.sortIndex.compareTo(b.sortIndex));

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
        } else if (type == kNoteFolderListType) {
          noteFolders = parseFolders(jsonMap['folders']);
        } else if (type == kFolderListType) {
          folders = parseFolders(jsonMap['folders']);
        } else {
          accounts.add(AccountRecord.fromJson(jsonMap));
        }
      } catch (_) {
        // 密钥不匹配或数据损坏：这条读不出来，但**保留**在库里，只计数。
        undecryptableRows++;
        continue;
      }
    }
  }

  Future<AccountRecord> createAccount({
    required String title,
    required String username,
    required String password,
    String url = '',
    String phone = '',
    String email = '',
    List<String> tags = const [],
    String remark = '',
    String? folderId,
  }) async {
    final key = syncKey;
    final guid = _uuid.v4();
    final updatedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    final record = AccountRecord(
      guid: guid,
      updatedAt: updatedAt,
      title: title,
      url: url,
      username: username,
      password: password,
      phone: phone,
      email: email,
      tags: tags,
      remark: remark,
      isPinned: false,
      useCount: 0,
      lastUsedAt: null,
      folderId: folderId,
      sortIndex: _nextSortIndexIn(folderId),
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

  // ── 文件夹 ──────────────────────────────────────────────────────
  //
  // 全部向后兼容：旧库没有文件夹记录时 [folders] 为空，所有账号 folderId 为
  // null、sortIndex 为 0，界面表现与升级前完全一致。

  /// 该文件夹里下一个可用的排序位（账号）。
  ///
  /// 规则：文件夹内若从未手动排过序（全部为 0），新记录也给 0，继续走旧的
  /// 自动排序；一旦有人拖拽过（存在 >0），新记录排到末尾。
  int _nextSortIndexIn(String? folderId) {
    final list = accounts.where((a) => a.folderId == folderId);
    if (list.isEmpty) return 0;
    final maxIdx = list.map((a) => a.sortIndex).reduce(math.max);
    return maxIdx == 0 ? 0 : maxIdx + 1;
  }

  int _nextNoteSortIndexIn(String? folderId) {
    final list = notes.where((n) => n.folderId == folderId);
    if (list.isEmpty) return 0;
    final maxIdx = list.map((n) => n.sortIndex).reduce(math.max);
    return maxIdx == 0 ? 0 : maxIdx + 1;
  }

  // ── 文件夹：账号与笔记各一套，实现共用 ────────────────────────────

  List<AccountFolder> _foldersOf(_FolderScope s) =>
      s == _FolderScope.account ? folders : noteFolders;

  void _setFolders(_FolderScope s, List<AccountFolder> v) {
    if (s == _FolderScope.account) {
      folders = v;
    } else {
      noteFolders = v;
    }
  }

  String _folderGuidOf(_FolderScope s) =>
      s == _FolderScope.account ? kFolderListGuid : kNoteFolderListGuid;

  String _folderTypeOf(_FolderScope s) =>
      s == _FolderScope.account ? kFolderListType : kNoteFolderListType;

  Future<void> _saveFoldersOf(_FolderScope s) async {
    final guid = _folderGuidOf(s);
    final type = _folderTypeOf(s);
    final updatedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    await _saveEncrypted(
      guid: guid,
      type: type,
      updatedAt: updatedAt,
      deleted: false,
      jsonMap: {
        'type': type,
        'guid': guid,
        'updatedAt': updatedAt,
        'folders': [for (final f in _foldersOf(s)) f.toJson()],
      },
      key: syncKey,
    );
  }

  Future<AccountFolder> _createFolderOf(_FolderScope s, String name, int? color) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw StateError('文件夹名不能为空');
    final list = _foldersOf(s);
    final id = _uuid.v4();
    final next = list.isEmpty ? 1 : list.map((f) => f.sortIndex).reduce(math.max) + 1;
    final folder = AccountFolder(id: id, name: trimmed, sortIndex: next, color: color);
    _setFolders(s, [...list, folder]);
    await _saveFoldersOf(s);
    return folder;
  }

  Future<void> _setFolderColorOf(_FolderScope s, String id, int? color) async {
    var changed = false;
    _setFolders(s, [
      for (final f in _foldersOf(s))
        if (f.id == id && f.color != color)
          () {
            changed = true;
            return f.copyWith(color: color, clearColor: color == null);
          }()
        else
          f,
    ]);
    if (!changed) return;
    await _saveFoldersOf(s);
  }

  Future<void> _renameFolderOf(_FolderScope s, String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw StateError('文件夹名不能为空');
    _setFolders(s, [
      for (final f in _foldersOf(s)) f.id == id ? f.copyWith(name: trimmed) : f,
    ]);
    await _saveFoldersOf(s);
  }

  /// 删除文件夹：里面的条目不删除，退回「未分类」并重置顺序。
  Future<void> _deleteFolderOf(_FolderScope s, String id) async {
    _setFolders(s, _foldersOf(s).where((f) => f.id != id).toList());
    await _saveFoldersOf(s);
    if (s == _FolderScope.account) {
      final affected = accounts.where((a) => a.folderId == id).toList();
      for (final a in affected) {
        await updateAccount(a.copyWith(folderId: null, sortIndex: 0));
      }
    } else {
      final affected = notes.where((n) => n.folderId == id).toList();
      for (final n in affected) {
        await updateNote(n.copyWith(folderId: null, sortIndex: 0));
      }
    }
  }

  Future<void> _applyLayoutOf(
    _FolderScope s, {
    required List<String> folderOrder,
    required Map<String?, List<String>> byFolder,
  }) async {
    var changedFolders = false;
    final list = _foldersOf(s);
    final reordered = <AccountFolder>[];
    for (var i = 0; i < folderOrder.length; i++) {
      final f = list.where((x) => x.id == folderOrder[i]).firstOrNull;
      if (f == null) continue;
      final want = i + 1;
      if (f.sortIndex != want) changedFolders = true;
      reordered.add(f.copyWith(sortIndex: want));
    }
    // folderOrder 里没列到的（理论上不会发生）保持原样追加在末尾。
    for (final f in list) {
      if (!reordered.any((x) => x.id == f.id)) reordered.add(f);
    }
    if (changedFolders) {
      _setFolders(s, reordered);
      await _saveFoldersOf(s);
    }

    for (final entry in byFolder.entries) {
      final folderId = entry.key;
      final guids = entry.value;
      for (var i = 0; i < guids.length; i++) {
        final want = i + 1;
        if (s == _FolderScope.account) {
          final rec = accounts.where((a) => a.guid == guids[i]).firstOrNull;
          if (rec == null) continue;
          if (rec.folderId == folderId && rec.sortIndex == want) continue;
          await updateAccount(rec.copyWith(folderId: folderId, sortIndex: want));
        } else {
          final rec = notes.where((n) => n.guid == guids[i]).firstOrNull;
          if (rec == null) continue;
          if (rec.folderId == folderId && rec.sortIndex == want) continue;
          await updateNote(rec.copyWith(folderId: folderId, sortIndex: want));
        }
      }
    }
  }

  // 账号侧

  Future<AccountFolder> createFolder(String name, {int? color}) =>
      _createFolderOf(_FolderScope.account, name, color);

  /// 设置文件夹颜色。[color] 为 null 表示恢复默认（无强调色）。
  Future<void> setFolderColor(String id, int? color) =>
      _setFolderColorOf(_FolderScope.account, id, color);

  Future<void> renameFolder(String id, String name) =>
      _renameFolderOf(_FolderScope.account, id, name);

  Future<void> deleteFolder(String id) => _deleteFolderOf(_FolderScope.account, id);

  /// 把账号追加到某个文件夹末尾（folderId 为 null 表示移到「未分类」）。
  Future<void> moveAccountToFolder(String guid, String? folderId) async {
    final rec = accounts.where((a) => a.guid == guid).firstOrNull;
    if (rec == null) return;
    if (rec.folderId == folderId) return;
    await updateAccount(rec.copyWith(
      folderId: folderId,
      sortIndex: _nextSortIndexIn(folderId),
    ));
  }

  /// 应用一次拖拽结果（账号）。
  ///
  /// [folderOrder] 是文件夹自上而下的 id 顺序；
  /// [accountsByFolder] 的键是 folderId（null = 未分类），值是该组内账号的 guid 顺序。
  /// 只写真正变化的记录，避免一次拖拽产生大量无意义的 updatedAt 变更。
  Future<void> applyLayout({
    required List<String> folderOrder,
    required Map<String?, List<String>> accountsByFolder,
  }) =>
      _applyLayoutOf(
        _FolderScope.account,
        folderOrder: folderOrder,
        byFolder: accountsByFolder,
      );

  // 笔记侧（与账号完全独立的一套）

  Future<AccountFolder> createNoteFolder(String name, {int? color}) =>
      _createFolderOf(_FolderScope.note, name, color);

  Future<void> setNoteFolderColor(String id, int? color) =>
      _setFolderColorOf(_FolderScope.note, id, color);

  Future<void> renameNoteFolder(String id, String name) =>
      _renameFolderOf(_FolderScope.note, id, name);

  Future<void> deleteNoteFolder(String id) => _deleteFolderOf(_FolderScope.note, id);

  Future<void> moveNoteToFolder(String guid, String? folderId) async {
    final rec = notes.where((n) => n.guid == guid).firstOrNull;
    if (rec == null) return;
    if (rec.folderId == folderId) return;
    await updateNote(rec.copyWith(
      folderId: folderId,
      sortIndex: _nextNoteSortIndexIn(folderId),
    ));
  }

  Future<void> applyNoteLayout({
    required List<String> folderOrder,
    required Map<String?, List<String>> notesByFolder,
  }) =>
      _applyLayoutOf(
        _FolderScope.note,
        folderOrder: folderOrder,
        byFolder: notesByFolder,
      );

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

/// 文件夹作用域：账号与笔记各一套，互不影响。
enum _FolderScope { account, note }
