import 'package:flutter/services.dart';

/// 剪贴板守卫：记住「本应用最后一次写入的内容」，以便在锁定时只清理自己写进去的
/// 敏感数据，不动用户从别处复制的其他内容。
class ClipboardGuard {
  ClipboardGuard._();

  static String? _lastCopied;

  /// 复制敏感内容并登记，供锁定/退出时清理。
  static Future<void> copySensitive(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    _lastCopied = text;
  }

  /// 若剪贴板内容仍是本应用写入的那段文本，则清空。
  ///
  /// 内容已被用户覆盖时不动——避免误删用户自己的剪贴板。
  static Future<void> clearIfOurs() async {
    final last = _lastCopied;
    if (last == null) return;
    try {
      final current = await Clipboard.getData(Clipboard.kTextPlain);
      if (current?.text == last) {
        await Clipboard.setData(const ClipboardData(text: ''));
      }
    } catch (_) {
      // 平台不支持或读取失败：忽略，不影响锁定流程。
    }
    _lastCopied = null;
  }

  /// 仅测试使用：重置登记状态。
  static void resetForTest() => _lastCopied = null;
}
