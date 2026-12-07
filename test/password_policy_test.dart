import 'package:accounts_manager/core/password_policy.dart';
import 'package:flutter_test/flutter_test.dart';

/// 满足全部强制规则的可接受密码（用于验证不会误杀）。
const _goodPasswords = [
  'xK7#mQ2\$vL9',
  'Tundra!42Volt',
  '7Yq#Lm2@Rz8',
  'Sunset-Beach-91',
];

void main() {
  group('强制规则', () {
    test('长度不足 10 位直接不通过', () {
      expect(PasswordPolicy.evaluate('Ab1!xyz').isValid, isFalse);
      expect(PasswordPolicy.evaluate('Ab1!xyzabcd').isValid, isTrue);
    });

    test('缺少任一字符类别不通过', () {
      // 无大写
      expect(PasswordPolicy.evaluate('abcd1234!@').isValid, isFalse);
      // 无小写
      expect(PasswordPolicy.evaluate('ABCD1234!@').isValid, isFalse);
      // 无数字
      expect(PasswordPolicy.evaluate('Abcdefgh!@').isValid, isFalse);
      // 无特殊字符
      expect(PasswordPolicy.evaluate('Abcdefg123').isValid, isFalse);
    });

    test('两次输入不一致不通过', () {
      final e = PasswordPolicy.evaluate('Tundra!42Volt', confirm: 'Tundra!42VoltX');
      expect(e.isValid, isFalse);
      expect(e.rules.last.label, contains('两次输入一致'));
    });

    test('两次输入一致可提交', () {
      expect(
        PasswordPolicy.evaluate('Tundra!42Volt', confirm: 'Tundra!42Volt').isValid,
        isTrue,
      );
    });
  });

  group('弱口令黑名单（含变形）', () {
    const rejected = [
      'Password1!',
      'Password123!',
      'P@ssw0rd!2024',
      'P@ssw0rd123',
      'Qwerty123!',
      'Abc123!@#x',
      'Admin@12345',
      'Welcome1!x',
      'Monkey123!',
      'Iloveyou1!',
      '1234567890aA!',
      'letmein123A!',
    ];

    for (final pw in rejected) {
      test('拒绝 $pw', () {
        expect(PasswordPolicy.isCommonPassword(pw), isTrue, reason: '$pw 应被识别为弱口令');
        expect(PasswordPolicy.evaluate(pw).isValid, isFalse);
      });
    }

    test('不误伤随机强密码', () {
      for (final pw in _goodPasswords) {
        expect(PasswordPolicy.isCommonPassword(pw), isFalse, reason: '$pw 不应命中黑名单');
        expect(PasswordPolicy.evaluate(pw).isValid, isTrue, reason: '$pw 应可通过');
      }
    });
  });

  group('弱模式识别', () {
    test('重复字符', () {
      expect(PasswordPolicy.hasWeakPattern('aaaa1234'), isTrue);
    });

    test('递增/递减序列', () {
      expect(PasswordPolicy.hasWeakPattern('abcdef99'), isTrue);
      expect(PasswordPolicy.hasWeakPattern('9876zyx'), isTrue);
    });

    test('键盘走位', () {
      expect(PasswordPolicy.hasWeakPattern('qwerty99'), isTrue);
      expect(PasswordPolicy.hasWeakPattern('asdfgh99'), isTrue);
    });

    test('随机串不算弱模式', () {
      expect(PasswordPolicy.hasWeakPattern('xK7#mQ2\$vL9'), isFalse);
    });

    test('弱模式只是提示，不阻断提交', () {
      // 含 abcd 递增序列，但整体不是字典口令
      final e = PasswordPolicy.evaluate('Xy9#Zabcd\$');
      expect(PasswordPolicy.hasWeakPattern('Xy9#Zabcd\$'), isTrue);
      expect(e.isValid, isTrue);
      expect(
        e.rules.any((r) => r.level == PasswordRuleLevel.advisory && !r.passed),
        isTrue,
      );
    });
  });

  group('强度评分', () {
    test('越长越杂分越高', () {
      final weak = PasswordPolicy.evaluate('Abcdefgh1!');
      final strong = PasswordPolicy.evaluate('xK7#mQ2\$vL9Tz');
      expect(strong.score, greaterThan(weak.score));
    });

    test('弱口令即使满足四类也压到低分', () {
      final e = PasswordPolicy.evaluate('Password1!');
      expect(e.score, lessThanOrEqualTo(1));
    });

    test('分数恒在 0..4', () {
      for (final pw in ['', 'a', 'Abcdefgh1!', 'xK7#mQ2\$vL9Tz3']) {
        final s = PasswordPolicy.evaluate(pw).score;
        expect(s, inInclusiveRange(0, 4));
      }
    });
  });
}
