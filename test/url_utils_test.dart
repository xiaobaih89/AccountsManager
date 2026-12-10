import 'package:accounts_manager/ui/url_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('extractUrl', () {
    test('整段带 scheme 直接使用', () {
      expect(extractUrl('https://github.com/login')?.toString(), 'https://github.com/login');
      expect(extractUrl('http://example.com')?.toString(), 'http://example.com');
    });

    test('裸域名补 https', () {
      expect(extractUrl('example.com')?.toString(), 'https://example.com');
      expect(extractUrl('www.taobao.com/item?id=1')?.toString(), 'https://www.taobao.com/item?id=1');
    });

    test('从夹带链接的文本里取子串', () {
      expect(extractUrl('登录入口 https://mail.qq.com/cgi-bin/login 点这里')?.toString(),
          'https://mail.qq.com/cgi-bin/login');
    });

    test('纯 APP 名 / 版本号 / 空白 都不算网址', () {
      expect(extractUrl('微信'), isNull);
      expect(extractUrl('1.5'), isNull);
      expect(extractUrl('   '), isNull);
      expect(extractUrl('账号：abc@example.com'), isNull);
    });

    test('hasUrl 与 extractUrl 一致', () {
      expect(hasUrl('taobao.com'), isTrue);
      expect(hasUrl('淘宝'), isFalse);
    });
  });

  group('siteNameFromUrl', () {
    test('收录站点用中文/通用名', () {
      expect(siteNameFromUrl('https://github.com/a/b'), 'GitHub');
      expect(siteNameFromUrl('taobao.com'), '淘宝');
      expect(siteNameFromUrl('https://mail.qq.com'), 'QQ邮箱');
      expect(siteNameFromUrl('https://pan.baidu.com/s/1x'), '百度网盘');
    });

    test('子域逐级回退到主域', () {
      expect(siteNameFromUrl('https://login.taobao.com/member/login.jhtml'), '淘宝');
      expect(siteNameFromUrl('https://music.163.com/#/song'), '网易云音乐');
    });

    test('未收录站点用主域名首字母大写兜底', () {
      expect(siteNameFromUrl('https://www.example.com/path'), 'Example');
      expect(siteNameFromUrl('acme.io'), 'Acme');
      expect(siteNameFromUrl('shop.brand.com.cn/x'), 'Brand');
    });

    test('不是网址时返回 null（由用户自己填 APP 名）', () {
      expect(siteNameFromUrl('微信'), isNull);
      expect(siteNameFromUrl(''), isNull);
    });
  });

  group('normalizeUrlText', () {
    test('能识别时返回完整 https 地址', () {
      expect(normalizeUrlText('taobao.com'), 'https://taobao.com');
      expect(normalizeUrlText(' https://a.example.com/x '), 'https://a.example.com/x');
    });

    test('识别不出时返回空串', () {
      expect(normalizeUrlText('支付宝'), '');
    });
  });
}
