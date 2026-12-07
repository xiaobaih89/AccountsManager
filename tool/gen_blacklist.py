"""由 SecLists 10k 常见口令生成 lib/core/password_blacklist.dart 的条目部分。

用法：
    python tool/gen_blacklist.py tool/10k-most-common.txt > /dev/null

注意：生成结果已提交到仓库，正常构建不需要再跑本脚本。
"""
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else 'tool/10k-most-common.txt'
OUT = 'lib/core/password_blacklist.dart'
LIMIT = 5000


def dart_escape(s: str) -> str:
    out = []
    for ch in s:
        if ch in ('\\', '"', "'"):
            out.append('\\' + ch)
        elif ch == '$':
            out.append('\\$')
        else:
            out.append(ch)
    return ''.join(out)


def main() -> None:
    seen = set()
    entries = []
    with open(SRC, encoding='utf-8', errors='ignore') as f:
        for line in f:
            w = line.strip()
            if not w or len(w) > 32:
                continue
            if not all(0x20 <= ord(c) <= 0x7E for c in w):
                continue
            key = w.lower()
            if key in seen:
                continue
            seen.add(key)
            entries.append(key)
            if len(entries) >= LIMIT:
                break

    lines = []
    lines.append('// 由 tool/gen_blacklist.py 生成，请勿手工编辑。')
    lines.append('// 数据来源：SecLists 10k-most-common.txt（前 %d 条，去重、小写化）。' % len(entries))
    lines.append('//')
    lines.append('// 用途：阻止用户选一个「看起来满足复杂度要求、实际秒破」的主密码。')
    lines.append('// 复杂度规则只能挡住最烂的口令，黑名单才是真正的防线。')
    lines.append('')
    lines.append('/// 常见弱口令（小写形式）。')
    lines.append('const Set<String> kCommonPasswords = <String>{')
    for i in range(0, len(entries), 6):
        chunk = entries[i:i + 6]
        lines.append("  '" + "', '".join(dart_escape(c) for c in chunk) + "',")
    lines.append('};')
    lines.append('')

    with open(OUT, 'w', encoding='utf-8', newline='\n') as f:
        f.write('\n'.join(lines))
    print('wrote %s with %d entries' % (OUT, len(entries)))


if __name__ == '__main__':
    main()
