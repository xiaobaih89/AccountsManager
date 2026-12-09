// ignore_for_file: avoid_print
// 用【App 目录里那个 sqlite3.dll】做真实写入探测，验证是否 DLL 的问题。
//
//   dart run tool/probe_app_dll.dart "<App 目录>"
import 'dart:ffi';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';

void main(List<String> args) {
  final appDir = args.isNotEmpty ? args.first : r'D:\ai_workspace\workspace_git\dist\AccountsManager-win-x64 (2)';
  final dllPath = p.join(appDir, 'sqlite3.dll');
  print('DLL: $dllPath (存在=${File(dllPath).existsSync()})');

  open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dllPath));

  print('sqlite 版本: ${sqlite3.version.libVersion}');

  final appData = Platform.environment['APPDATA'] ?? '';
  final dir = p.join(appData, 'cn.zhuzijun', 'accounts_manager');
  final path = p.join(dir, 'accounts_e8366466fe4ea675.db');

  final db = sqlite3.open(path);
  print('打开: OK   journal_mode=${db.select('PRAGMA journal_mode').first.values.first}');

  for (final mode in ['DELETE', 'MEMORY']) {
    try {
      db.execute('PRAGMA journal_mode = $mode;');
    } catch (e) {
      print('切 $mode 失败: $e');
    }
    try {
      db.execute('BEGIN IMMEDIATE;');
      db.execute(
        "INSERT INTO records (guid,type,updated_at,deleted,nonce,ciphertext) "
        "VALUES ('__probe3__','probe',0,1,x'00',x'00') "
        'ON CONFLICT(guid) DO UPDATE SET type=excluded.type;',
      );
      db.execute('ROLLBACK;');
      print('[$mode] 真实写入: OK');
    } catch (e) {
      print('[$mode] 真实写入: FAIL $e');
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
    }
  }
  try {
    db.execute('PRAGMA journal_mode = DELETE;');
  } catch (_) {}
  db.dispose();
}
