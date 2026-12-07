import 'dart:typed_data';

import 'package:accounts_manager/core/s3/s3_blob_store.dart';

/// 内存对象存储，用于模拟多客户端共享同一 S3 桶。
class MemoryS3BlobStore implements S3BlobStore {
  final Map<String, Uint8List> _objects = {};

  /// 各 key 的 [getObject] 调用次数（用于断言懒加载未重复 GET）。
  final Map<String, int> getObjectCounts = {};

  Map<String, Uint8List> get snapshot => Map.unmodifiable(
        _objects.map((k, v) => MapEntry(k, Uint8List.fromList(v))),
      );

  void clear() {
    _objects.clear();
    getObjectCounts.clear();
  }

  @override
  Future<Uint8List?> getObject(String key) async {
    getObjectCounts[key] = (getObjectCounts[key] ?? 0) + 1;
    final v = _objects[key];
    return v == null ? null : Uint8List.fromList(v);
  }

  @override
  Future<void> putObject(
    String key,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
  }) async {
    _objects[key] = Uint8List.fromList(bytes);
  }

  @override
  Future<bool> putObjectIfAbsent(
    String key,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
  }) async {
    if (_objects.containsKey(key)) return false;
    _objects[key] = Uint8List.fromList(bytes);
    return true;
  }

  @override
  Future<void> deleteObject(String key) async {
    _objects.remove(key);
  }
}
