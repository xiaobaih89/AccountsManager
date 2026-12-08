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
                const SizedBox(height: 4),
                Text(
                  '二选一，另一份不会保留。'
                  '「保留$existingSideLabel」会用这一侧覆盖另一侧，'
                  '「改用$incomingSideLabel」则相反。',
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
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
              // 破坏性更小的一项放左边、用次要样式：默认想让用户先确认再选它。
              OutlinedButton(
                onPressed: () => Navigator.pop(dialogContext, RecordMergeDecision.overwrite),
                child: Text('改用$incomingSideLabel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, RecordMergeDecision.skip),
                child: Text('保留$existingSideLabel'),
              ),
            ],
          ),
        ],
      );
    },
  );
}
