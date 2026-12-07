import 'dart:typed_data';

/// 网关不支持条件写（`If-None-Match`）时抛出，调用方可退化为非原子流程。
class S3ConditionalWriteUnsupported implements Exception {
  const S3ConditionalWriteUnsupported(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 云同步读写对象的最小抽象（与真实 [S3Client] 对齐），测试可注入内存实现以模拟多客户端与并发。
abstract class S3BlobStore {
  Future<Uint8List?> getObject(String key);

  Future<void> putObject(
    String key,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
  });

  /// 仅当对象不存在时写入（`If-None-Match: *`）。
  ///
  /// 返回 `true` 表示写入成功；`false` 表示对象已存在（HTTP 412）。
  /// 服务端不支持条件写时抛 [S3ConditionalWriteUnsupported]。
  Future<bool> putObjectIfAbsent(
    String key,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
  });

  Future<void> deleteObject(String key);
}
