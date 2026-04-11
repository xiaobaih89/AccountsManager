import 'dart:math';

/// 随机密码选项（默认仅数字；勾选后保证至少含 1 个对应类型字符）。
class PasswordGenOptions {
  PasswordGenOptions({
    this.length = 8,
    this.includeDigits = true,
    this.includeLetters = false,
    this.includeUppercase = false,
    this.includeSpecial = false,
    this.replaceAmbiguous = false,
  });

  int length;
  bool includeDigits;
  bool includeLetters;
  bool includeUppercase;
  bool includeSpecial;
  bool replaceAmbiguous;
}

const _lower = 'abcdefghijkmnopqrstuvwxyz';
const _upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
const _digit = '0123456789';

/// 键盘可直接输入的常见符号（精简集）
const _special = r'!@#$%^&*()-_=+[]{};:,.?/~';

String _applyAmbiguousMap(String s) {
  return s.split('').map((c) {
    switch (c) {
      case 'O':
      case 'o':
        return '0';
      case 'I':
        return '1';
      case 'l':
        return '1';
      case 'S':
        return '5';
      case 'Z':
      case 'z':
        return '2';
      default:
        return c;
    }
  }).join();
}

/// 按选项生成密码；至少包含每种已勾选类型中的 1 个字符。
String generatePassword(PasswordGenOptions o) {
  final rnd = Random.secure();
  final pools = <String>[];
  if (o.includeDigits) pools.add(_digit);
  if (o.includeLetters) pools.add(_lower);
  if (o.includeUppercase) pools.add(_upper);
  if (o.includeSpecial) pools.add(_special);
  if (pools.isEmpty) {
    pools.add(_digit);
  }

  final chars = <String>[];
  for (final p in pools) {
    chars.add(p[rnd.nextInt(p.length)]);
  }

  final all = pools.join();
  while (chars.length < o.length) {
    chars.add(all[rnd.nextInt(all.length)]);
  }

  if (chars.length > o.length) {
    chars.shuffle(rnd);
    while (chars.length > o.length) {
      chars.removeAt(rnd.nextInt(chars.length));
    }
  } else {
    while (chars.length < o.length) {
      chars.add(all[rnd.nextInt(all.length)]);
    }
    chars.shuffle(rnd);
  }

  var out = chars.join();
  if (o.replaceAmbiguous) {
    out = _applyAmbiguousMap(out);
  }
  return out;
}
