import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/record_merge_conflict.dart';

const _prettyJsonEncoder = JsonEncoder.withIndent('  ');

/// GUID 冲突时对比两侧明文 JSON，并返回用户选择（含三种「全部」策略）。
Future<RecordMergeDecision?> showRecordMergeConflictDialog(
  BuildContext context,
  RecordMergeConflict conflict, {
  required String existingSideLabel,
  required String incomingSideLabel,
}) {
  return showDialog<RecordMergeDecision>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      final existingPretty =
          _prettyJsonEncoder.convert(conflict.existingJson ?? const <String, dynamic>{});
      final incomingPretty =
          _prettyJsonEncoder.convert(conflict.incomingJson ?? const <String, dynamic>{});

      return AlertDialog(
        title: Text('记录冲突 · ${conflict.guid}'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('类型：${conflict.type}', style: Theme.of(dialogContext).textTheme.titleSmall),
                const SizedBox(height: 8),
                Text(
                  '$existingSideLabel updatedAt：${conflict.existingUpdatedAt}  ·  '
                  '$incomingSideLabel updatedAt：${conflict.incomingUpdatedAt}',
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                Text(existingSideLabel, style: Theme.of(dialogContext).textTheme.labelLarge),
                const SizedBox(height: 4),
                SelectableText(
                  conflict.existingJson == null ? '（$existingSideLabel 数据无法解密）' : existingPretty,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
                const SizedBox(height: 12),
                Text(incomingSideLabel, style: Theme.of(dialogContext).textTheme.labelLarge),
                const SizedBox(height: 4),
                SelectableText(
                  conflict.incomingJson == null ? '（$incomingSideLabel 数据无法解密）' : incomingPretty,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
                const SizedBox(height: 16),
                const Text('请选择处理方式：'),
              ],
            ),
          ),
        ),
        actionsAlignment: MainAxisAlignment.start,
        actionsOverflowAlignment: OverflowBarAlignment.start,
        actions: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.start,
            children: [
              OutlinedButton(
                onPressed: () => Navigator.pop(dialogContext, RecordMergeDecision.skip),
                child: Text('跳过（保留$existingSideLabel）'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, RecordMergeDecision.overwrite),
                child: Text('覆盖（使用$incomingSideLabel）'),
              ),
              FilledButton.tonal(
                onPressed: () => Navigator.pop(dialogContext, RecordMergeDecision.keepBoth),
                child: Text('保留两者（$incomingSideLabel 另存新 UUID）'),
              ),
              OutlinedButton(
                onPressed: () => Navigator.pop(dialogContext, RecordMergeDecision.skipAll),
                child: const Text('剩下全部跳过'),
              ),
              OutlinedButton(
                onPressed: () => Navigator.pop(dialogContext, RecordMergeDecision.overwriteAll),
                child: const Text('剩下全部覆盖'),
              ),
              OutlinedButton(
                onPressed: () => Navigator.pop(dialogContext, RecordMergeDecision.keepBothAll),
                child: const Text('剩下全部保留两者'),
              ),
            ],
          ),
        ],
      );
    },
  );
}
