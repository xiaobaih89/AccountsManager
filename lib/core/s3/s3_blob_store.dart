import 'dart:typed_data';

/// 云同步读写对象的最小抽象（与真实 [S3Client] 对齐），测试可注入内存实现以模拟多客户端与并发。
abstract class S3BlobStore {
  Future<Uint8List?> getObject(String key);

  Future<void> putObject(
    String key,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
  });

  Future<void> deleteObject(String key);
}
