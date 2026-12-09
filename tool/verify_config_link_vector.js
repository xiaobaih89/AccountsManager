// Independent cross-check: reproduce the config link with Node's built-in crypto
// and compare against the Dart-generated vector (tool/gen_config_link_vector.dart).
const crypto = require('crypto');

const MASTER = 'CorrectHorse1!';
const NONCE = Buffer.from('00112233445566778899aabb', 'hex');
const AAD = Buffer.from('accounts-manager/s3config/v1', 'utf8');

const PLAIN = JSON.stringify({
  e: 'https://s3.example.com:9000',
  r: 'us-east-1',
  b: 'accounts',
  a: 'AKIDEXAMPLE1234567890',
  s: 'SecretKeyExample0123456789abcdef',
  f: 'accounts_manager',
  p: true,
});

const master = crypto.pbkdf2Sync(
  Buffer.from(MASTER, 'utf8'),
  Buffer.from('accounts-manager/kdf/v1', 'utf8'),
  310000, 32, 'sha256');

const kConfig = crypto.createHmac('sha256', master)
  .update('accounts-manager/config/v1', 'utf8').digest();

const cipher = crypto.createCipheriv('aes-256-gcm', kConfig, NONCE);
cipher.setAAD(AAD);
const ct = Buffer.concat([cipher.update(Buffer.from(PLAIN, 'utf8')), cipher.final()]);
const tag = cipher.getAuthTag();

const payload = Buffer.concat([NONCE, ct, tag]).toString('base64url');
const link = 'amcfg://v1.' + payload;
const sha256 = (s) => crypto.createHash('sha256').update(s).digest('hex');

const EXPECT = {
  kConfig: '8fd39b65adf8ab13b6b29d45b23a0f2de5a47f3df729f71409140e279f57acb2',
  ct: '75b3d3487f13b82a84aa09aa5476af71738813ac64a9aafc40d1b59e8565c571e704c5bbd0b3c1a663a60d28a3a30f41d122a97ea24ac7ad4365bda8c559950578410f8a71149a99fa41ad75ac1080f31039d340cb701f24d294cbe72d7c0d2956ed3f872dfa0b69a7d92e8ca737dbd9d2a1d04fe8f25ef9770cfb511787366f1be1bd1e8f3f5f56528593fa9c6ff0466d50c3c5ad947a832c4c742124b457fb93f4195e88',
  tag: '8a7189442958251f26a6a31d3c388f14',
  linkSha256: 'd0444d3fc9f4bf17b168236de7e64ea7a8d3e288e55484d66b61416964d16dfe',
};

let ok = true;
const check = (name, got, want) => {
  const pass = got === want;
  if (!pass) ok = false;
  console.log((pass ? 'PASS  ' : 'FAIL  ') + name);
};

check('kConfig', kConfig.toString('hex'), EXPECT.kConfig);
check('ciphertext', ct.toString('hex'), EXPECT.ct);
check('tag', tag.toString('hex'), EXPECT.tag);

const dec = crypto.createDecipheriv('aes-256-gcm', kConfig, NONCE);
dec.setAAD(AAD);
dec.setAuthTag(tag);
const back = Buffer.concat([dec.update(ct), dec.final()]).toString('utf8');
check('decrypt-roundtrip', back, PLAIN);

console.log('link =', link);
console.log('linkSha256 =', sha256(link));
console.log(ok ? 'ALL MATCH' : 'MISMATCH');
process.exit(ok ? 0 : 1);
