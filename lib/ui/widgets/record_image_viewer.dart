import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/record_image_codec.dart';

/// 全屏查看解密后的图片；Android 长按尝试保存到 Downloads；Windows 写入临时目录并用系统查看器打开。
Future<void> showRecordImageViewer(
  BuildContext context, {
  required Uint8List imageBytes,
  required String guid,
}) async {
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (ctx) => _RecordImageViewerPage(imageBytes: imageBytes, guid: guid),
    ),
  );
}

class _RecordImageViewerPage extends StatelessWidget {
  const _RecordImageViewerPage({required this.imageBytes, required this.guid});

  final Uint8List imageBytes;
  final String guid;

  Future<void> _openWithSystemViewer(BuildContext context) async {
    if (!Platform.isWindows) return;
    final ext = guessImageExtension(imageBytes);
    final dir = await getTemporaryDirectory();
    final path = p.join(dir.path, 'accounts_manager_view_$guid$ext');
    final f = File(path);
    await f.writeAsBytes(imageBytes, flush: true);
    await Process.start('cmd', ['/c', 'start', '', f.path], runInShell: true);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已打开：$path')));
    }
  }

  Future<void> _saveToDownloads(BuildContext context) async {
    if (!Platform.isAndroid) return;
    final st = await Permission.storage.request();
    if (!st.isGranted && !st.isLimited) {
      final photos = await Permission.photos.request();
      if (!photos.isGranted && !photos.isLimited) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('未授予存储权限')));
        }
        return;
      }
    }
    final ext = guessImageExtension(imageBytes);
    final dir = await getDownloadsDirectory();
    if (dir == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('无法访问下载目录')));
      }
      return;
    }
    final name = 'accounts_manager_${guid}_$ext';
    final path = p.join(dir.path, name);
    await File(path).writeAsBytes(imageBytes, flush: true);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已保存：$path')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        actions: [
          if (kIsWeb) const SizedBox.shrink()
          else if (Platform.isWindows)
            IconButton(
              tooltip: '用系统程序打开',
              icon: const Icon(Icons.open_in_new),
              onPressed: () => _openWithSystemViewer(context),
            ),
        ],
      ),
      body: GestureDetector(
        onLongPress: !kIsWeb && Platform.isAndroid ? () => _saveToDownloads(context) : null,
        child: Center(
          child: InteractiveViewer(
            minScale: 0.5,
            maxScale: 4,
            child: Image.memory(imageBytes, fit: BoxFit.contain),
          ),
        ),
      ),
    );
  }
}
