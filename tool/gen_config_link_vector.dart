// 生成「配置链接」的参考测试向量，供非 Dart 实现（服务端/脚本）对照验证。
//
// 运行：dart run tool/gen_config_link_vector.dart
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:typed_data';

import 'package:accounts_manager/core/sync_config_link.dart';
import 'package:accounts_manager/core/vault_keys.dart';
import 'package:cryptography/cryptography.dart';

Future<void> main() async {
  const masterPassword = 'CorrectHorse1!';
  const config = S3SyncConfig(
    endpoint: 'https://s3.example.com:9000',
    region: 'us-east-1',
    bucket: 'accounts',
    accessKey: 'AKIDEXAMPLE1234567890',
    secretKey: 'SecretKeyExample0123456789abcdef',
    folderBase: 'accounts_manager',
    usePathStyle: true,
  );

  // 固定 nonce 才能得到可复现的向量；生产代码里是 Random.secure() 每次新取。
  final nonce = Uint8List.fromList(const [
    0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb,
  ]);

  final keys = await VaultKeys.derive(masterPassword);
  final kConfig = await keys.configKey.extractBytes();

  final plain = utf8.encode(jsonEncode(config.toJson()));
  final box = await AesGcm.with256bits().encrypt(
    plain,
    secretKey: keys.configKey,
    nonce: nonce,
    aad: utf8.encode(SyncConfigLink.aadText),
  );
  final blob = Uint8List(nonce.length + box.cipherText.length + box.mac.bytes.length)
    ..setAll(0, nonce)
    ..setAll(nonce.length, box.cipherText)
    ..setAll(nonce.length + box.cipherText.length, box.mac.bytes);
  final payload = base64Url.encode(blob).replaceAll('=', '');
  final link = '${SyncConfigLink.schemePrefix}${SyncConfigLink.versionTag}.$payload';

  // 自检：用生产解码器解回来，确保向量与真实实现一致。
  final back = await SyncConfigLink.decode(link, keys.configKey);
  assert(back.secretKey == config.secretKey, '向量自检失败');

  print('masterPassword      = $masterPassword');
  print('uid                 = ${keys.uid}');
  print('kdfSalt             = ${VaultKeys.kdfSalt}');
  print('kdfIterations       = ${VaultKeys.kdfIterations}');
  print('configInfo          = accounts-manager/config/v1');
  print('kConfigHex          = ${kConfig.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}');
  print('aad                 = ${SyncConfigLink.aadText}');
  print('nonceHex            = ${nonce.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}');
  print('plaintextJson       = ${utf8.decode(plain)}');
  print('plaintextHex        = ${plain.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}');
  print('ciphertextHex       = ${box.cipherText.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}');
  print('tagHex              = ${box.mac.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}');
  print('blobB64Url          = $payload');
  print('link                = $link');
  print('linkLength          = ${link.length}');
  print('decodeSelfCheck     = ok (${back.bucket})');
}
