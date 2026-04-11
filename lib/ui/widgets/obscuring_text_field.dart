import 'package:flutter/material.dart';

/// 带右侧小眼睛切换可见性的单行输入（用于 PIN、密码、SecretKey 等）。
class ObscuringTextField extends StatefulWidget {
  const ObscuringTextField({
    super.key,
    required this.controller,
    this.decoration,
    this.keyboardType,
    this.onSubmitted,
    this.autofocus = false,
  });

  final TextEditingController controller;
  final InputDecoration? decoration;
  final TextInputType? keyboardType;
  final void Function(String)? onSubmitted;
  final bool autofocus;

  @override
  State<ObscuringTextField> createState() => _ObscuringTextFieldState();
}

class _ObscuringTextFieldState extends State<ObscuringTextField> {
  bool _obscure = true;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: widget.controller,
      obscureText: _obscure,
      keyboardType: widget.keyboardType,
      autofocus: widget.autofocus,
      decoration: (widget.decoration ?? const InputDecoration(border: OutlineInputBorder())).copyWith(
        suffixIcon: IconButton(
          tooltip: _obscure ? '显示' : '隐藏',
          icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
          onPressed: () => setState(() => _obscure = !_obscure),
        ),
      ),
      onSubmitted: widget.onSubmitted,
    );
  }
}
