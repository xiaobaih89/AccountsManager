import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

class CryptoService {
  CryptoService({
    required this.salt,
  });

  final Uint8List salt;

  static const int _pbkdf2Iterations = 210000;
  static const int _keyBytes = 32;
  static const int _nonceBytes = 12; // AES-GCM standard

  final Cipher _cipher = AesGcm.with256bits();

  Future<SecretKey> deriveKeyFromPin(String pin) async {
    final kdf = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _pbkdf2Iterations,
      bits: _keyBytes * 8,
    );

    return kdf.deriveKey(
      secretKey: SecretKey(utf8.encode(pin)),
      nonce: salt,
    );
  }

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
  }) async {
    final plain = utf8.encode(jsonEncode(jsonMap));
    final secretBox = await _cipher.encrypt(
      plain,
      secretKey: key,
      nonce: nonce,
      aad: aad,
    );
    // Store nonce separately; ciphertext stores cipherText || mac.bytes
    final combined = Uint8List(secretBox.cipherText.length + secretBox.mac.bytes.length)
      ..setAll(0, secretBox.cipherText)
      ..setAll(secretBox.cipherText.length, secretBox.mac.bytes);
    return EncryptedBlob(nonce: Uint8List.fromList(secretBox.nonce), ciphertext: combined);
  }

  Future<Map<String, Object?>> decryptJson({
    required SecretKey key,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required List<int> aad,
  }) async {
    if (ciphertext.length < 16) {
      throw StateError('Ciphertext too short');
    }
    final macBytes = ciphertext.sublist(ciphertext.length - 16);
    final cipherTextBytes = ciphertext.sublist(0, ciphertext.length - 16);
    final secretBox = SecretBox(
      cipherTextBytes,
      nonce: nonce,
      mac: Mac(macBytes),
    );

    final clearBytes = await _cipher.decrypt(
      secretBox,
      secretKey: key,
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
    final combined = Uint8List(secretBox.cipherText.length + secretBox.mac.bytes.length)
      ..setAll(0, secretBox.cipherText)
      ..setAll(secretBox.cipherText.length, secretBox.mac.bytes);
    return EncryptedBlob(nonce: Uint8List.fromList(secretBox.nonce), ciphertext: combined);
  }

  Future<Uint8List> decryptBytes({
    required SecretKey key,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required List<int> aad,
  }) async {
    if (ciphertext.length < 16) {
      throw StateError('Ciphertext too short');
    }
    final macBytes = ciphertext.sublist(ciphertext.length - 16);
    final cipherTextBytes = ciphertext.sublist(0, ciphertext.length - 16);
    final secretBox = SecretBox(
      cipherTextBytes,
      nonce: nonce,
      mac: Mac(macBytes),
    );
    return Uint8List.fromList(
      await _cipher.decrypt(secretBox, secretKey: key, aad: aad),
    );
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
