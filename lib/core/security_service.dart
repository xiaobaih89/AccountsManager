import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:screen_protector/screen_protector.dart';
import 'package:win32/win32.dart';

class SecurityService {
  static const int _wdaNone = 0x0;
  static const int _wdaExcludeFromCapture = 0x11; // Windows 10 2004+

  static Future<void> applyScreenshotProtection(bool enabled) async {
    try {
      if (Platform.isAndroid) {
        if (enabled) {
          await ScreenProtector.preventScreenshotOn();
        } else {
          await ScreenProtector.preventScreenshotOff();
        }
        return;
      }

      if (Platform.isWindows) {
        final hwnd = GetForegroundWindow();
        // 单元测试或无前台窗口时 hwnd 可能为 0，避免对无效句柄调用 native API。
        if (hwnd == 0) return;
        SetWindowDisplayAffinity(hwnd, enabled ? _wdaExcludeFromCapture : _wdaNone);
        return;
      }
    } catch (e) {
      debugPrint('applyScreenshotProtection failed: $e');
    }
  }
}

