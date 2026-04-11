String daysAgoText(int updatedAtUtcMs) {
  final updated = DateTime.fromMillisecondsSinceEpoch(updatedAtUtcMs, isUtc: true).toLocal();
  final now = DateTime.now();
  final diff = now.difference(updated);
  if (diff.inMinutes < 1) return '刚刚更新';
  if (diff.inHours < 1) return '${diff.inMinutes} 分钟前更新';
  if (diff.inDays < 1) return '${diff.inHours} 小时前更新';
  return '${diff.inDays} 天前更新';
}

