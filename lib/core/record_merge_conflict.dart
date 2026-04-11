import 'package:collection/collection.dart';

/// 合并（可迁移导入 / 云同步）时，对单条 GUID 冲突的用户选择。
enum RecordMergeDecision {
  /// 保留本地（现有）数据
  skip,

  /// 用对方数据覆盖本地同 GUID
  overwrite,

  /// 本地保留；对方数据另存为新 GUID
  keepBoth,

  skipAll,
  overwriteAll,
  keepBothAll,
}

/// 冲突对比数据（明文 JSON，用于 UI）。
class RecordMergeConflict {
  RecordMergeConflict({
    required this.guid,
    required this.type,
    required this.existingUpdatedAt,
    required this.incomingUpdatedAt,
    this.existingJson,
    this.incomingJson,
  });

  final String guid;
  final String type;
  final int existingUpdatedAt;
  final int incomingUpdatedAt;

  /// 本机侧解密失败时为 null
  final Map<String, Object?>? existingJson;

  /// 导入/云端侧解密失败时为 null
  final Map<String, Object?>? incomingJson;
}

typedef RecordMergeConflictResolver = Future<RecordMergeDecision> Function(
  RecordMergeConflict conflict,
);

enum RecordMergeOp { skip, overwrite, keepBothCopy }

/// 处理「剩下全部…」批量标志与单次 [onConflict] 调用。
class RecordMergeBulkController {
  bool _skipAll = false;
  bool _overwriteAll = false;
  bool _keepBothAll = false;

  Future<RecordMergeOp> next(
    RecordMergeConflict conflict,
    RecordMergeConflictResolver onConflict,
  ) async {
    final RecordMergeDecision d;
    if (_skipAll) {
      d = RecordMergeDecision.skip;
    } else if (_overwriteAll) {
      d = RecordMergeDecision.overwrite;
    } else if (_keepBothAll) {
      d = RecordMergeDecision.keepBoth;
    } else {
      d = await onConflict(conflict);
    }

    switch (d) {
      case RecordMergeDecision.skipAll:
        _skipAll = true;
        return RecordMergeOp.skip;
      case RecordMergeDecision.skip:
        return RecordMergeOp.skip;
      case RecordMergeDecision.overwriteAll:
        _overwriteAll = true;
        return RecordMergeOp.overwrite;
      case RecordMergeDecision.overwrite:
        return RecordMergeOp.overwrite;
      case RecordMergeDecision.keepBothAll:
        _keepBothAll = true;
        return RecordMergeOp.keepBothCopy;
      case RecordMergeDecision.keepBoth:
        return RecordMergeOp.keepBothCopy;
    }
  }
}

/// 忽略 [updatedAt]、[lastUsedAt]、[useCount] 后比较明文是否一致（[tags] 会排序后比较）。
bool recordContentEqualsIgnoringUpdatedAt(
  Map<String, Object?> a,
  Map<String, Object?> b,
) {
  return const DeepCollectionEquality().equals(
    normalizeRecordForCompare(a),
    normalizeRecordForCompare(b),
  );
}

Map<String, Object?> normalizeRecordForCompare(Map<String, Object?> m) {
  final o = Map<String, Object?>.from(m)
    ..remove('updatedAt')
    ..remove('lastUsedAt')
    ..remove('useCount')
    ..remove('imageVaultEncB64');
  final tags = o['tags'];
  if (tags is List) {
    final sorted = tags.map((e) => e.toString()).toList()..sort();
    o['tags'] = sorted;
  }
  return o;
}

int _asInt(Object? o) => (o as num?)?.toInt() ?? 0;

int? _asIntNull(Object? o) => (o as num?)?.toInt();

/// 账号记录：将 [lastUsedAt]、[useCount] 及 [updatedAt] 取两侧较大值（仅统计类字段不一致时使用）。
Map<String, Object?> mergeAccountUsageFieldsMax(
  Map<String, Object?> local,
  Map<String, Object?> remote,
) {
  final t = (local['type'] ?? remote['type'] ?? '').toString();
  if (t != 'account') {
    return Map<String, Object?>.from(local);
  }
  final out = Map<String, Object?>.from(local);

  final luL = _asIntNull(local['lastUsedAt']);
  final luR = _asIntNull(remote['lastUsedAt']);
  final int? mergedLu;
  if (luL != null && luR != null) {
    mergedLu = luL > luR ? luL : luR;
  } else {
    mergedLu = luL ?? luR;
  }
  if (mergedLu != null) {
    out['lastUsedAt'] = mergedLu;
  }

  final uc = _asInt(local['useCount']) > _asInt(remote['useCount'])
      ? _asInt(local['useCount'])
      : _asInt(remote['useCount']);
  out['useCount'] = uc;

  final upL = _asInt(local['updatedAt']);
  final upR = _asInt(remote['updatedAt']);
  out['updatedAt'] = upL > upR ? upL : upR;

  return out;
}

/// 明文 JSON 是否完全一致（含时间戳与统计字段）。
bool plainMapsEqual(Map<String, Object?> a, Map<String, Object?> b) {
  return const DeepCollectionEquality().equals(a, b);
}
