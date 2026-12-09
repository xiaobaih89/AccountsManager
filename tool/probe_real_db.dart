// ignore_for_file: avoid_print
// 对【真实】数据库文件做零写入探测：BEGIN IMMEDIATE + ROLLBACK，不改任何数据。
//
//   dart run tool/probe_real_db.dart
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  final appData = Platform.environment['APPDATA'] ?? '';
  final dir = p.join(appData, 'cn.zhuzijun', 'accounts_manager');
  final path = p.join(dir, 'accounts_e8366466fe4ea675.db');
  print('目标: $path');
  print('存在: ${File(path).existsSync()}');
  print('sqlite: ${sqlite3.version.libVersion}');

  // 目录写测试
  try {
    final t = File(p.join(dir, 'probe_tmp.txt'));
    t.writeAsStringSync('x');
    t.deleteSync();
    print('目录可写: OK');
  } catch (e) {
    print('目录可写: FAIL $e');
  }

  final db = sqlite3.open(path);
  print('打开: OK');

  void dump(String label, String sql) {
    try {
      final r = db.select(sql);
      print('$label = ${r.first.values.first}');
    } catch (e) {
      print('$label 失败: $e');
    }
  }

  dump('journal_mode', 'PRAGMA journal_mode');
  dump('query_only  ', 'PRAGMA query_only');
  dump('locking_mode', 'PRAGMA locking_mode');
  dump('记录数', 'SELECT COUNT(*) FROM records');

  // 关键：写事务
  try {
    db.execute('BEGIN IMMEDIATE;');
    print('BEGIN IMMEDIATE: OK');
    db.execute('ROLLBACK;');
    print('ROLLBACK: OK  → 该文件可写');
  } catch (e) {
    print('BEGIN IMMEDIATE: FAIL $e');
    try {
      db.execute('ROLLBACK;');
    } catch (_) {}
    // 试试内存日志
    try {
      db.execute('PRAGMA journal_mode = MEMORY;');
      db.execute('BEGIN IMMEDIATE;');
      print('journal_mode=MEMORY 后 BEGIN IMMEDIATE: OK');
      db.execute('ROLLBACK;');
    } catch (e2) {
      print('journal_mode=MEMORY 也失败: $e2');
    }
  }

  db.dispose();
}
