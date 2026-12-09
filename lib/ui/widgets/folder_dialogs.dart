import 'package:flutter/material.dart';

/// 文件夹可选颜色。饱和中间调，浅色/深色主题下都能看清。
const List<int> kFolderPalette = <int>[
  0xFFE53935, // 红
  0xFFFB8C00, // 橙
  0xFFFDD835, // 黄
  0xFF43A047, // 绿
  0xFF00ACC1, // 青
  0xFF1E88E5, // 蓝
  0xFF8E24AA, // 紫
  0xFF6D4C41, // 棕
];

/// 新建 / 重命名文件夹的输入框，返回去掉首尾空白后的名字；取消或空名返回 null。
Future<String?> askFolderName(
  BuildContext context, {
  required String title,
  String initial = '',
}) async {
  final result = await showDialog<String>(
    context: context,
    builder: (_) => FolderNameDialog(title: title, initial: initial),
  );
  final trimmed = result?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}

/// 选颜色。返回 null = 取消，-1 = 恢复默认，其余为 ARGB 颜色值。
Future<int?> pickFolderColor(
  BuildContext context, {
  required String folderName,
  int? current,
}) {
  return showDialog<int>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: Text('「$folderName」颜色'),
        content: SizedBox(
          width: 320,
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final c in kFolderPalette)
                InkWell(
                  onTap: () => Navigator.pop(dialogContext, c),
                  customBorder: const CircleBorder(),
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: Color(c),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: current == c
                            ? Theme.of(dialogContext).colorScheme.onSurface
                            : Colors.transparent,
                        width: 3,
                      ),
                    ),
                    child: current == c
                        ? const Icon(Icons.check, color: Colors.white, size: 20)
                        : null,
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, -1),
            child: const Text('恢复默认'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
        ],
      );
    },
  );
}

/// 新建 / 重命名文件夹的输入框。
///
/// 必须是独立的 StatefulWidget：如果把 TextEditingController 建在调用方，
/// showDialog 返回时弹窗的退场动画还没结束，此时 dispose() 会让仍在重建的
/// TextField 用到已销毁的 controller（A TextEditingController was used after
/// being disposed），进而抛异常、后续的落库与刷新都不会执行——
/// 表现就是「点确定没反应，文件夹建不出来」。
class FolderNameDialog extends StatefulWidget {
  const FolderNameDialog({super.key, required this.title, this.initial = ''});

  final String title;
  final String initial;

  @override
  State<FolderNameDialog> createState() => _FolderNameDialogState();
}

class _FolderNameDialogState extends State<FolderNameDialog> {
  late final TextEditingController _ctrl = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _ctrl.text);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        decoration: const InputDecoration(labelText: '文件夹名', border: OutlineInputBorder()),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _submit, child: const Text('确定')),
      ],
    );
  }
}
