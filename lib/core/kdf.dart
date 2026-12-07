import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// PBKDF2-HMAC-SHA256（RFC 8018 §5.2）。
///
/// 为什么不直接用 `cryptography` 包自带的 `Pbkdf2`：在纯 Dart 环境下它的通用
/// 抽象层带来约 2 倍开销（实测 210000 次迭代 1377 ms vs 708 ms，AOT），而解锁
/// 是用户每次都要等的路径。这里直接基于 `package:crypto` 的 SHA-256 手写循环。
///
/// 正确性由 `test/kdf_test.dart` 中的独立参考向量（Python `hashlib.pbkdf2_hmac`）
/// 锁定，不依赖自洽性验证。
Uint8List pbkdf2HmacSha256({
  required List<int> password,
  required List<int> salt,
  required int iterations,
  required int dkLen,
}) {
  if (iterations < 1) {
    throw ArgumentError.value(iterations, 'iterations', '必须 >= 1');
  }
  if (dkLen < 1) {
    throw ArgumentError.value(dkLen, 'dkLen', '必须 >= 1');
  }

  const hLen = 32;
  final prf = crypto.Hmac(crypto.sha256, password);
  final blockCount = (dkLen + hLen - 1) ~/ hLen;
  final out = Uint8List(blockCount * hLen);
  final blockIndex = Uint8List(4);

  for (var i = 1; i <= blockCount; i++) {
    blockIndex.buffer.asByteData().setUint32(0, i, Endian.big);
    // U1 = PRF(P, S || INT(i))
    var u = prf.convert([...salt, ...blockIndex]).bytes;
    final t = Uint8List.fromList(u);
    for (var j = 1; j < iterations; j++) {
      u = prf.convert(u).bytes;
      for (var k = 0; k < hLen; k++) {
        t[k] ^= u[k];
      }
    }
    out.setRange((i - 1) * hLen, i * hLen, t);
  }

  return Uint8List.sublistView(out, 0, dkLen);
}
