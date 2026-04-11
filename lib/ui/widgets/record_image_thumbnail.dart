import 'dart:typed_data';

import 'package:flutter/material.dart';

/// 列表/详情中的配图预览：通过 [Image.memory] 的 [cacheWidth] 限制解码像素，减轻大图在主线程解码造成的卡顿。
/// 全屏查看请仍用原图字节 [showRecordImageViewer]。
class RecordImageThumbnail extends StatelessWidget {
  const RecordImageThumbnail({
    super.key,
    required this.bytes,
    this.height,
    this.width,
    this.fit = BoxFit.contain,
    this.borderRadius,
    this.onTap,
    this.maxDecodeWidthPx = 1920,
  });

  final Uint8List bytes;
  final double? height;
  final double? width;
  final BoxFit fit;
  final BorderRadius? borderRadius;
  final VoidCallback? onTap;

  /// 解码最大宽度（物理像素），高度按比例缩放。
  final int maxDecodeWidthPx;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final maxLogicalW = MediaQuery.sizeOf(context).width;
    final cacheW = (maxLogicalW * dpr).round().clamp(64, maxDecodeWidthPx);

    Widget img = Image.memory(
      bytes,
      height: height,
      width: width,
      fit: fit,
      cacheWidth: cacheW,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
    );

    if (borderRadius != null) {
      img = ClipRRect(borderRadius: borderRadius!, child: img);
    }
    if (onTap != null) {
      return GestureDetector(onTap: onTap, behavior: HitTestBehavior.opaque, child: img);
    }
    return img;
  }
}

/// 详情/编辑中配图未就绪时的占位（下载、解密或解码过程中）。
class RecordImagePlaceholder extends StatelessWidget {
  const RecordImagePlaceholder({
    super.key,
    required this.height,
    this.borderRadius,
    this.message = '配图加载中…',
  });

  final double height;
  final BorderRadius? borderRadius;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final child = SizedBox(
      width: double.infinity,
      height: height,
      child: ColoredBox(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.95),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.image_not_supported_outlined, size: height > 130 ? 40 : 32, color: theme.colorScheme.outline),
            const SizedBox(height: 8),
            Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 10),
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ),
      ),
    );
    if (borderRadius != null) {
      return ClipRRect(borderRadius: borderRadius!, child: child);
    }
    return child;
  }
}
