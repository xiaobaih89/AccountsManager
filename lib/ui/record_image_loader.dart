import 'dart:typed_data';

import '../app_state.dart';
import '../core/records.dart';

/// 后台加载详情/编辑区配图：必要时先 [ensureRecordImageLocal]，再解密（不阻塞调用方先展示 UI）。
Future<Uint8List?> loadAccountDetailImage(AppState state, AccountRecord acc) async {
  if (acc.imageMd5 == null || acc.imageMd5!.isEmpty) return null;
  var a = acc;
  final hasVault = a.imageVaultEncB64 != null && a.imageVaultEncB64!.isNotEmpty;
  if (!hasVault && await state.isS3Configured) {
    await state.ensureRecordImageLocal(a.guid);
    final list = state.vault.accounts.where((x) => x.guid == a.guid).toList();
    if (list.isNotEmpty) a = list.first;
  }
  return state.vault.decryptAccountImageBytes(a);
}

Future<Uint8List?> loadNoteDetailImage(AppState state, PrivateNote note) async {
  if (note.imageMd5 == null || note.imageMd5!.isEmpty) return null;
  var n = note;
  final hasVault = n.imageVaultEncB64 != null && n.imageVaultEncB64!.isNotEmpty;
  if (!hasVault && await state.isS3Configured) {
    await state.ensureRecordImageLocal(n.guid);
    final list = state.vault.notes.where((x) => x.guid == n.guid).toList();
    if (list.isNotEmpty) n = list.first;
  }
  return state.vault.decryptNoteImageBytes(n);
}
