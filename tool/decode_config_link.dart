// 调试工具：用生产代码解一条配置链接，确认客户端能接受。
//
//   dart run tool/decode_config_link.dart <主密码> <链接或 @文件>
import 'dart:convert';
import 'dart:io';

import 'package:accounts_manager/core/sync_config_link.dart';
import 'package:accounts_manager/core/vault_keys.dart';

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln('用法: dart run tool/decode_config_link.dart <主密码> <链接|@文件>');
    exit(64);
  }
  final password = args[0];
  var input = args[1];
  if (input.startsWith('@')) {
    input = File(input.substring(1)).readAsStringSync();
  }

  final keys = await VaultKeys.derive(password);
  final cfg = await SyncConfigLink.decode(input, keys.configKey);
  stdout.writeln(jsonEncode({
    'endpoint': cfg.endpoint,
    'region': cfg.region,
    'bucket': cfg.bucket,
    'accessKey': cfg.accessKey,
    'secretKey': cfg.secretKey,
    'folderBase': cfg.folderBase,
    'usePathStyle': cfg.usePathStyle,
  }));
}
