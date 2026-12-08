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
  ct: '75b3d3487f13b82a84aa09aa5476b432739502ac66bba7f01d9cb990856dcd75e315cbb580e3d9be34a05360a7b10818cd31a770e20adfb50067bda4df428f02294f01c9320c82faf043a074b1098cee0c30a743ca771e27d39bcaee3f72037807f527f61bfc1a7eb6e600909b0ac2d5cfbdd91ae9f15ffe760ffa5e16df356e1ce0be5a81311b124a9dd0f89c63ea5d7757eff7a19b75852e5b242f2ae605e3ddf21e4e9054',
  tag: '2764cf6b0568ac0a0f37af9f2a4985ab',
  linkSha256: 'PLACEHOLDER',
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
