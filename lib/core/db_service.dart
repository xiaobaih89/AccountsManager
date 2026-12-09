import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

class DbService {
  DbService({this.databaseFilePathOverride});

  /// 非空时 [open] 直接使用该文件路径（用于测试多「设备」隔离库文件）。
  final String? databaseFilePathOverride;

  Database? _db;
  String? _dbPath;

  /// 当前 SQLite 文件绝对路径（在 [open] 之后可用）。
  Future<String> get databaseFilePath async {
    if (_dbPath != null) return _dbPath!;
    if (databaseFilePathOverride != null) return databaseFilePathOverride!;
    final dir = await getApplicationSupportDirectory();
    return p.join(dir.path, 'accounts_manager.db');
  }

  Future<void> open() async {
    late final String dbPath;
    if (databaseFilePathOverride != null) {
      dbPath = databaseFilePathOverride!;
      await Directory(p.dirname(dbPath)).create(recursive: true);
    } else {
      final dir = await getApplicationSupportDirectory();
      await Directory(dir.path).create(recursive: true);
      dbPath = p.join(dir.path, 'accounts_manager.db');
    }
    _dbPath = dbPath;
    _db = sqlite3.open(dbPath);
    // 多个实例（或残留进程）同时开着库时，不设等待就会立刻抛
    // busy/readonly 一类的错误。给它 5 秒重试窗口，绝大多数争用会自己解开。
    _db!.execute('PRAGMA busy_timeout = 5000;');
    _migrate(_db!);
    _ensureWritable();
  }

  /// 打开后立刻验证一次「真的能写」，不能写就先尝试自愈。
  ///
  /// 背景：数据库文件被外部改写/还原/替换后（备份工具、同步盘、杀软恢复、
  /// 其它进程直接写入），已打开的连接或之后新建的连接会持续以
  /// `SQLiteException(8) attempt to write a readonly database` 失败，
  /// 但文件本身的 ACL、磁盘空间、Defender 都完全正常，容易误判成权限问题。
  /// 处理办法是把文件「复制成新文件再换回来」，用新的 inode/文件身份重开连接。
  void _ensureWritable() {
    if (canWrite) return;
    _refreshFileIdentity();
    if (!canWrite) {
      throw StateError(
        '数据库不可写（SQLite readonly）。路径：$_dbPath\n'
        '请关闭本程序后，把该文件复制一份到别处备份，再重新打开本程序。',
      );
    }
  }

  /// 用一个立即回滚的写事务探测写能力。不会留下任何数据变更。
  bool get canWrite {
    final d = _db;
    if (d == null) return false;
    try {
      d.execute('BEGIN IMMEDIATE;');
      d.execute('ROLLBACK;');
      return true;
    } on SqliteException {
      try {
        d.execute('ROLLBACK;');
      } catch (_) {}
      return false;
    } catch (_) {
      return false;
    }
  }

  /// 复制→删除→改名，给数据库换一个新的文件身份，然后重开连接。
  void _refreshFileIdentity() {
    final path = _dbPath;
    if (path == null) return;
    final source = File(path);
    if (!source.existsSync()) return;

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final tmp = File('$path.recover-$stamp');
    try {
      source.copySync(tmp.path);
      if (tmp.lengthSync() != source.lengthSync()) {
        tmp.deleteSync();
        return; // 复制不完整就别动原文件
      }
      _db?.dispose();
      _db = null;
      source.deleteSync();
      tmp.renameSync(path);
      _db = sqlite3.open(path);
      _db!.execute('PRAGMA busy_timeout = 5000;');
    } catch (_) {
      // 自愈失败：尽量把现场恢复原状，让上层拿到清晰的错误。
      try {
        tmp.deleteSync();
      } catch (_) {}
      try {
        _db?.dispose();
      } catch (_) {}
      _db = source.existsSync() ? sqlite3.open(path) : null;
      if (_db != null) _db!.execute('PRAGMA busy_timeout = 5000;');
    }
  }

  void close() {
    _db?.dispose();
    _db = null;
  }

  Database get db {
    final d = _db;
    if (d == null) throw StateError('DB not open');
    return d;
  }

  void _migrate(Database db) {
    db.execute('''
CREATE TABLE IF NOT EXISTS records (
  guid TEXT PRIMARY KEY,
  type TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  deleted INTEGER NOT NULL DEFAULT 0,
  nonce BLOB NOT NULL,
  ciphertext BLOB NOT NULL
);
''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_records_type ON records(type);');
    db.execute('CREATE INDEX IF NOT EXISTS idx_records_updated_at ON records(updated_at);');
  }

  List<DbRecordRow> listAllRows() {
    final rs = db.select('SELECT guid, type, updated_at, deleted, nonce, ciphertext FROM records ORDER BY updated_at DESC;');
    return [
      for (final row in rs)
        DbRecordRow(
          guid: row['guid'] as String,
          type: row['type'] as String,
          updatedAt: row['updated_at'] as int,
          deleted: (row['deleted'] as int) != 0,
          nonce: row['nonce'] as Uint8List,
          ciphertext: row['ciphertext'] as Uint8List,
        ),
    ];
  }

  DbRecordRow? getRow(String guid) {
    final rs = db.select(
      'SELECT guid, type, updated_at, deleted, nonce, ciphertext FROM records WHERE guid = ? LIMIT 1;',
      [guid],
    );
    if (rs.isEmpty) return null;
    final row = rs.first;
    return DbRecordRow(
      guid: row['guid'] as String,
      type: row['type'] as String,
      updatedAt: row['updated_at'] as int,
      deleted: (row['deleted'] as int) != 0,
      nonce: row['nonce'] as Uint8List,
      ciphertext: row['ciphertext'] as Uint8List,
    );
  }

  void upsertRow({
    required String guid,
    required String type,
    required int updatedAt,
    required bool deleted,
    required Uint8List nonce,
    required Uint8List ciphertext,
  }) {
    void write() => db.execute(
          '''
INSERT INTO records (guid, type, updated_at, deleted, nonce, ciphertext)
VALUES (?, ?, ?, ?, ?, ?)
ON CONFLICT(guid) DO UPDATE SET
  type=excluded.type,
  updated_at=excluded.updated_at,
  deleted=excluded.deleted,
  nonce=excluded.nonce,
  ciphertext=excluded.ciphertext;
''',
          [guid, type, updatedAt, deleted ? 1 : 0, nonce, ciphertext],
        );

    try {
      write();
    } on SqliteException catch (e) {
      if (!_isTransient(e)) rethrow;
      // 争用没在 busy_timeout 内解开，或连接已处于 readonly/DBMOVED 状态：
      // 刷新文件身份重开一次再试，避免整次操作直接失败。
      _refreshFileIdentity();
      write();
    }
  }

  /// busy / locked / readonly 都属于「连接状态问题」，重开连接往往能过去。
  static bool _isTransient(SqliteException e) {
    final primary = e.extendedResultCode & 0xff;
    return primary == 5 /*BUSY*/ || primary == 6 /*LOCKED*/ || primary == 8 /*READONLY*/;
  }
}

class DbRecordRow {
  DbRecordRow({
    required this.guid,
    required this.type,
    required this.updatedAt,
    required this.deleted,
    required this.nonce,
    required this.ciphertext,
  });

  final String guid;
  final String type;
  final int updatedAt;
  final bool deleted;
  final Uint8List nonce;
  final Uint8List ciphertext;
}

