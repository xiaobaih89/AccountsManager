import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 可在设备间搬运的云同步配置（Endpoint / Bucket / AK / SK / 文件夹 / 寻址方式）。
///
/// 字段名刻意缩短：整段配置要装进一个链接里，键名每省一个字都是几百个字符。
class S3SyncConfig {
  const S3SyncConfig({
    required this.endpoint,
    required this.region,
    required this.bucket,
    required this.accessKey,
    required this.secretKey,
    required this.folderBase,
    required this.usePathStyle,
  });

  final String endpoint;
  final String region;
  final String bucket;
  final String accessKey;
  final String secretKey;
  final String folderBase;
  final bool usePathStyle;

  /// 四个必填项都没填，视为未配置。Region 可空、文件夹有默认值，不参与判断。
  bool get isBlank =>
      endpoint.isEmpty && bucket.isEmpty && accessKey.isEmpty && secretKey.isEmpty;

  Map<String, Object?> toJson() => {
        'e': endpoint,
        'r': region,
        'b': bucket,
        'a': accessKey,
        's': secretKey,
        'f': folderBase,
        'p': usePathStyle,
      };

  static S3SyncConfig fromJson(Map<String, Object?> j) => S3SyncConfig(
        endpoint: (j['e'] ?? '').toString(),
        region: (j['r'] ?? '').toString(),
        bucket: (j['b'] ?? '').toString(),
        accessKey: (j['a'] ?? '').toString(),
        secretKey: (j['s'] ?? '').toString(),
        folderBase: (j['f'] ?? 'accounts_manager').toString(),
        usePathStyle: j['p'] != false,
      );
}

class SyncConfigLinkException implements Exception {
  SyncConfigLinkException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 云同步配置的「导出链接」编解码。
///
/// ## 为什么把密文塞进链接，而不是传到某个服务器
///
/// 搬到新设备时，新设备**还没有任何 S3 凭据**——把配置文件放到这个 S3 桶里
/// 就永远取不回来（鸡生蛋）。所以链接必须自包含：`amcfg://v1.<密文>`。
///
/// 好处：不依赖任何托管服务、离线可用、没有额外的账号与失效问题。
///
/// ## 加密
///
/// AES-256-GCM，密钥是主密码派生的 [VaultKeys.configKey]（与记录密钥做域分离），
/// AAD 固定为 [aadText] 防止被当成别的协议数据。密文布局：`nonce(12) || ct || mac(16)`。
///
/// 拿到链接的人还需要主密码才能解开，因此链接本身不等于凭据泄露；
/// 但**链接一旦被截获且主密码很弱，凭据就等于泄露**，所以 UI 里有明确警告。
abstract final class SyncConfigLink {
  static const String schemePrefix = 'amcfg://';
  static const String versionTag = 'v1';
  static const String aadText = 'accounts-manager/s3config/v1';

  static const int nonceBytes = 12;
  static const int macBytes = 16;

  /// 单个链接的长度上限，防止把超大文本喂进解码器。
  static const int maxLinkLength = 8192;

  static final Cipher _cipher = AesGcm.with256bits();

  static Future<String> encode(S3SyncConfig config, SecretKey key) async {
    final plain = utf8.encode(jsonEncode(config.toJson()));
    final nonce = _newNonce();
    final box = await _cipher.encrypt(
      plain,
      secretKey: key,
      nonce: nonce,
      aad: utf8.encode(aadText),
    );
    final blob = Uint8List(nonce.length + box.cipherText.length + box.mac.bytes.length)
      ..setAll(0, nonce)
      ..setAll(nonce.length, box.cipherText)
      ..setAll(nonce.length + box.cipherText.length, box.mac.bytes);
    return '$schemePrefix$versionTag.${_b64uEncode(blob)}';
  }

  static Future<S3SyncConfig> decode(String text, SecretKey key) async {
    final payload = extractPayload(text);
    late final Uint8List blob;
    try {
      blob = _b64uDecode(payload);
    } on FormatException {
      throw SyncConfigLinkException('链接内容不是合法的 Base64，可能被截断或复制不完整');
    }
    if (blob.length < nonceBytes + macBytes + 1) {
      throw SyncConfigLinkException('链接内容太短，不像完整的配置链接');
    }

    final nonce = blob.sublist(0, nonceBytes);
    final ct = blob.sublist(nonceBytes, blob.length - macBytes);
    final mac = blob.sublist(blob.length - macBytes);

    late final List<int> clear;
    try {
      clear = await _cipher.decrypt(
        SecretBox(ct, nonce: nonce, mac: Mac(mac)),
        secretKey: key,
        aad: utf8.encode(aadText),
      );
    } on SecretBoxAuthenticationError {
      throw SyncConfigLinkException(
        '无法解密：这条链接不是用当前主密码加密的。'
        '请确认本机主密码与导出时一致。',
      );
    }

    late final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(clear));
    } on FormatException {
      throw SyncConfigLinkException('解密成功但内容格式不对，链接可能已被篡改');
    }
    if (decoded is! Map) {
      throw SyncConfigLinkException('解密结果不是配置对象');
    }
    return S3SyncConfig.fromJson(decoded.cast<String, Object?>());
  }

  /// 从可能夹带说明文字的文本（粘贴框、.txt 文件）里抠出密文段。
  ///
  /// 兼容三种输入：完整链接、裸密文、以及带注释行的 txt 文件。
  static String extractPayload(String raw) {
    final text = raw.trim();
    if (text.isEmpty) {
      throw SyncConfigLinkException('内容为空');
    }
    if (text.length > maxLinkLength) {
      throw SyncConfigLinkException('内容过长，不是配置链接');
    }

    final link = RegExp('${RegExp.escape(schemePrefix)}$versionTag\\.([A-Za-z0-9_-]+)')
        .firstMatch(text);
    if (link != null) return link.group(1)!;

    // 裸密文（用户只复制了后半段）。
    if (_barePayload.hasMatch(text)) return text;

    // txt 文件：跳过 # 注释行与其它说明，取最长的一段候选。
    String? best;
    for (final line in const LineSplitter().convert(text)) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('#')) continue;
      if (_barePayload.hasMatch(t) && (best == null || t.length > best.length)) {
        best = t;
      }
    }
    if (best != null) return best;

    throw SyncConfigLinkException('没有找到配置链接：应当形如 $schemePrefix$versionTag.xxxx');
  }

  static final RegExp _barePayload = RegExp(r'^[A-Za-z0-9_-]{32,}$');

  static Uint8List _newNonce() {
    final rnd = Random.secure();
    final bytes = Uint8List(nonceBytes);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = rnd.nextInt(256);
    }
    return bytes;
  }

  static String _b64uEncode(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static Uint8List _b64uDecode(String s) {
    final padded = s.length % 4 == 0 ? s : s.padRight(s.length + (4 - s.length % 4), '=');
    return base64Url.decode(padded);
  }

  /// 供「保存为 .txt」使用：人可读的抬头 + 一行链接。
  static String toReadableFile(String link) {
    final buf = StringBuffer()
      ..writeln('# AccountsManager 云同步配置（已加密）')
      ..writeln('#')
      ..writeln('# 用当前保险库的主密码加密，只包含云同步连接信息，不含账号数据。')
      ..writeln('# 导入方式：设置 → 云同步 → 从链接导入，粘贴下面这一行，或直接选择本文件。')
      ..writeln('# 主密码不同则无法解密——本文件泄露不等于凭据泄露，但请勿公开。')
      ..writeln('#')
      ..writeln(link)
      ..writeln();
    return buf.toString();
  }
}
