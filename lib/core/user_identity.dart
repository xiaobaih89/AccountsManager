import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 与 PBKDF2 保险库盐不同：仅用于 PIN → 用户 ID，防止对短 PIN 做彩虹表/查表逆推。
const String userIdDerivationSalt = 'greedisgoodgreedisgoodgreedisgood';

/// PIN + 固定盐 → SHA-256 十六进制，取前 **16 位** 作为用户 ID（库文件名、配置键、云端路径）。
String userIdFromPin(String pin) {
  final d = sha256.convert(utf8.encode('$userIdDerivationSalt$pin'));
  return d.toString().substring(0, 16);
}
