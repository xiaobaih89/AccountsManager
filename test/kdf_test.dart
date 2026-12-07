import 'dart:convert';

import 'package:accounts_manager/core/kdf.dart';
import 'package:accounts_manager/core/vault_keys.dart';
import 'package:flutter_test/flutter_test.dart';

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  group('pbkdf2HmacSha256 与独立参考实现（Python hashlib）一致', () {
    test('V1 单块 / 1 次迭代', () {
      expect(
        _hex(pbkdf2HmacSha256(
          password: utf8.encode('password'),
          salt: utf8.encode('salt'),
          iterations: 1,
          dkLen: 32,
        )),
        '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
      );
    });

    test('V2 4096 次迭代', () {
      expect(
        _hex(pbkdf2HmacSha256(
          password: utf8.encode('Passw0rd!test'),
          salt: utf8.encode('accounts-manager/kdf/v1'),
          iterations: 4096,
          dkLen: 32,
        )),
        'afc235cfe02c74d3e1d2bd9cd05a971bbed5ea8dde5929b7f59e78c778282345',
      );
    });

    test('V2b 非 ASCII 主密码按 UTF-8 处理', () {
      expect(
        _hex(pbkdf2HmacSha256(
          password: utf8.encode('Passw0rd!é中'),
          salt: utf8.encode('accounts-manager/kdf/v1'),
          iterations: 500,
          dkLen: 32,
        )),
        'ddcb507d8b221a694a766faf81c9a6d9d82714487009ee78e442a81ae957caf1',
      );
    });

    test('V3 双块输出（dkLen 64）', () {
      expect(
        _hex(pbkdf2HmacSha256(
          password: utf8.encode('abc'),
          salt: utf8.encode('xyz'),
          iterations: 1000,
          dkLen: 64,
        )),
        'cd72c4b45725e0bec9d1e1beab21411b0e2ad15929e70af9c41ada5622d18d62'
        'bd9f7521d02f791833590cf9c74505ab172abad06d456609295a4217dc972b84',
      );
    });

    test('V4 空口令空盐', () {
      expect(
        _hex(pbkdf2HmacSha256(
          password: const <int>[],
          salt: const <int>[],
          iterations: 2,
          dkLen: 32,
        )),
        '97398411d6aea43a77acef92226ab8278d4db0668bd1d7a76a725f7680ac45c5',
      );
    });

    test('参数非法时抛 ArgumentError', () {
      expect(() => pbkdf2HmacSha256(password: const [], salt: const [], iterations: 0, dkLen: 32),
          throwsArgumentError);
      expect(() => pbkdf2HmacSha256(password: const [], salt: const [], iterations: 1, dkLen: 0),
          throwsArgumentError);
    });
  });

  group('VaultKeys', () {
    test('锁定向量：uid / vaultKey / wireKey 与独立实现一致', () async {
      final keys = await VaultKeys.derive('Test-Master-Pass-1!', iterations: 1000);
      expect(keys.uid, '63d0c5febfc45938');
      expect(
        _hex(await keys.vaultKey.extractBytes()),
        '241e8c1c8e066b94f309faa92078f67461e3391f05b982b5718d2c26eb0f352e',
      );
      expect(
        _hex(await keys.wireKey.extractBytes()),
        '75a171f8666a9d647acdd82f893a82a9661c9593f0da9e28809691a520eb7b9a',
      );
    });

    test('同一主密码派生结果稳定', () async {
      final a = await VaultKeys.derive('Deterministic-Pass-9!', iterations: 500);
      final b = await VaultKeys.derive('Deterministic-Pass-9!', iterations: 500);
      expect(a.uid, b.uid);
      expect(_hex(await a.vaultKey.extractBytes()), _hex(await b.vaultKey.extractBytes()));
      expect(_hex(await a.wireKey.extractBytes()), _hex(await b.wireKey.extractBytes()));
    });

    test('差一个字符则 uid 与密钥全变', () async {
      final a = await VaultKeys.derive('Deterministic-Pass-9!', iterations: 500);
      final b = await VaultKeys.derive('Deterministic-Pass-9?', iterations: 500);
      expect(a.uid, isNot(b.uid));
      expect(_hex(await a.vaultKey.extractBytes()), isNot(_hex(await b.vaultKey.extractBytes())));
      expect(_hex(await a.wireKey.extractBytes()), isNot(_hex(await b.wireKey.extractBytes())));
    });

    test('密钥分离：vaultKey 与 wireKey 不同', () async {
      final k = await VaultKeys.derive('Separation-Check-7!', iterations: 500);
      expect(_hex(await k.vaultKey.extractBytes()), isNot(_hex(await k.wireKey.extractBytes())));
    });

    test('uid 为 16 位小写十六进制', () async {
      final k = await VaultKeys.derive('Format-Check-3!', iterations: 500);
      expect(k.uid, matches(RegExp(r'^[0-9a-f]{16}$')));
    });
  });
}
