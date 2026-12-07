import 'password_blacklist.dart';

/// 规则的强制程度。
enum PasswordRuleLevel {
  /// 不通过则不能提交。
  required,

  /// 仅提示，不阻断。
  advisory,
}

class PasswordRule {
  const PasswordRule(
    this.label,
    this.passed, {
    this.level = PasswordRuleLevel.required,
  });

  final String label;
  final bool passed;
  final PasswordRuleLevel level;
}

class PasswordEvaluation {
  const PasswordEvaluation({required this.rules, required this.score});

  final List<PasswordRule> rules;

  /// 0–4。
  final int score;

  /// 所有 [PasswordRuleLevel.required] 规则均通过。
  bool get isValid => rules
      .where((r) => r.level == PasswordRuleLevel.required)
      .every((r) => r.passed);

  /// 未通过的第一条强制规则（用于错误提示）。
  PasswordRule? get firstFailure => rules
      .where((r) => r.level == PasswordRuleLevel.required && !r.passed)
      .cast<PasswordRule?>()
      .firstWhere((r) => true, orElse: () => null);

  String get strengthLabel => const ['很弱', '弱', '一般', '强', '很强'][score];
}

/// 主密码策略。
///
/// 为什么是「长度 + 黑名单」而不是靠组合规则：NIST SP 800-63B §5.1.1.2 明确
/// 不建议用组合规则，因为它会催生 `Password1!` 这类高度可预测的口令，账面熵
/// 远高于实际熵。组合规则在这里只作为最低门槛保留，真正起作用的是
/// [minLength] 与 [isCommonPassword]。
class PasswordPolicy {
  /// 硬性下限。10 位是对本项目「纯 Dart PBKDF2 310000 次」这一成本的折中：
  /// 再加长会显著恶化手机输入体验，而熵的收益不如把用户从字典口令里推出去。
  static const int minLength = 10;

  /// 建议长度（达到则提示「强度足够」）。
  static const int recommendedLength = 14;

  static const int maxLength = 128;

  /// 与本应用的强相关词，命中则提示换个不相关的密码。
  static const List<String> _appWords = ['accountsmanager', 'accounts', 'manager', '账号管理器'];

  static final RegExp _lower = RegExp(r'[a-z]');
  static final RegExp _upper = RegExp(r'[A-Z]');
  static final RegExp _digit = RegExp(r'[0-9]');
  // 特殊字符：非字母、非数字、非空白之外的一切（含空格与中文标点）
  static final RegExp _special = RegExp(r'[^A-Za-z0-9]');

  static PasswordEvaluation evaluate(String password, {String? confirm}) {
    final len = password.length;
    final hasLower = _lower.hasMatch(password);
    final hasUpper = _upper.hasMatch(password);
    final hasDigit = _digit.hasMatch(password);
    final hasSpecial = _special.hasMatch(password);
    final variety = [hasLower, hasUpper, hasDigit, hasSpecial].where((e) => e).length;

    final common = isCommonPassword(password);
    final sequence = hasWeakPattern(password);
    final appWord = _containsAppWord(password);

    final rules = <PasswordRule>[
      PasswordRule('至少 $minLength 个字符（当前 $len 个）', len >= minLength),
      PasswordRule('不超过 $maxLength 个字符', len <= maxLength),
      PasswordRule('包含小写字母', hasLower),
      PasswordRule('包含大写字母', hasUpper),
      PasswordRule('包含数字', hasDigit),
      PasswordRule('包含特殊字符（符号或空格）', hasSpecial),
      PasswordRule('不是常见弱口令', !common),
      PasswordRule('没有连续的递增/递减或重复字符', !sequence, level: PasswordRuleLevel.advisory),
      PasswordRule('没有包含应用本身的名字', !appWord, level: PasswordRuleLevel.advisory),
      PasswordRule('长度达到 $recommendedLength 位以上', len >= recommendedLength,
          level: PasswordRuleLevel.advisory),
      if (confirm != null) PasswordRule('两次输入一致', confirm == password),
    ];

    var score = 0;
    if (len >= minLength) score = 1;
    if (len >= recommendedLength) score = 2;
    if (variety == 4) score = 3;
    if (variety == 4 && len >= 12 && !common && !sequence) score = 4;
    if (common) score = score > 1 ? 1 : score;
    if (len < minLength) score = 0;

    return PasswordEvaluation(rules: rules, score: score);
  }

  /// 是否命中常见弱口令（含 leet 替换、去掉尾部数字/符号等变形）。
  static bool isCommonPassword(String password) {
    if (password.isEmpty) return true;
    for (final candidate in _candidates(password)) {
      if (kCommonPasswords.contains(candidate)) return true;
      // 纯数字且长度 >= 6：绝大多数是弱口令，即使不在表里也拦。
      if (candidate.length >= 6 && RegExp(r'^\d+$').hasMatch(candidate)) return true;
    }
    return false;
  }

  /// 递进生成候选归一化形式，覆盖 `P@ssw0rd!`、`password2024`、`letmein123A!`
  /// 这类「加料」变形：闭包式展开 去符号 / leet 还原 / 去尾部数字 / 去尾部字符。
  static Iterable<String> _candidates(String input) sync* {
    final seen = <String>{};
    var frontier = <String>[input.toLowerCase()];

    for (var depth = 0; depth < 5 && frontier.isNotEmpty; depth++) {
      final next = <String>[];
      for (final s in frontier) {
        if (s.isEmpty || !seen.add(s)) continue;
        yield s;
        next.addAll(_normalizeOnce(s));
      }
      frontier = next;
    }
  }

  static List<String> _normalizeOnce(String s) {
    final out = <String>[];
    final alnum = s.replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (alnum.isNotEmpty && alnum != s) out.add(alnum);

    final deleet = _deleet(s);
    if (deleet != s) out.add(deleet);

    final noTrailingDigits = s.replaceFirst(RegExp(r'[0-9]+$'), '');
    if (noTrailingDigits.isNotEmpty && noTrailingDigits != s) out.add(noTrailingDigits);

    final noTrailingSymbols = s.replaceFirst(RegExp(r'[^a-z0-9]+$'), '');
    if (noTrailingSymbols.isNotEmpty && noTrailingSymbols != s) out.add(noTrailingSymbols);

    // 去掉尾部一个字符（处理 `letmein123A!` 这类「明文弱口令 + 装饰后缀」）。
    if (s.length > 6) out.add(s.substring(0, s.length - 1));

    return out;
  }

  static const Map<String, String> _leetMap = {
    '0': 'o',
    '1': 'i',
    '3': 'e',
    '4': 'a',
    '5': 's',
    '7': 't',
    '8': 'b',
    '9': 'g',
    '@': 'a',
    r'$': 's',
    '!': 'i',
    '|': 'i',
  };

  static String _deleet(String s) {
    final buf = StringBuffer();
    for (final ch in s.split('')) {
      buf.write(_leetMap[ch] ?? ch);
    }
    return buf.toString();
  }

  /// 4 位以上的重复字符、递增/递减序列、常见键盘走位。
  static bool hasWeakPattern(String password) {
    final s = password.toLowerCase();
    if (RegExp(r'(.)\1{3,}').hasMatch(s)) return true;

    for (var i = 0; i + 3 < s.length; i++) {
      final a = s.codeUnitAt(i);
      final b = s.codeUnitAt(i + 1);
      final c = s.codeUnitAt(i + 2);
      final d = s.codeUnitAt(i + 3);
      if (b - a == 1 && c - b == 1 && d - c == 1) return true;
      if (b - a == -1 && c - b == -1 && d - c == -1) return true;
    }

    const walks = ['qwer', 'wert', 'erty', 'asdf', 'sdfg', 'dfgh', 'zxcv', 'xcvb', '1234', '2345', '3456', '4567'];
    for (final w in walks) {
      if (s.contains(w)) return true;
    }
    return false;
  }

  static bool _containsAppWord(String password) {
    final s = _deleet(password.toLowerCase()).replaceAll(RegExp(r'[^a-z\u4e00-\u9fa5]'), '');
    for (final w in _appWords) {
      if (s.contains(w)) return true;
    }
    return false;
  }
}
