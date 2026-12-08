import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import 'kdf.dart';

/// 主密码 → 主密钥 → {用户标识, 保险库密钥, 云端密钥}。
///
/// 设计要点：
/// 1. **只跑一次 PBKDF2**。uid 与两把工作密钥都由 master 经 HMAC 派生，
///    因此「用 uid 验证密码」与「派生解密密钥」成本完全相同，不存在比 KDF
///    便宜几个数量级的密码校验器（旧的 `SHA256(固定盐+密码)` 就快约 5 万倍）。
/// 2. **密钥分离**。本地库用 [vaultKey]，云端对象与可迁移库用 [wireKey]，
///    任一侧泄露不会直接暴露另一侧。
/// 3. **不使用每库随机盐**。PBKDF2 的 salt 是算法必填参数，这里填入固定的
///    域分隔常量 [kdfSalt]；安全性由主密码的熵保证，不依赖盐的随机性。
class VaultKeys {
  const VaultKeys({
    required this.uid,
    required this.vaultKey,
    required this.wireKey,
    required this.configKey,
  });

  /// 16 位十六进制标识；用于库文件名、配置键前缀与云端对象前缀。
  ///
  /// 由 master 经 HMAC 派生，**不是**主密码的廉价哈希——算出它必须先跑完 PBKDF2。
  final String uid;

  /// 本地 SQLite 行加密密钥（AES-256-GCM）。
  final SecretKey vaultKey;

  /// 云端对象 / 可迁移库加密密钥（AES-256-GCM）。
  final SecretKey wireKey;

  /// 云同步配置导出链接的加密密钥。
  ///
  /// 与 [vaultKey] / [wireKey] 做域分离：即使有人把一段「配置链接」的密文当成
  /// 记录密文喂给同步逻辑，AAD 与密钥都不同，解不开也伪造不了。
  final SecretKey configKey;

  /// PBKDF2 的 salt 参数：固定的域分隔常量，不是每库随机盐。
  static const String kdfSalt = 'accounts-manager/kdf/v1';

  /// PBKDF2-HMAC-SHA256 迭代次数。
  ///
  /// 取值依据：纯 Dart 实现实测（AOT，x86-64 桌面）约 1.0 s @ 310000。
  /// 手机 ARM 约 2–3 s。OWASP 2023 的建议值 600000 在此实现下会让手机解锁
  /// 接近 6 s，超出可接受范围，故折中取 310000——已经高于上游的 210000，
  /// 且上游是跑两遍（本地 + 云端各派生一次），这里只跑一遍。
  ///
  /// 真正的防线是主密码熵（见 `password_policy.dart`），迭代次数只是第二道防线。
  static const int kdfIterations = 310000;

  static const String _uidInfo = 'accounts-manager/uid/v1';
  static const String _vaultInfo = 'accounts-manager/vault/v1';
  static const String _wireInfo = 'accounts-manager/wire/v1';
  static const String _configInfo = 'accounts-manager/config/v1';

  /// 由主密码派生全部密钥材料。同一主密码恒得同一结果，因此可跨设备恢复。
  ///
  /// [iterations] 仅供测试注入（避免单测每次跑满 31 万次迭代）；
  /// 生产调用一律省略该参数，使用 [kdfIterations]。
  static Future<VaultKeys> derive(String masterPassword, {int? iterations}) async {
    final master = pbkdf2HmacSha256(
      password: utf8.encode(masterPassword),
      salt: utf8.encode(kdfSalt),
      iterations: iterations ?? kdfIterations,
      dkLen: 32,
    );

    return VaultKeys(
      uid: _hex(_expand(master, _uidInfo, 8)),
      vaultKey: SecretKey(_expand(master, _vaultInfo, 32)),
      wireKey: SecretKey(_expand(master, _wireInfo, 32)),
      configKey: SecretKey(_expand(master, _configInfo, 32)),
    );
  }

  /// 从 master 做一次 HMAC 展开，取前 [length] 字节。
  static List<int> _expand(Uint8List master, String info, int length) {
    return crypto.Hmac(crypto.sha256, master).convert(utf8.encode(info)).bytes.sublist(0, length);
  }

  static String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}
