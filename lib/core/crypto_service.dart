import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// AES-256-GCM 封装（JSON / 任意字节）。
///
/// 本类**不持有密钥，也不做密钥派生**——密钥来自 [VaultKeys]，派生过程与
/// 密码校验绑定在一起，避免再出现「校验密码比解密便宜」的旁路。
///
/// 存储格式：nonce 与密文分开存；密文为 `cipherText || mac(16B)`。
class CryptoService {
  const CryptoService();

  static const int _nonceBytes = 12; // AES-GCM 标准 nonce 长度
  static const int _macBytes = 16;

  static final Cipher _cipher = AesGcm.with256bits();

  /// 生成 12 字节随机 nonce（每次加密都必须是新的）。
  Uint8List newNonce() {
    final rnd = Random.secure();
    final bytes = Uint8List(_nonceBytes);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = rnd.nextInt(256);
    }
    return bytes;
  }

  Future<EncryptedBlob> encryptJson({
    required SecretKey key,
    required Map<String, Object?> jsonMap,
    required Uint8List nonce,
    required List<int> aad,
  }) {
    return encryptBytes(
      key: key,
      plain: Uint8List.fromList(utf8.encode(jsonEncode(jsonMap))),
      nonce: nonce,
      aad: aad,
    );
  }

  Future<Map<String, Object?>> decryptJson({
    required SecretKey key,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required List<int> aad,
  }) async {
    final clearBytes = await decryptBytes(
      key: key,
      nonce: nonce,
      ciphertext: ciphertext,
      aad: aad,
    );
    final decoded = jsonDecode(utf8.decode(clearBytes));
    return (decoded as Map).cast<String, Object?>();
  }

  /// 加密任意字节（与 [encryptJson] 相同的 AES-GCM 封装格式）。
  Future<EncryptedBlob> encryptBytes({
    required SecretKey key,
    required Uint8List plain,
    required Uint8List nonce,
    required List<int> aad,
  }) async {
    final secretBox = await _cipher.encrypt(
      plain,
      secretKey: key,
      nonce: nonce,
      aad: aad,
    );
    return EncryptedBlob(
      nonce: Uint8List.fromList(secretBox.nonce),
      ciphertext: _combine(secretBox),
    );
  }

  Future<Uint8List> decryptBytes({
    required SecretKey key,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required List<int> aad,
  }) async {
    if (ciphertext.length < _macBytes) {
      throw StateError('Ciphertext too short');
    }
    final split = ciphertext.length - _macBytes;
    final secretBox = SecretBox(
      Uint8List.sublistView(ciphertext, 0, split),
      nonce: nonce,
      mac: Mac(Uint8List.sublistView(ciphertext, split)),
    );
    return Uint8List.fromList(
      await _cipher.decrypt(secretBox, secretKey: key, aad: aad),
    );
  }

  static Uint8List _combine(SecretBox box) {
    final ct = box.cipherText;
    final mac = box.mac.bytes;
    return Uint8List(ct.length + mac.length)
      ..setAll(0, ct)
      ..setAll(ct.length, mac);
  }
}

class EncryptedBlob {
  EncryptedBlob({
    required this.nonce,
    required this.ciphertext,
  });

  final Uint8List nonce;
  final Uint8List ciphertext;
}
