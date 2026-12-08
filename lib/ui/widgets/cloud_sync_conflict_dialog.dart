import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';

import '../../core/record_merge_conflict.dart';

const _prettyJson = JsonEncoder.withIndent('  ');

Map<String, Object?> _redactImageVaultForDisplay(Map<String, Object?> m) {
  final o = Map<String, Object?>.from(m);
  if (o.containsKey('imageVaultEncB64') && o['imageVaultEncB64'] != null) {
    o['imageVaultEncB64'] = '（图片数据已省略）';
  }
  return o;
}

String _diffFieldSummary(Map<String, Object?>? local, Map<String, Object?>? remote) {
  if (local == null && remote == null) {
    return '两侧均无法解密或数据为空。';
  }
  if (local == null) {
    return '本地侧无法解密。';
  }
  if (remote == null) {
    return '云端侧无法解密、对象不存在或网络失败。';
  }
  final a = normalizeRecordForCompare(local);
  final b = normalizeRecordForCompare(remote);
  final keys = {...a.keys, ...b.keys};
  final diff = <String>[];
  const eq = DeepCollectionEquality();
  for (final k in keys) {
    if (!eq.equals(a[k], b[k])) {
      diff.add(k);
    }
  }
  diff.sort();
  if (diff.isEmpty) {
    return '忽略「更新时间、最后使用时间、使用次数」后明文一致（若仍提示冲突，多为加密元数据或版本差异）。';
  }
  return '不一致字段（已忽略更新时间、最后使用时间、使用次数）：${diff.join('、')}';
}

/// 返回：local（保留本机改动并上传覆盖云端）| remote（用云端覆盖本机）。
///
/// 只保留这两种结果：其余（暂不处理、保留两者）要么会让冲突悬而未决，
/// 要么需要在小屏上比对两份 JSON 才能决定，实际使用中没人会选。
Future<String?> showCloudSyncConflictDialog(
  BuildContext context,
  RecordMergeConflict conflict,
) {
  final localPretty = conflict.existingJson == null
      ? '（本地无法解密）'
      : _prettyJson.convert(_redactImageVaultForDisplay(conflict.existingJson!));
  final remotePretty = conflict.incomingJson == null
      ? '（云端无法解密或未能拉取）'
      : _prettyJson.convert(_redactImageVaultForDisplay(conflict.incomingJson!));
  final summary = _diffFieldSummary(conflict.existingJson, conflict.incomingJson);

  return showDialog<String>(
    context: context,
    builder: (ctx) {
      final mono = const TextStyle(fontFamily: 'monospace', fontSize: 12);
      return AlertDialog(
        title: const Text('云端与本地不一致'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                SelectableText('GUID：${conflict.guid}', style: Theme.of(ctx).textTheme.bodySmall),
                const SizedBox(height: 4),
                Text('类型：${conflict.type}', style: Theme.of(ctx).textTheme.titleSmall),
                const SizedBox(height: 8),
                Text(summary, style: Theme.of(ctx).textTheme.bodyMedium),
                const SizedBox(height: 6),
                Text(
                  '二选一，另一份不会保留：「保留我的改动」会把本机版本上传覆盖云端，'
                  '「恢复成云端版本」会丢弃本机改动。',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                Text('本地 · updatedAt=${conflict.existingUpdatedAt}', style: Theme.of(ctx).textTheme.labelLarge),
                const SizedBox(height: 4),
                SelectableText(localPretty, style: mono),
                const SizedBox(height: 12),
                Text('云端 · updatedAt=${conflict.incomingUpdatedAt}', style: Theme.of(ctx).textTheme.labelLarge),
                const SizedBox(height: 4),
                SelectableText(remotePretty, style: mono),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'remote'), child: const Text('恢复成云端版本')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'local'), child: const Text('保留我的改动')),
        ],
      );
    },
  );
}
