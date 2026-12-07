import hashlib
import hmac


def v(pw, salt, it, dk):
    return hashlib.pbkdf2_hmac('sha256', pw.encode('utf-8'), salt.encode('utf-8'), it, dk).hex()


print("V1  'password'/'salt' it=1 dk=32     :", v('password', 'salt', 1, 32))
print("V2  'Passw0rd!test' kdfSalt it=4096  :", v('Passw0rd!test', 'accounts-manager/kdf/v1', 4096, 32))
print("V2b unicode 密码-> it=500 dk=32      :", v('Passw0rd!\u00e9\u4e2d', 'accounts-manager/kdf/v1', 500, 32))
print("V3  'abc'/'xyz' it=1000 dk=64        :", v('abc', 'xyz', 1000, 64))
print("V4  ''/'' it=2 dk=32                 :", v('', '', 2, 32))

pw = 'Test-Master-Pass-1!'
it = 1000
master = hashlib.pbkdf2_hmac('sha256', pw.encode('utf-8'), b'accounts-manager/kdf/v1', it, 32)


def exp(info, n):
    return hmac.new(master, info.encode('utf-8'), hashlib.sha256).digest()[:n]


print("VK  master:", master.hex())
print("VK  uid   :", exp('accounts-manager/uid/v1', 8).hex())
print("VK  vault :", exp('accounts-manager/vault/v1', 32).hex())
print("VK  wire  :", exp('accounts-manager/wire/v1', 32).hex())
