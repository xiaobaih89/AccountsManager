import 'dart:convert';

/// 与 [VaultRepository] / 可迁移库 / S3 同步 共用的记录 AAD。
List<int> recordRowAad(String guid, String type, int updatedAt) =>
    utf8.encode('$guid|$type|$updatedAt');
