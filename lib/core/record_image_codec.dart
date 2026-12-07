import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import 'crypto_service.dart';

const CryptoService _crypto = CryptoService();

List<int> aadVaultImage(String guid) => utf8.encode('vaultimg:$guid');
List<int> aadWireImage(String guid) => utf8.encode('wireimg:$guid');

/// 原始图片字节 → 保险库存储 Base64（nonce + ciphertext 拼接后 Base64）。
Future<String> vaultEncryptImageToBase64({
  required SecretKey vaultKey,
  required String guid,
  required Uint8List rawBytes,
}) async {
  final blob = await _crypto.encryptBytes(
    key: vaultKey,
    plain: rawBytes,
    nonce: _crypto.newNonce(),
    aad: aadVaultImage(guid),
  );
  return base64Encode(_concatNonceAndBody(blob));
}

Future<Uint8List> vaultDecryptImageFromBase64({
  required SecretKey vaultKey,
  required String guid,
  required String imageVaultEncB64,
}) {
  final combined = base64Decode(imageVaultEncB64);
  if (combined.length < 13) {
    throw StateError('invalid image blob');
  }
  return _crypto.decryptBytes(
    key: vaultKey,
    nonce: combined.sublist(0, 12),
    ciphertext: combined.sublist(12),
    aad: aadVaultImage(guid),
  );
}

/// Wire 加密后的对象字节（用于上传 S3 与 MD5），与 [wireDecryptImageBytes] 对应。
Future<Uint8List> wireEncryptImageBytes({
  required SecretKey wireKey,
  required String guid,
  required Uint8List rawBytes,
}) async {
  final blob = await _crypto.encryptBytes(
    key: wireKey,
    plain: rawBytes,
    nonce: _crypto.newNonce(),
    aad: aadWireImage(guid),
  );
  return _concatNonceAndBody(blob);
}

Future<Uint8List> wireDecryptImageBytes({
  required SecretKey wireKey,
  required String guid,
  required Uint8List wireBlob,
}) {
  if (wireBlob.length < 13) {
    throw StateError('invalid wire image');
  }
  return _crypto.decryptBytes(
    key: wireKey,
    nonce: wireBlob.sublist(0, 12),
    ciphertext: wireBlob.sublist(12),
    aad: aadWireImage(guid),
  );
}

Uint8List _concatNonceAndBody(EncryptedBlob blob) {
  return Uint8List(blob.nonce.length + blob.ciphertext.length)
    ..setAll(0, blob.nonce)
    ..setAll(blob.nonce.length, blob.ciphertext);
}

String md5HexOfBytes(List<int> bytes) {
  return crypto.md5.convert(bytes).toString();
}

/// 根据魔数猜测扩展名，供临时文件命名。
String guessImageExtension(Uint8List b) {
  if (b.length >= 3 && b[0] == 0xff && b[1] == 0xd8) return '.jpg';
  if (b.length >= 8 && b[0] == 0x89 && b[1] == 0x50) return '.png';
  if (b.length >= 6 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return '.gif';
  return '.bin';
}
