import 'dart:io';

import 'package:url_launcher/url_launcher.dart';

/// 从一段文本里提取一个可打开的 URL。
///
/// 用户可能存 `https://example.com`、`example.com`、`www.example.com`，
/// 甚至一句夹着链接的备注。按以下顺序尽力取一个可用链接：
///
/// 1. 整段已带 scheme（http/https）→ 直接用；
/// 2. 否则扫描文本里的 `http(s)://…` 子串；
/// 3. 否则若形如 `域名/路径`（含点、不含空白），补上 `https://`。
///
/// 都匹配不上返回 null，调用方据此隐藏「复制/打开链接」入口。
Uri? extractUrl(String text) {
  if (text.isEmpty) return null;
  final s = text.trim();
  if (s.isEmpty) return null;

  // 1) 整段本身就是带 scheme 的 URL。
  final asWhole = Uri.tryParse(s);
  if (asWhole != null && asWhole.hasScheme && (asWhole.isScheme('http') || asWhole.isScheme('https'))) {
    return asWhole.host.isEmpty ? null : asWhole;
  }

  // 2) 文本里夹着 http(s):// 子串。
  final httpRe = RegExp(r'https?://[^\s]+');
  final match = httpRe.firstMatch(s);
  if (match != null) {
    final parsed = Uri.tryParse(match.group(0)!);
    if (parsed != null && parsed.host.isNotEmpty) return parsed;
  }

  // 3) 形如 example.com/path 的裸域名（含点、不含空白、不以 . 结尾）。
  final bareRe = RegExp(r'^[a-zA-Z0-9]([a-zA-Z0-9\-]*[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9\-]*[a-zA-Z0-9])?)+(:\d+)?(/[^\s]*)?$');
  if (bareRe.hasMatch(s)) {
    // 末段必须是 2 位以上纯字母的顶级域（`1.5`、`v1.2` 这类版本号不算网址）；
    // 纯数字则按 IP 放行。
    final hostPart = s.split('/').first.split(':').first;
    final labels = hostPart.split('.').where((e) => e.isNotEmpty).toList();
    final lastLabel = labels.isEmpty ? '' : labels.last;
    final looksIp = labels.length == 4 && labels.every((l) => RegExp(r'^\d{1,3}$').hasMatch(l));
    if (!looksIp && !RegExp(r'^[a-zA-Z]{2,24}$').hasMatch(lastLabel)) return null;
    final parsed = Uri.tryParse('https://$s');
    if (parsed != null && parsed.host.isNotEmpty) return parsed;
  }

  return null;
}

/// 判断一段文本是否含可打开的链接（用于决定是否展示链接入口）。
bool hasUrl(String text) => extractUrl(text) != null;

/// 把用户输入的网址规范化成可直接打开的字符串；不是网址时返回空串。
String normalizeUrlText(String text) {
  final u = extractUrl(text);
  if (u == null) return '';
  final s = u.toString();
  return s.isEmpty ? '' : s;
}

/// 追加上「未收录站点」的常见二级后缀，取主域名时不能把它们当成站点名。
const Set<String> _kSecondLevelSuffixes = {
  'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn', 'ac.cn',
  'co.uk', 'org.uk', 'ac.uk', 'gov.uk',
  'co.jp', 'or.jp', 'ne.jp',
  'com.hk', 'com.tw', 'com.sg', 'com.au', 'com.br', 'com.mx', 'com.tr', 'com.ru',
  'co.kr', 'co.in', 'co.nz', 'co.za',
};

/// 常见站点 → 显示名。命中后直接写进记录的「名称」。
///
/// 只收录高频站点：没命中时用主域名首字母大写兜底（`example.com` → `Example`），
/// 所以这张表不需要穷举，随时补几行就能改善识别效果。
const Map<String, String> _kSiteNames = {
  // 国内常用
  'taobao.com': '淘宝',
  'tmall.com': '天猫',
  'jd.com': '京东',
  'jd.hk': '京东',
  'alipay.com': '支付宝',
  'alibaba.com': '阿里巴巴',
  '1688.com': '1688',
  'pinduoduo.com': '拼多多',
  'yangkeduo.com': '拼多多',
  'suning.com': '苏宁易购',
  'vip.com': '唯品会',
  'mogujie.com': '蘑菇街',
  'meituan.com': '美团',
  'dianping.com': '大众点评',
  'ele.me': '饿了么',
  'ctrip.com': '携程',
  'qunar.com': '去哪儿',
  '12306.cn': '铁路12306',
  'didichuxing.com': '滴滴出行',
  'amap.com': '高德地图',
  '58.com': '58同城',
  'zhaopin.com': '智联招聘',
  'zhipin.com': 'BOSS直聘',
  'lagou.com': '拉勾',
  'liepin.com': '猎聘',
  'ke.com': '贝壳找房',
  'lianjia.com': '链家',
  'anjuke.com': '安居客',
  'xiaohongshu.com': '小红书',
  'douyin.com': '抖音',
  'kuaishou.com': '快手',
  'toutiao.com': '今日头条',
  'ixigua.com': '西瓜视频',
  'weibo.com': '微博',
  'weibo.cn': '微博',
  'zhihu.com': '知乎',
  'douban.com': '豆瓣',
  'bilibili.com': '哔哩哔哩',
  'b23.tv': '哔哩哔哩',
  'iqiyi.com': '爱奇艺',
  'youku.com': '优酷',
  'mgtv.com': '芒果TV',
  'ximalaya.com': '喜马拉雅',
  'qqmusic.com': 'QQ音乐',
  'music.163.com': '网易云音乐',
  'kugou.com': '酷狗音乐',
  'kuwo.cn': '酷我音乐',
  'weread.qq.com': '微信读书',
  'qq.com': '腾讯',
  'tencent.com': '腾讯',
  'weixin.qq.com': '微信',
  'mp.weixin.qq.com': '微信公众号',
  'work.weixin.qq.com': '企业微信',
  'wecom.qq.com': '企业微信',
  'mail.qq.com': 'QQ邮箱',
  'docs.qq.com': '腾讯文档',
  'weiyun.com': '腾讯微云',
  'qcloud.com': '腾讯云',
  'cloud.tencent.com': '腾讯云',
  'dingtalk.com': '钉钉',
  'feishu.cn': '飞书',
  'larksuite.com': '飞书',
  'yuque.com': '语雀',
  'tapd.cn': 'TAPD',
  '163.com': '网易',
  'mail.163.com': '网易邮箱',
  '126.com': '网易邮箱',
  'yeah.net': '网易邮箱',
  'sina.com.cn': '新浪',
  'weibo.com.cn': '微博',
  'sohu.com': '搜狐',
  'baidu.com': '百度',
  'pan.baidu.com': '百度网盘',
  'map.baidu.com': '百度地图',
  'fanyi.baidu.com': '百度翻译',
  'aliyun.com': '阿里云',
  'aliyundrive.com': '阿里云盘',
  'alipan.com': '阿里云盘',
  'quark.cn': '夸克',
  '115.com': '115网盘',
  'jianguoyun.com': '坚果云',
  'xunlei.com': '迅雷',
  'pan.xunlei.com': '迅雷云盘',
  'huawei.com': '华为',
  'hilink.huawei.com': '华为',
  'xiaomi.com': '小米',
  'mi.com': '小米',
  'oppo.com': 'OPPO',
  'vivo.com': 'vivo',
  'csdn.net': 'CSDN',
  'juejin.cn': '掘金',
  'segmentfault.com': 'SegmentFault',
  'cnblogs.com': '博客园',
  'oschina.net': '开源中国',
  'gitee.com': 'Gitee',
  'v2ex.com': 'V2EX',
  'sspai.com': '少数派',
  '36kr.com': '36氪',
  'huxiu.com': '虎嗅',
  'ifanr.com': '爱范儿',
  'zhihu.com.cn': '知乎',
  // 国外常用
  'apple.com': 'Apple',
  'icloud.com': 'iCloud',
  'microsoft.com': '微软',
  'live.com': 'Microsoft',
  'outlook.com': 'Outlook',
  'office.com': 'Microsoft 365',
  'sharepoint.com': 'SharePoint',
  'google.com': 'Google',
  'gmail.com': 'Gmail',
  'youtube.com': 'YouTube',
  'github.com': 'GitHub',
  'gitlab.com': 'GitLab',
  'bitbucket.org': 'Bitbucket',
  'stackoverflow.com': 'Stack Overflow',
  'npmjs.com': 'npm',
  'pypi.org': 'PyPI',
  'pub.dev': 'pub.dev',
  'docker.com': 'Docker',
  'vercel.com': 'Vercel',
  'cloudflare.com': 'Cloudflare',
  'namecheap.com': 'Namecheap',
  'godaddy.com': 'GoDaddy',
  'x.com': 'X',
  'twitter.com': 'X',
  'facebook.com': 'Facebook',
  'instagram.com': 'Instagram',
  'linkedin.com': 'LinkedIn',
  'reddit.com': 'Reddit',
  'quora.com': 'Quora',
  'medium.com': 'Medium',
  'substack.com': 'Substack',
  'wordpress.com': 'WordPress',
  'tumblr.com': 'Tumblr',
  'pinterest.com': 'Pinterest',
  'telegram.org': 'Telegram',
  't.me': 'Telegram',
  'discord.com': 'Discord',
  'whatsapp.com': 'WhatsApp',
  'slack.com': 'Slack',
  'zoom.us': 'Zoom',
  'notion.so': 'Notion',
  'figma.com': 'Figma',
  'trello.com': 'Trello',
  'asana.com': 'Asana',
  'atlassian.com': 'Atlassian',
  'openai.com': 'OpenAI',
  'chatgpt.com': 'ChatGPT',
  'claude.ai': 'Claude',
  'anthropic.com': 'Anthropic',
  'huggingface.co': 'Hugging Face',
  'kaggle.com': 'Kaggle',
  'amazon.com': 'Amazon',
  'amazon.cn': '亚马逊',
  'netflix.com': 'Netflix',
  'spotify.com': 'Spotify',
  'twitch.tv': 'Twitch',
  'steampowered.com': 'Steam',
  'steamcommunity.com': 'Steam',
  'epicgames.com': 'Epic Games',
  'battle.net': '战网',
  'blizzard.com': '暴雪',
  'ea.com': 'EA',
  'ubisoft.com': '育碧',
  'paypal.com': 'PayPal',
  'stripe.com': 'Stripe',
  'wise.com': 'Wise',
  'binance.com': 'Binance',
  'okx.com': 'OKX',
  'coinbase.com': 'Coinbase',
  'dropbox.com': 'Dropbox',
  'box.com': 'Box',
  'mega.nz': 'MEGA',
  'wetransfer.com': 'WeTransfer',
  'imgur.com': 'Imgur',
  'deepl.com': 'DeepL',
  'dict.youdao.com': '有道词典',
  'translate.google.com': 'Google 翻译',
  'scholar.google.com': 'Google Scholar',
  'colab.research.google.com': 'Google Colab',
  'onedrive.live.com': 'OneDrive',
  'teams.microsoft.com': 'Microsoft Teams',
};

/// 根据网址识别「这是谁的网站」，返回适合填进「名称」的显示名。
///
/// 识别顺序：
/// 1. 完整域名命中 [_kSiteNames]（如 `mail.qq.com` → QQ邮箱）；
/// 2. 逐级去掉最左子域再命中（如 `login.taobao.com` → 淘宝）；
/// 3. 都未收录时用主域名首字母大写（`example.com` → `Example`）。
///
/// 输入不是网址时返回 null——此时名称应由用户自己填（APP 名等）。
String? siteNameFromUrl(String text) {
  final url = extractUrl(text);
  if (url == null) return null;
  var host = url.host.toLowerCase();
  if (host.isEmpty) return null;
  // 去掉末尾的点（FQDN 写法 example.com.）
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.isEmpty) return null;

  // 1) + 2) 逐级去子域匹配已收录站点。
  var candidate = host;
  while (candidate.isNotEmpty) {
    final hit = _kSiteNames[candidate];
    if (hit != null) return hit;
    final dot = candidate.indexOf('.');
    if (dot < 0) break;
    candidate = candidate.substring(dot + 1);
  }

  // 3) 未收录：用主域名兜底。
  final labels = host.split('.').where((e) => e.isNotEmpty).toList();
  if (labels.isEmpty) return null;
  // 纯 IP / localhost 之类没有「站点名」可推断，原样返回主机名。
  if (labels.length == 1 || RegExp(r'^\d+$').hasMatch(labels.last)) {
    return host;
  }
  var take = 2;
  if (labels.length >= 3) {
    final lastTwo = '${labels[labels.length - 2]}.${labels.last}';
    if (_kSecondLevelSuffixes.contains(lastTwo)) take = 3;
  }
  final main = labels[labels.length - take];
  if (main.isEmpty) return null;
  return main[0].toUpperCase() + main.substring(1);
}

/// 打开链接；成功返回 null，失败返回可直接展示给用户的错误原因。
///
/// 依次尝试：官方插件 → 平台默认模式 →（Windows）rundll32 → explorer → cmd start。
/// 每一级的结果都会写一行到系统临时目录的 `accounts_manager_open.log`，
/// 只记「协议 + 域名 + 结果」，不记路径和查询串（避免把私密地址写进日志）。
/// 出现「点了没反应」时先看这个日志。
Future<String?> openLinkOrError(String text) async {
  final url = extractUrl(text);
  if (url == null) {
    final t = text.trim();
    await _logOpen('parse=fail input=${_safeInput(t)}');
    return t.isEmpty ? '这条记录没有填网址' : '这条记录没有可打开的网址（当前内容：$t）';
  }

  final target = '${url.scheme}://${url.host}';
  await _logOpen('open begin $target (platform=${Platform.operatingSystem})');

  // 1) 官方插件，明确要求外部应用。
  try {
    final ok = await launchUrl(url, mode: LaunchMode.externalApplication);
    await _logOpen('launchUrl(external)=$ok');
    if (ok) return null;
  } catch (e) {
    await _logOpen('launchUrl(external) threw: $e');
  }

  // 2) 插件默认模式。
  try {
    final ok = await launchUrl(url);
    await _logOpen('launchUrl(default)=$ok');
    if (ok) return null;
  } catch (e) {
    await _logOpen('launchUrl(default) threw: $e');
  }

  if (Platform.isWindows) {
    // 3) rundll32 走 ShellExecute，不经过 cmd 解析，URL 里有 & 也不会被截断。
    try {
      await Process.start('rundll32.exe', ['url.dll,FileProtocolHandler', url.toString()]);
      await _logOpen('rundll32=ok');
      return null;
    } catch (e) {
      await _logOpen('rundll32 threw: $e');
    }

    // 4) explorer 同样交给系统关联程序。
    try {
      await Process.start('explorer.exe', [url.toString()]);
      await _logOpen('explorer=ok');
      return null;
    } catch (e) {
      await _logOpen('explorer threw: $e');
    }

    // 5) 最后的兜底：cmd start（URL 用引号包住，避免 & 截断命令）。
    try {
      await Process.start('cmd', ['/c', 'start', '', '"${url.toString()}"'], runInShell: true);
      await _logOpen('cmd start=ok');
      return null;
    } catch (e) {
      await _logOpen('cmd start threw: $e');
    }
  }

  await _logOpen('all failed for $target');
  return '系统里没有能打开该链接的程序（$target）';
}

String _safeInput(String t) => t.length <= 40 ? t : '${t.substring(0, 40)}…';

/// 打开链接的诊断日志：追加写到临时目录，失败与否都记录。
Future<void> _logOpen(String line) async {
  try {
    final f = File('${Directory.systemTemp.path}${Platform.pathSeparator}accounts_manager_open.log');
    await f.writeAsString('[${DateTime.now().toIso8601String()}] $line\n',
        mode: FileMode.append, flush: true);
  } catch (_) {
    // 日志写不进去就算了，绝不影响打开链接本身。
  }
}

/// 在默认浏览器里打开链接。返回 false 表示无法打开（无 handler 等）。
///
/// 界面需要错误原因时用 [openLinkOrError]。
Future<bool> openUrl(String text) async => (await openLinkOrError(text)) == null;
