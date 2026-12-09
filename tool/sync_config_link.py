#!/usr/bin/env python3
"""AccountsManager 云同步配置链接（amcfg://v1.…）参考实现。

依赖：pip install cryptography
运行：python sync_config_link.py    # 会跑内置测试向量自检

────────────────────────────────────────────────────────────────────
⚠️ 服务端通常**不该**包含这份代码。
   只有当服务端需要真正生成或解密配置链接时才用得上——而那需要主密码。
   如果只是想「把客户端生成好的密文存起来、给个短链」，服务端只做哑存储：
   收 blob、发 ID、按 ID 回吐，全程不碰密钥。见 README 的选型说明。
────────────────────────────────────────────────────────────────────
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import re
import sys
from typing import Any, Dict, Optional

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

# ── 协议常量（改动任意一个都会让已发出的链接失效）────────────────────
SCHEME_PREFIX = "amcfg://"
VERSION_TAG = "v1"
KDF_SALT = b"accounts-manager/kdf/v1"
KDF_ITERATIONS = 310_000
CONFIG_INFO = b"accounts-manager/config/v1"
AAD = b"accounts-manager/s3config/v1"
NONCE_BYTES = 12
TAG_BYTES = 16
MAX_LINK_LENGTH = 8192


class SyncConfigLinkError(Exception):
    """链接格式错误、被篡改，或主密码不匹配。"""


# ── 密钥派生 ────────────────────────────────────────────────────────
def derive_master(master_password: str) -> bytes:
    """master = PBKDF2-HMAC-SHA256(masterPassword, KDF_SALT, 310000, 32)"""
    return hashlib.pbkdf2_hmac(
        "sha256",
        master_password.encode("utf-8"),
        KDF_SALT,
        KDF_ITERATIONS,
        dklen=32,
    )


def derive_config_key(master: bytes) -> bytes:
    """k_config = HMAC-SHA256(master, CONFIG_INFO)，取全部 32 字节。"""
    return hmac.new(master, CONFIG_INFO, hashlib.sha256).digest()


# ── 编解码 ──────────────────────────────────────────────────────────
def _b64u_encode(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def _b64u_decode(text: str) -> bytes:
    padded = text + "=" * ((4 - len(text) % 4) % 4)
    return base64.urlsafe_b64decode(padded.encode("ascii"))


def encode_config_link(
    config: Dict[str, Any],
    config_key: bytes,
    nonce: Optional[bytes] = None,
) -> str:
    """把配置字典加密成一条链接。

    config 的键：e=Endpoint, r=Region, b=Bucket, a=AccessKey, s=SecretKey,
                 f=文件夹, p=是否路径寻址(bool)
    """
    plaintext = json.dumps(config, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    nonce = nonce if nonce is not None else os.urandom(NONCE_BYTES)
    if len(nonce) != NONCE_BYTES:
        raise ValueError(f"nonce 必须是 {NONCE_BYTES} 字节")

    # AESGCM.encrypt 返回 ciphertext||tag，正好是我们要的布局。
    ct_and_tag = AESGCM(config_key).encrypt(nonce, plaintext, AAD)
    return f"{SCHEME_PREFIX}{VERSION_TAG}.{_b64u_encode(nonce + ct_and_tag)}"


def extract_payload(text: str) -> str:
    """从整条链接 / 裸密文 / 带注释的 .txt 里抠出密文段。"""
    text = text.strip()
    if not text:
        raise SyncConfigLinkError("内容为空")
    if len(text) > MAX_LINK_LENGTH:
        raise SyncConfigLinkError("内容过长，不是配置链接")

    m = re.search(re.escape(SCHEME_PREFIX) + VERSION_TAG + r"\.([A-Za-z0-9_-]+)", text)
    if m:
        return m.group(1)
    if re.fullmatch(r"[A-Za-z0-9_-]{32,}", text):
        return text
    best = None
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if re.fullmatch(r"[A-Za-z0-9_-]{32,}", line):
            if best is None or len(line) > len(best):
                best = line
    if best:
        return best
    raise SyncConfigLinkError(f"没有找到配置链接：应当形如 {SCHEME_PREFIX}{VERSION_TAG}.xxxx")


def decode_config_link(link: str, config_key: bytes) -> Dict[str, Any]:
    """解密并返回配置字典。"""
    payload = extract_payload(link)
    try:
        blob = _b64u_decode(payload)
    except Exception as exc:  # noqa: BLE001
        raise SyncConfigLinkError("链接内容不是合法的 Base64，可能被截断") from exc

    if len(blob) < NONCE_BYTES + TAG_BYTES + 1:
        raise SyncConfigLinkError("链接内容太短，不像完整的配置链接")

    nonce = blob[:NONCE_BYTES]
    ct_and_tag = blob[NONCE_BYTES:]
    try:
        plaintext = AESGCM(config_key).decrypt(nonce, ct_and_tag, AAD)
    except InvalidTag as exc:
        raise SyncConfigLinkError("无法解密：这条链接不是用当前主密码加密的") from exc

    try:
        data = json.loads(plaintext.decode("utf-8"))
    except Exception as exc:  # noqa: BLE001
        raise SyncConfigLinkError("解密成功但内容格式不对") from exc
    if not isinstance(data, dict):
        raise SyncConfigLinkError("解密结果不是配置对象")
    return data


# ── 内置测试向量（与 Dart / Node 实现逐字节一致）────────────────────
_VECTOR = {
    "master_password": "CorrectHorse1!",
    "config_key_hex": "8fd39b65adf8ab13b6b29d45b23a0f2de5a47f3df729f71409140e279f57acb2",
    "nonce_hex": "00112233445566778899aabb",
    "plaintext": {
        "e": "https://s3.example.com:9000",
        "r": "us-east-1",
        "b": "accounts",
        "a": "AKIDEXAMPLE1234567890",
        "s": "SecretKeyExample0123456789abcdef",
        "f": "accounts_manager",
        "p": True,
    },
    "ciphertext_hex": (
        "75b3d3487f13b82a84aa09aa5476af71738813ac64a9aafc40d1b59e8565c571"
        "e704c5bbd0b3c1a663a60d28a3a30f41d122a97ea24ac7ad4365bda8c5599505"
        "78410f8a71149a99fa41ad75ac1080f31039d340cb701f24d294cbe72d7c0d29"
        "56ed3f872dfa0b69a7d92e8ca737dbd9d2a1d04fe8f25ef9770cfb511787366f"
        "1be1bd1e8f3f5f56528593fa9c6ff0466d50c3c5ad947a832c4c742124b457fb"
        "93f4195e88"
    ),
    "tag_hex": "8a7189442958251f26a6a31d3c388f14",
    "link_sha256": "d0444d3fc9f4bf17b168236de7e64ea7a8d3e288e55484d66b61416964d16dfe",
}


def _self_test() -> int:
    failures = []

    def check(name: str, ok: bool, detail: str = "") -> None:
        print(f"{'PASS' if ok else 'FAIL'}  {name}{('  ' + detail) if detail and not ok else ''}")
        if not ok:
            failures.append(name)

    v = _VECTOR
    master = derive_master(v["master_password"])
    key = derive_config_key(master)
    check("k_config", key.hex() == v["config_key_hex"], key.hex())

    link = encode_config_link(v["plaintext"], key, nonce=bytes.fromhex(v["nonce_hex"]))
    blob = _b64u_decode(link.split(".", 1)[1])
    ct = blob[NONCE_BYTES:-TAG_BYTES]
    tag = blob[-TAG_BYTES:]
    check("ciphertext", ct.hex() == v["ciphertext_hex"], ct.hex())
    check("tag", tag.hex() == v["tag_hex"], tag.hex())
    check("link_sha256", hashlib.sha256(link.encode()).hexdigest() == v["link_sha256"])

    back = decode_config_link(link, key)
    check("roundtrip", back == v["plaintext"], json.dumps(back, ensure_ascii=False))

    # 错误主密码必须失败
    wrong = derive_config_key(derive_master("WrongHorse1!!"))
    try:
        decode_config_link(link, wrong)
        check("wrong-password-rejected", False)
    except SyncConfigLinkError:
        check("wrong-password-rejected", True)

    # 篡改一个字符必须失败
    tampered = link[:-2] + ("A" if link[-2] != "A" else "B") + link[-1]
    try:
        decode_config_link(tampered, key)
        check("tamper-rejected", False)
    except SyncConfigLinkError:
        check("tamper-rejected", True)

    print(f"\nlink = {link}")
    if failures:
        print(f"\n{len(failures)} FAILED: {', '.join(failures)}")
        return 1
    print("\nALL MATCH")
    return 0


if __name__ == "__main__":
    sys.exit(_self_test())
