// ignore_for_file: avoid_print
// 用与 App 完全相同的 sqlite3 栈，对数据库【副本】做写入探测。
//
//   dart run tool/probe_db_write.dart <源 db 路径>
//
// 只操作副本，并写出到临时目录，不碰原始文件。
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main(List<String> args) {
  final src = args.isNotEmpty ? args.first : _defaultSource();
  final file = File(src);
  if (!file.existsSync()) {
    stderr.writeln('源库不存在: $src');
    exit(2);
  }

  final tmpDir = Directory.systemTemp.createTempSync('probe_db_');
  final copyPath = p.join(tmpDir.path, 'copy.db');
  file.copySync(copyPath);
  print('副本: $copyPath');
  print('sqlite3 版本: ${sqlite3.version.libVersion}');

  try {
    final db = sqlite3.open(copyPath);
    print('journal_mode = ${db.select('PRAGMA journal_mode').first.values.first}');
    print('query_only   = ${db.select('PRAGMA query_only').first.values.first}');
    final before = db.select('SELECT COUNT(*) AS n FROM records').first['n'];

    // 走和 App 一样的写路径：upsertRow
    db.execute(
      'INSERT INTO records (guid, type, updated_at, deleted, nonce, ciphertext) '
      "VALUES ('__probe__', 'probe', 1, 0, x'00', x'00') "
      'ON CONFLICT(guid) DO UPDATE SET type=excluded.type;',
    );
    print('写入(insert): OK');

    db.execute("UPDATE records SET type='probe2' WHERE guid='__probe__';");
    print('写入(update): OK');

    db.execute("DELETE FROM records WHERE guid='__probe__';");
    final after = db.select('SELECT COUNT(*) AS n FROM records').first['n'];
    print('清理: OK  记录数 $before -> $after');

    db.dispose();
    print('结论: 该库在此 sqlite3 栈下可正常读写');
  } on SqliteException catch (e) {
    print('SqliteException: code=${e.extendedResultCode} msg=${e.message}');
    exit(1);
  } finally {
    try {
      tmpDir.deleteSync(recursive: true);
    } catch (_) {}
  }
}

String _defaultSource() {
  final appData = Platform.environment['APPDATA'] ?? '';
  return p.join(appData, 'cn.zhuzijun', 'accounts_manager', 'accounts_e8366466fe4ea675.db');
}
