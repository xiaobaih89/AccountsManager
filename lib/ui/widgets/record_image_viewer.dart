import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:media_store_plus/media_store_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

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
    try {
      await MediaStore.ensureInitialized();
      if (MediaStore.appFolder.isEmpty) {
        MediaStore.appFolder = 'accounts_manager';
      }
      final ext = guessImageExtension(imageBytes);
      final safeStem = guid.replaceAll(RegExp(r'[^0-9a-zA-Z\-_]'), '_');
      final fileName = 'accounts_manager_$safeStem$ext';
      final tmpDir = await getTemporaryDirectory();
      final tempPath = p.join(tmpDir.path, fileName);
      final tempFile = File(tempPath);
      await tempFile.writeAsBytes(imageBytes, flush: true);

      final media = MediaStore();
      final saveInfo = await media.saveFile(
        tempFilePath: tempFile.path,
        dirType: DirType.download,
        dirName: DirName.download,
        relativePath: FilePath.root,
      );
      String? fsPath;
      if (saveInfo != null) {
        fsPath = await media.getFilePathFromUri(uriString: saveInfo.uri.toString());
      }
      if (!context.mounted) return;
      if (saveInfo != null) {
        final msg = fsPath != null && fsPath.isNotEmpty
            ? '已保存到系统下载文件夹：$fsPath'
            : '已保存到系统「下载」文件夹（内部存储/Download，可在「文件」应用中查看）';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('保存失败')));
      }
    } catch (e, st) {
      debugPrint('saveToDownloads: $e\n$st');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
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
      body: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onLongPress: !kIsWeb && Platform.isAndroid ? () => _saveToDownloads(context) : null,
            child: Center(
              child: InteractiveViewer(
                minScale: 0.5,
                maxScale: 4,
                child: Image.memory(imageBytes, fit: BoxFit.contain),
              ),
            ),
          ),
          if (!kIsWeb && Platform.isAndroid)
            Positioned(
              left: 16,
              right: 16,
              bottom: 24,
              child: Text(
                '长按可将图片另存到系统「下载」文件夹',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.65),
                  fontSize: 13,
                  height: 1.35,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
