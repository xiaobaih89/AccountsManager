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

  /// 打开后验证一次「真的能写」，不能写就尝试自愈。
  ///
  /// 注意：**这里绝不抛异常**。写不进去很糟，但把用户挡在保险库外面更糟——
  /// 数据库哪怕只读，账号内容仍然读得出来。所以失败时只把现场落盘留证，
  /// 后面哪次写真的失败，再由那次操作带着真实原因报错。
  void _ensureWritable() {
    if (_probeWrite()) return;
    final firstError = _lastProbeError;
    if (_recoverForWrite()) return;

    final report = _diagnosisTextWith(extra: '首次探测失败：$firstError');
    final stamp = DateTime.now().toIso8601String();
    final body = '$stamp\n$report\n';
    for (final t in <String>[
      if (_dbPath != null) '$_dbPath.diagnosis.txt',
      p.join(Directory.systemTemp.path, 'accounts_manager_db_diagnosis.txt'),
    ]) {
      try {
        File(t).writeAsStringSync(body);
      } catch (_) {/* 写不了就换下一个 */}
    }
    _openDiagnosis = report;
  }

  /// 打开时探测失败的说明（为空表示可写）。界面可据此提示「当前只读」。
  String? _openDiagnosis;
  String? get openDiagnosis => _openDiagnosis;

  /// 最近一次写探测抛出的具体异常，用于诊断。
  String? _lastProbeError;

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
      return;
    } on SqliteException catch (e) {
      if (!_isTransient(e)) rethrow;
    }

    if (_recoverForWrite()) {
      // 自愈后重试一次；再失败就不再冒泡原始异常，改为落盘诊断 + 明确报错。
      try {
        write();
        return;
      } on SqliteException catch (_) {/* 落到下面的诊断 */}
    }

    {
      final report = _diagnosisText;
      // 同时落一份到文件：用户不方便复制时，开发机可直接读取。
      // 写两处——万一本进程对数据目录没有写权限（沙箱化时常见的症状），
      // 临时目录通常还是可写的。
      final stamp = DateTime.now().toIso8601String();
      final body = '$stamp\n$report\n';
      final targets = <String>[
        if (_dbPath != null) '$_dbPath.diagnosis.txt',
        p.join(Directory.systemTemp.path, 'accounts_manager_db_diagnosis.txt'),
      ];
      for (final t in targets) {
        try {
          File(t).writeAsStringSync(body);
        } catch (_) {/* 写不了就换下一个 */}
      }
      throw StateError(report);
    }
  }

  /// busy / locked / readonly 都属于「连接或文件状态问题」。
  static bool _isTransient(SqliteException e) {
    final primary = e.extendedResultCode & 0xff;
    return primary == 5 /*BUSY*/ || primary == 6 /*LOCKED*/ || primary == 8 /*READONLY*/;
  }

  /// 依次尝试几种救法，任一生效即返回 true：
  ///  1) 关掉重开连接：连接被"污染"时最轻的解法，不动文件
  ///  2) 换成内存日志：journal 文件建不出来时（目录不可写、被杀软拦住）绕开它
  ///  3) 刷新文件身份后重开连接：文件被外部改写/还原后的 DBMOVED 一类
  ///  4) 都不行则返回 false，由上层带着诊断信息报错
  bool _recoverForWrite() {
    _reopenConnection();
    if (_probeWrite()) return true;

    try {
      _db?.execute('PRAGMA journal_mode = MEMORY;');
      if (_probeWrite()) return true;
    } catch (_) {/* 继续尝试下一种 */}

    _refreshFileIdentity();
    if (_probeWrite()) return true;

    _rebuildDatabase();
    if (_probeWrite()) return true;

    return false;
  }

  /// 最后一道手段：把整个库重建成一个全新的文件。
  ///
  /// 用 ATTACH 把旧库的数据整表搬到新库，再替换原文件。数据不丢，
  /// 但新文件不带旧文件的任何内部状态（页布局、锁信息、变更计数）。
  void _rebuildDatabase() {
    final path = _dbPath;
    if (path == null) return;
    final source = File(path);
    if (!source.existsSync()) return;

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final newPath = '$path.rebuild-$stamp';
    Database? fresh;
    try {
      fresh = sqlite3.open(newPath);
      fresh.execute('PRAGMA busy_timeout = 5000;');
      _migrate(fresh);
      fresh.execute("ATTACH DATABASE '${path.replaceAll("'", "''")}' AS old;");
      fresh.execute('INSERT INTO main.records SELECT * FROM old.records;');
      fresh.execute('DETACH DATABASE old;');
      fresh.dispose();
      fresh = null;

      // 校验新库行数与旧库一致后再替换
      final verify = sqlite3.open(newPath);
      final newCount = verify.select('SELECT COUNT(*) AS n FROM records').first['n'] as int;
      verify.dispose();
      _db?.dispose();
      final oldDb = sqlite3.open(path);
      final oldCount = oldDb.select('SELECT COUNT(*) AS n FROM records').first['n'] as int;
      oldDb.dispose();
      if (newCount != oldCount) {
        File(newPath).deleteSync();
        return;
      }

      _db = null;
      source.deleteSync();
      File(newPath).renameSync(path);
      _db = sqlite3.open(path);
      _db!.execute('PRAGMA busy_timeout = 5000;');
    } catch (_) {
      try {
        fresh?.dispose();
      } catch (_) {}
      try {
        final f = File(newPath);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
      try {
        _db ??= sqlite3.open(path);
      } catch (_) {}
    }
  }

  void _reopenConnection() {
    final path = _dbPath;
    if (path == null) return;
    try {
      _db?.dispose();
    } catch (_) {}
    _db = null;
    try {
      _db = sqlite3.open(path);
      _db!.execute('PRAGMA busy_timeout = 5000;');
    } catch (_) {
      _db = null;
    }
  }

  /// 用一个**真实改页**的写事务探测写能力，随后回滚（不留数据变更）。
  ///
  /// 注意：不能用 `BEGIN IMMEDIATE` 当探测——它只加锁、不落盘，
  /// 在任何只读状态下都会成功，得到的是假阳性。
  bool _probeWrite() {
    final d = _db;
    if (d == null) {
      _lastProbeError = '连接为空';
      return false;
    }
    try {
      d.execute('BEGIN IMMEDIATE;');
      d.execute(
        '''
INSERT INTO records (guid, type, updated_at, deleted, nonce, ciphertext)
VALUES ('__probe__', 'probe', 0, 1, x'00', x'00')
ON CONFLICT(guid) DO UPDATE SET type=excluded.type;
''',
      );
      d.execute('ROLLBACK;');
      _lastProbeError = null;
      return true;
    } catch (e) {
      _lastProbeError = '$e';
      try {
        d.execute('ROLLBACK;');
      } catch (_) {}
      return false;
    }
  }

  /// 写失败时附在错误里的现场信息，方便一次性定位。
  String get _diagnosisText => _diagnosisTextWith();

  String _diagnosisTextWith({String extra = ''}) {
    final path = _dbPath ?? '(未知)';
    String pragma(String sql) {
      try {
        return '${_db?.select(sql).first.values.first}';
      } catch (e) {
        return '查询失败($e)';
      }
    }

    final dirOk = () {
      try {
        final f = File('$path.writecheck-${DateTime.now().microsecondsSinceEpoch}');
        f.writeAsStringSync('x');
        f.deleteSync();
        return '可写';
      } catch (e) {
        return '不可写($e)';
      }
    }();

    // 决定性信息：在【本进程内】另开一条全新连接，能否真实写入。
    // 能写 → 原连接被污染，重开即可；不能写 → 本进程对该路径无写权限。
    final fresh = () {
      try {
        final d2 = sqlite3.open(path);
        d2.execute('BEGIN IMMEDIATE;');
        d2.execute(
          "INSERT INTO records (guid,type,updated_at,deleted,nonce,ciphertext) "
          "VALUES ('__probe2__','probe',0,1,x'00',x'00');",
        );
        d2.execute('ROLLBACK;');
        d2.dispose();
        return 'OK';
      } catch (e) {
        return 'FAIL($e)';
      }
    }();

    return '数据库写入失败\n'
        '路径: $path\n'
        '目录: $dirOk\n'
        '本进程新连接写入: $fresh\n'
        '进程: $pid\n'
        '${extra.isEmpty ? '' : '补充: $extra\n'}'
        'journal_mode: ${pragma('PRAGMA journal_mode')}\n'
        'query_only: ${pragma('PRAGMA query_only')}\n'
        'sqlite 版本: ${sqlite3.version.libVersion}\n'
        '写法：关掉程序后把该 .db 复制到别处备份，再重新打开。';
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

