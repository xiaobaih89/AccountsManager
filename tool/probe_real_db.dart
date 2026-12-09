// ignore_for_file: avoid_print
// 对【真实】数据库做真实写入探测：BEGIN IMMEDIATE + INSERT 探针行 + ROLLBACK。
// BEGIN IMMEDIATE 本身不落盘，所以只有真正改页才能暴露只读问题。
//
//   dart run tool/probe_real_db.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const createProbe = '''
INSERT INTO records (guid, type, updated_at, deleted, nonce, ciphertext)
VALUES (?, ?, ?, ?, ?, ?)
ON CONFLICT(guid) DO UPDATE SET
  type=excluded.type,
  updated_at=excluded.updated_at,
  deleted=excluded.deleted,
  nonce=excluded.nonce,
  ciphertext=excluded.ciphertext;
''';

void tryWrite(Database db, String label) {
  try {
    db.execute('BEGIN IMMEDIATE;');
    db.execute(createProbe, [
      '__probe__',
      'probe',
      DateTime.now().millisecondsSinceEpoch,
      0,
      Uint8List.fromList(List.filled(12, 0)),
      Uint8List.fromList(List.filled(16, 0)),
    ]);
    db.execute('ROLLBACK;');
    print('$label 真实写入: OK');
  } catch (e) {
    print('$label 真实写入: FAIL $e');
    try {
      db.execute('ROLLBACK;');
    } catch (_) {}
  }
}

void main() {
  final appData = Platform.environment['APPDATA'] ?? '';
  final dir = p.join(appData, 'cn.zhuzijun', 'accounts_manager');
  final path = p.join(dir, 'accounts_e8366466fe4ea675.db');
  print('目标: $path');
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
  print('journal_mode = ${db.select('PRAGMA journal_mode').first.values.first}');
  print('query_only   = ${db.select('PRAGMA query_only').first.values.first}');

  tryWrite(db, '[默认 delete 日志]');

  try {
    db.execute('PRAGMA journal_mode = MEMORY;');
    print('切到 MEMORY: ${db.select('PRAGMA journal_mode').first.values.first}');
    tryWrite(db, '[MEMORY 日志]');
  } catch (e) {
    print('切 MEMORY 失败: $e');
  }

  try {
    db.execute('PRAGMA journal_mode = TRUNCATE;');
    print('切到 TRUNCATE: ${db.select('PRAGMA journal_mode').first.values.first}');
    tryWrite(db, '[TRUNCATE 日志]');
    db.execute('PRAGMA journal_mode = DELETE;');
  } catch (e) {
    print('切 TRUNCATE 失败: $e');
  }

  db.dispose();
}

