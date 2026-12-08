import 'package:accounts_manager/core/sync_config_link.dart';
import 'package:accounts_manager/core/vault_keys.dart';
import 'package:flutter_test/flutter_test.dart';

const _kSample = S3SyncConfig(
  endpoint: 'https://s3.example.com:9000',
  region: 'us-east-1',
  bucket: 'accounts',
  accessKey: 'AKIDEXAMPLE1234567890',
  secretKey: 'SecretKeyExample0123456789abcdef',
  folderBase: 'accounts_manager',
  usePathStyle: true,
);

void main() {
  // 单测把 PBKDF2 压到 1000 次，只为拿到一把稳定的密钥。
  late VaultKeys keys;
  late VaultKeys otherKeys;

  setUpAll(() async {
    keys = await VaultKeys.derive('CorrectHorse1!', iterations: 1000);
    otherKeys = await VaultKeys.derive('WrongHorse1!!', iterations: 1000);
  });

  test('加密后再解密，配置原样还原', () async {
    final link = await SyncConfigLink.encode(_kSample, keys.configKey);
    expect(link, startsWith('amcfg://v1.'));

    final back = await SyncConfigLink.decode(link, keys.configKey);
    expect(back.endpoint, _kSample.endpoint);
    expect(back.region, _kSample.region);
    expect(back.bucket, _kSample.bucket);
    expect(back.accessKey, _kSample.accessKey);
    expect(back.secretKey, _kSample.secretKey);
    expect(back.folderBase, _kSample.folderBase);
    expect(back.usePathStyle, isTrue);
  });

  test('usePathStyle=false 也能正确往返', () async {
    final cfg = S3SyncConfig(
      endpoint: _kSample.endpoint,
      region: _kSample.region,
      bucket: _kSample.bucket,
      accessKey: _kSample.accessKey,
      secretKey: _kSample.secretKey,
      folderBase: _kSample.folderBase,
      usePathStyle: false,
    );
    final link = await SyncConfigLink.encode(cfg, keys.configKey);
    expect((await SyncConfigLink.decode(link, keys.configKey)).usePathStyle, isFalse);
  });

  test('同一份配置每次生成的链接都不同（nonce 随机）', () async {
    final a = await SyncConfigLink.encode(_kSample, keys.configKey);
    final b = await SyncConfigLink.encode(_kSample, keys.configKey);
    expect(a, isNot(b));
    // 但都能解开。
    expect((await SyncConfigLink.decode(a, keys.configKey)).bucket, 'accounts');
    expect((await SyncConfigLink.decode(b, keys.configKey)).bucket, 'accounts');
  });

  test('主密码不同则解不开，且给出可读提示', () async {
    final link = await SyncConfigLink.encode(_kSample, keys.configKey);
    await expectLater(
      SyncConfigLink.decode(link, otherKeys.configKey),
      throwsA(isA<SyncConfigLinkException>().having(
        (e) => e.message,
        'message',
        contains('主密码'),
      )),
    );
  });

  test('密文被改动一个字符就会被 GCM 拒绝', () async {
    final link = await SyncConfigLink.encode(_kSample, keys.configKey);
    final prefix = 'amcfg://v1.';
    final body = link.substring(prefix.length);
    // 改动倒数第二个字符，必然落在 mac 上。
    final idx = body.length - 2;
    final mutated = body.substring(0, idx) +
        (body[idx] == 'A' ? 'B' : 'A') +
        body.substring(idx + 1);
    await expectLater(
      SyncConfigLink.decode('$prefix$mutated', keys.configKey),
      throwsA(isA<SyncConfigLinkException>()),
    );
  });

  test('截断的链接会报错而不是静默失败', () async {
    final link = await SyncConfigLink.encode(_kSample, keys.configKey);
    final truncated = link.substring(0, link.length - 40);
    await expectLater(
      SyncConfigLink.decode(truncated, keys.configKey),
      throwsA(isA<SyncConfigLinkException>()),
    );
  });

  test('能从 .txt 文件内容里抽出链接（跳过 # 注释行）', () async {
    final link = await SyncConfigLink.encode(_kSample, keys.configKey);
    final text = SyncConfigLink.toReadableFile(link);
    expect(SyncConfigLink.toReadableFile(link), contains(link));

    final back = await SyncConfigLink.decode(text, keys.configKey);
    expect(back.accessKey, _kSample.accessKey);
  });

  test('也接受只粘贴密文段', () async {
    final link = await SyncConfigLink.encode(_kSample, keys.configKey);
    final payload = link.substring('amcfg://v1.'.length);
    final back = await SyncConfigLink.decode('  $payload \n', keys.configKey);
    expect(back.secretKey, _kSample.secretKey);
  });

  test('空内容与无关文本给出明确错误', () async {
    await expectLater(
      SyncConfigLink.decode('   ', keys.configKey),
      throwsA(isA<SyncConfigLinkException>()),
    );
    await expectLater(
      SyncConfigLink.decode('这是一段普通文字，没有链接', keys.configKey),
      throwsA(isA<SyncConfigLinkException>().having(
        (e) => e.message,
        'message',
        contains('没有找到配置链接'),
      )),
    );
  });

  test('isBlank 只认四个必填项', () {
    const blank = S3SyncConfig(
      endpoint: '',
      region: '',
      bucket: '',
      accessKey: '',
      secretKey: '',
      folderBase: 'accounts_manager',
      usePathStyle: true,
    );
    expect(blank.isBlank, isTrue);
    expect(_kSample.isBlank, isFalse);
  });

  test('配置密钥与库密钥、云端密钥互不相同（域分离）', () async {
    final vault = await keys.vaultKey.extractBytes();
    final wire = await keys.wireKey.extractBytes();
    final config = await keys.configKey.extractBytes();
    expect(vault, isNot(wire));
    expect(vault, isNot(config));
    expect(wire, isNot(config));
  });
}
