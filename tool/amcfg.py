#!/usr/bin/env python3
"""amcfg.py — 生成 AccountsManager 云同步配置链接（amcfg://v1.…）

一条命令直接把 S3 连接信息加密成链接，在另一台设备的
「设置 → 云同步 → 从链接导入」里粘贴即可，免去手抄 AccessKey/SecretKey。

    pip install cryptography
    # Arch: sudo pacman -S python-cryptography

基本用法
--------
    python amcfg.py \\
        --endpoint https://s3.example.com:9000 \\
        --region us-east-1 \\
        --bucket accounts \\
        --access-key AKID... \\
        --secret-key Secret...

回车后提示输入主密码（必须与目标设备上保险库的主密码**完全一致**）。

--region 是**必填**，没有默认值：AWS / 腾讯云 COS / 阿里云 OSS / MinIO 各不相同，
猜错只会在同步时收到 401/403，不如一开始就要求写清楚。

        AWS S3      us-east-1 / ap-southeast-1 / ap-northeast-1 ...
        腾讯云 COS  ap-guangzhou / ap-shanghai / ap-beijing ...
        阿里云 OSS  cn-hangzhou / cn-shanghai / cn-beijing ...
        MinIO       任意非空占位，通常 us-east-1

其他参数
--------
    --folder accounts_manager  对象根文件夹，默认 accounts_manager
    --virtual-hosted           使用虚拟主机寻址（默认路径寻址 path-style）
    --out config.txt           同时存一份 .txt
    --quiet                    只输出链接（脚本调用友好）

非交互 / 自动化
--------------
    echo '主密码' | python amcfg.py ... --password-stdin
    AMCFG_PASSWORD='主密码' python amcfg.py ... --password-env AMCFG_PASSWORD
    （注意：不要用命令行参数直接传主密码，会留在 shell 历史和 ps 里）

反查 / 自检
-----------
    python amcfg.py --decode 'amcfg://v1.xxx'   解密检查一条链接
    python amcfg.py --decode @config.txt        从文件读
    python amcfg.py --self-test                 验证本机实现是否与客户端一致
"""

from __future__ import annotations

import argparse
import base64
import getpass
import hashlib
import hmac
import json
import os
import re
import sys
from typing import Any, Dict, Optional

try:
    from cryptography.exceptions import InvalidTag
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
except ModuleNotFoundError:  # pragma: no cover
    sys.stderr.write(
        "缺少依赖 cryptography。安装方式：\n"
        "  pip install cryptography\n"
        "  # Arch Linux: sudo pacman -S python-cryptography\n"
        "  # Debian/Ubuntu: sudo apt install python3-cryptography\n"
    )
    raise SystemExit(2)

# ── 协议常量：改动任意一个都会让已发出的链接失效 ──────────────────────
SCHEME_PREFIX = "amcfg://"
VERSION_TAG = "v1"
KDF_SALT = b"accounts-manager/kdf/v1"
KDF_ITERATIONS = 310_000
CONFIG_INFO = b"accounts-manager/config/v1"
AAD = b"accounts-manager/s3config/v1"
NONCE_BYTES = 12
TAG_BYTES = 16
MAX_LINK_LENGTH = 8192

DEFAULT_FOLDER = "accounts_manager"


class LinkError(Exception):
    pass


# ── 密钥派生 ────────────────────────────────────────────────────────
def derive_master(master_password: str) -> bytes:
    """master = PBKDF2-HMAC-SHA256(主密码, 'accounts-manager/kdf/v1', 310000, 32B)"""
    return hashlib.pbkdf2_hmac(
        "sha256",
        master_password.encode("utf-8"),
        KDF_SALT,
        KDF_ITERATIONS,
        dklen=32,
    )


def derive_config_key(master: bytes) -> bytes:
    """k_config = HMAC-SHA256(master, 'accounts-manager/config/v1')"""
    return hmac.new(master, CONFIG_INFO, hashlib.sha256).digest()


# ── 编解码 ──────────────────────────────────────────────────────────
def _b64u_encode(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def _b64u_decode(text: str) -> bytes:
    return base64.urlsafe_b64decode((text + "=" * ((4 - len(text) % 4) % 4)).encode("ascii"))


def encode_config_link(config: Dict[str, Any], config_key: bytes) -> str:
    plaintext = json.dumps(config, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    nonce = os.urandom(NONCE_BYTES)
    ct_and_tag = AESGCM(config_key).encrypt(nonce, plaintext, AAD)
    return f"{SCHEME_PREFIX}{VERSION_TAG}.{_b64u_encode(nonce + ct_and_tag)}"


def extract_payload(text: str) -> str:
    text = text.strip()
    if not text:
        raise LinkError("内容为空")
    if len(text) > MAX_LINK_LENGTH:
        raise LinkError("内容过长，不是配置链接")

    m = re.search(re.escape(SCHEME_PREFIX) + VERSION_TAG + r"\.([A-Za-z0-9_-]+)", text)
    if m:
        return m.group(1)
    if re.fullmatch(r"[A-Za-z0-9_-]{32,}", text):
        return text

    best: Optional[str] = None
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if re.fullmatch(r"[A-Za-z0-9_-]{32,}", line) and (best is None or len(line) > len(best)):
            best = line
    if best:
        return best
    raise LinkError(f"没有找到配置链接：应当形如 {SCHEME_PREFIX}{VERSION_TAG}.xxxx")


def decode_config_link(link: str, config_key: bytes) -> Dict[str, Any]:
    payload = extract_payload(link)
    try:
        blob = _b64u_decode(payload)
    except Exception as exc:  # noqa: BLE001
        raise LinkError("链接内容不是合法 Base64，可能被截断") from exc
    if len(blob) < NONCE_BYTES + TAG_BYTES + 1:
        raise LinkError("链接内容太短，不像完整链接")
    try:
        plaintext = AESGCM(config_key).decrypt(blob[:NONCE_BYTES], blob[NONCE_BYTES:], AAD)
    except InvalidTag as exc:
        raise LinkError("无法解密：主密码与该链接不匹配（或链接被篡改）") from exc
    try:
        data = json.loads(plaintext.decode("utf-8"))
    except Exception as exc:  # noqa: BLE001
        raise LinkError("解密成功但内容格式不对") from exc
    if not isinstance(data, dict):
        raise LinkError("解密结果不是配置对象")
    return data


def to_readable_file(link: str) -> str:
    return (
        "# AccountsManager 云同步配置（已加密）\n"
        "#\n"
        "# 用保险库主密码加密，只含云同步连接信息，不含账号数据。\n"
        "# 导入：设置 → 云同步 → 从链接导入，粘贴下面这一行，或直接选择本文件。\n"
        "# 主密码不同则无法解密——文件泄露不等于凭据泄露，但请勿公开。\n"
        "#\n"
        f"{link}\n"
    )


# ── 参数校验 ────────────────────────────────────────────────────────
def normalize_endpoint(raw: str, bucket: str) -> str:
    ep = raw.strip()
    while ep.endswith("/"):
        ep = ep[:-1]
    if not ep:
        raise LinkError("--endpoint 不能为空")
    low = ep.lower()
    if low.startswith("http://"):
        raise LinkError("Endpoint 必须以 https:// 开头：http 会明文暴露 AccessKeyId 与请求签名")
    if not low.startswith("https://"):
        raise LinkError("Endpoint 必须以 https:// 开头")
    host = ep[len("https://"):].split("/")[0].lower()
    # 常见错误：把「虚拟主机地址」整段粘进了 Endpoint。只做提示、不阻断——
    # 桶名恰好等于服务前缀时（如桶名 s3 + https://s3.amazonaws.com）这是合法配置。
    if bucket and host.startswith(bucket.strip().lower() + "."):
        sys.stderr.write(
            f"⚠️  警告：Endpoint 主机名以 '{bucket}.' 开头，看起来把 Bucket 写进了 Endpoint。\n"
            f"    若这是虚拟主机地址（xxx.s3.region.amazonaws.com），Endpoint 应只填服务根：\n"
            f"    https://s3.{'<region>'}.amazonaws.com\n"
            f"    若桶名本身就等于服务前缀（如桶名 s3），忽略此警告。\n"
        )
    return ep


def read_password(args: argparse.Namespace, confirm: bool) -> str:
    if args.password_stdin:
        data = sys.stdin.readline()
        pw = data.rstrip("\r\n")
        if not pw:
            raise LinkError("从 stdin 读到的主密码为空")
        return pw
    if args.password_env:
        pw = os.environ.get(args.password_env, "")
        if not pw:
            raise LinkError(f"环境变量 {args.password_env} 为空或未设置")
        return pw

    # 没有终端时绝不能让 getpass 卡死（cron / systemd / CI 会永久挂起）。
    if not sys.stdin.isatty():
        raise LinkError(
            "当前不是交互终端，无法弹出密码输入框。请改用：\n"
            "  echo '主密码' | python amcfg.py ... --password-stdin\n"
            "  或  AMCFG_PASSWORD='主密码' python amcfg.py ... --password-env AMCFG_PASSWORD"
        )

    pw = getpass.getpass("主密码（与目标设备保险库一致）: ")
    if not pw:
        raise LinkError("主密码为空")
    if confirm:
        again = getpass.getpass("再输入一次确认: ")
        if again != pw:
            raise LinkError("两次输入不一致")
    return pw


def mask(secret: str, head: int = 4, tail: int = 4) -> str:
    if not secret:
        return "(空)"
    if head <= 0 and tail <= 0:
        return f"(已隐藏，{len(secret)} 字符)"
    if len(secret) <= head + tail:
        return "*" * len(secret)
    return f"{secret[:head]}…{secret[-tail:]}（{len(secret)} 字符）"


# ── 子命令 ──────────────────────────────────────────────────────────
def cmd_generate(args: argparse.Namespace) -> int:
    endpoint = normalize_endpoint(args.endpoint, (args.bucket or "").strip())
    bucket = args.bucket.strip()
    if not bucket:
        raise LinkError("--bucket 不能为空")
    if "/" in bucket:
        raise LinkError("--bucket 只填桶名，不要带斜杠")

    access_key = (args.access_key or "").strip()
    secret_key = (args.secret_key or "").strip()
    if not access_key:
        access_key = input("AccessKeyId: ").strip()
    if not secret_key:
        secret_key = getpass.getpass("SecretAccessKey: ").strip()
    if not access_key or not secret_key:
        raise LinkError("AccessKey / SecretKey 不能为空")

    region = (args.region or "").strip()
    if not region:
        raise LinkError(
            "--region 必须显式指定（没有默认值）。常见取值：\n"
            "  AWS S3       us-east-1 / ap-southeast-1 / ap-northeast-1\n"
            "  腾讯云 COS   ap-guangzhou / ap-shanghai / ap-beijing\n"
            "  阿里云 OSS   cn-hangzhou / cn-shanghai / cn-beijing\n"
            "  MinIO        任意非空占位，通常 us-east-1"
        )

    config = {
        "e": endpoint,
        "r": region,
        "b": bucket,
        "a": access_key,
        "s": secret_key,
        "f": (args.folder or DEFAULT_FOLDER).strip() or DEFAULT_FOLDER,
        "p": not args.virtual_hosted,
    }

    password = read_password(args, confirm=not (args.password_stdin or args.password_env))
    key = derive_config_key(derive_master(password))

    if not args.quiet:
        print(f"· 派生完成：k_config = {key.hex()[:16]}…", file=sys.stderr)

    link = encode_config_link(config, key)

    # 立即回解一次，避免把打错主密码的链接发出去。
    if decode_config_link(link, key) != config:
        raise LinkError("内部自检失败：生成的链接无法回解")

    if args.out:
        path = args.out
        if not path.lower().endswith(".txt"):
            path += ".txt"
        with open(path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(to_readable_file(link))
        if not args.quiet:
            print(f"· 已保存：{os.path.abspath(path)}", file=sys.stderr)

    if args.quiet:
        print(link)
        return 0

    print()
    print("云同步配置")
    print(f"  Endpoint : {endpoint}")
    print(f"  Region   : {region}")
    print(f"  Bucket   : {bucket}")
    print(f"  文件夹   : {config['f']}")
    print(f"  寻址     : {'虚拟主机' if args.virtual_hosted else '路径 Path-Style'}")
    print(f"  AK       : {mask(access_key)}")
    print(f"  SK       : {mask(secret_key, 0, 0)}")
    print()
    print("配置链接（复制整行）：")
    print()
    print(link)
    print()
    print(f"长度 {len(link)} 字符")
    print()
    print("下一步：")
    print("  1. 另一台设备先用**同一个主密码**新建/解锁保险库")
    print("  2. 设置 → 云同步 → 从链接导入，粘贴上面的链接")
    print("  3. 点「测试云同步配置」确认连通")
    print()
    print("⚠️ 链接内含加密后的云同步凭据。别发到公开群组，导入后把消息删掉。")
    return 0


def cmd_decode(args: argparse.Namespace) -> int:
    raw = args.decode
    if raw.startswith("@"):
        path = raw[1:]
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                raw = fh.read()
        except OSError as exc:
            raise LinkError(f"读不到文件 {path}: {exc}") from exc

    password = read_password(args, confirm=False)
    key = derive_config_key(derive_master(password))
    cfg = decode_config_link(raw, key)

    if args.quiet:
        print(json.dumps(cfg, ensure_ascii=False, indent=2))
        return 0

    print("解密成功：")
    print(f"  Endpoint : {cfg.get('e', '')}")
    print(f"  Region   : {cfg.get('r', '')}")
    print(f"  Bucket   : {cfg.get('b', '')}")
    print(f"  文件夹   : {cfg.get('f', DEFAULT_FOLDER)}")
    print(f"  寻址     : {'路径 Path-Style' if cfg.get('p') is not False else '虚拟主机'}")
    print(f"  AK       : {mask(str(cfg.get('a', '')))}")
    print(f"  SK       : {mask(str(cfg.get('s', '')), 0, 0)}")
    return 0


# ── 内置向量自检 ────────────────────────────────────────────────────
_VECTOR = {
    "master_password": "CorrectHorse1!",
    "config_key_hex": "8fd39b65adf8ab13b6b29d45b23a0f2de5a47f3df729f71409140e279f57acb2",
    "link_sha256": "09a5b7277d71b253d9334f00799cd18c93fde2429a0d1e4bc5f7d55c18df9735",
}


def cmd_self_test(_: argparse.Namespace) -> int:
    master = derive_master(_VECTOR["master_password"])
    key = derive_config_key(master)
    ok = key.hex() == _VECTOR["config_key_hex"]
    print(f"{'PASS' if ok else 'FAIL'}  k_config 派生")

    cfg = {
        "e": "https://s3.example.com:9000",
        "r": "us-east-1",
        "b": "accounts",
        "a": "AKIDEXAMPLE1234567890",
        "s": "SecretKeyExample0123456789abcdef",
        "f": "accounts_manager",
        "p": True,
    }
    # 固定 nonce 才能复现固定链接
    nonce = bytes.fromhex("00112233445566778899aabb")
    plaintext = json.dumps(cfg, separators=(",", ":")).encode("utf-8")
    blob = nonce + AESGCM(key).encrypt(nonce, plaintext, AAD)
    link = f"{SCHEME_PREFIX}{VERSION_TAG}.{_b64u_encode(blob)}"
    link_ok = hashlib.sha256(link.encode()).hexdigest() == _VECTOR["link_sha256"]
    print(f"{'PASS' if link_ok else 'FAIL'}  链接与客户端逐字节一致")

    print(f"{'PASS' if decode_config_link(link, key) == cfg else 'FAIL'}  回解")
    return 0 if (ok and link_ok) else 1


# ── CLI ─────────────────────────────────────────────────────────────
def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="amcfg.py",
        description="生成 / 检查 AccountsManager 云同步配置链接（amcfg://v1.…）",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__.split("基本用法")[1] if "基本用法" in __doc__ else None,
    )
    p.add_argument("--endpoint", help="S3 服务根地址，必须 https://，不要带 bucket")
    p.add_argument("--bucket", help="桶名，例如 accounts")
    p.add_argument("--access-key", help="AccessKeyId（不填则提示输入）")
    p.add_argument("--secret-key", help="SecretAccessKey（不填则提示输入）")
    p.add_argument("--region", default="", help="地域，必填，例如 us-east-1 / ap-guangzhou / cn-hangzhou")
    p.add_argument("--folder", default=DEFAULT_FOLDER, help=f"对象根文件夹，默认 {DEFAULT_FOLDER}")
    p.add_argument("--virtual-hosted", action="store_true", help="使用虚拟主机寻址（默认 path-style）")
    p.add_argument("--out", metavar="FILE", help="同时保存一份 .txt")
    p.add_argument("--quiet", action="store_true", help="只输出链接")

    p.add_argument("--password-stdin", action="store_true", help="从 stdin 读主密码")
    p.add_argument("--password-env", metavar="VAR", help="从环境变量读主密码")

    p.add_argument("--decode", metavar="LINK", help="解密一条链接（@文件路径 可从文件读）")
    p.add_argument("--self-test", action="store_true", help="验证本机实现与客户端一致")
    return p


def main(argv: Optional[list] = None) -> int:
    # Windows 控制台默认 GBK，中文提示会乱码；强制 UTF-8。
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8")  # type: ignore[attr-defined]
        except (AttributeError, OSError):
            pass

    parser = build_parser()
    args = parser.parse_args(argv)

    if args.self_test:
        return cmd_self_test(args)
    if args.decode:
        return cmd_decode(args)
    if not args.endpoint or not args.bucket:
        parser.error("需要 --endpoint、--region 和 --bucket（或用 --decode / --self-test）")
    return cmd_generate(args)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except LinkError as exc:
        sys.stderr.write(f"错误：{exc}\n")
        sys.exit(1)
    except KeyboardInterrupt:
        sys.stderr.write("\n已取消\n")
        sys.exit(130)
