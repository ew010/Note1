import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme.dart';

class PasswordService {
  PasswordService._(this._preferences, this._record);

  static const storageKey = 'simple_note_unlock_password_v1';
  static const _iterations = 12000;

  final SharedPreferences _preferences;
  String? _record;

  static Future<PasswordService> load() async {
    final preferences = await SharedPreferences.getInstance();
    return PasswordService._(preferences, preferences.getString(storageKey));
  }

  bool get hasPassword => _record != null;

  Future<void> setPassword(String password) async {
    final random = Random.secure();
    final salt = List<int>.generate(16, (_) => random.nextInt(256));
    final hash = _derive(password, salt, _iterations);
    final record =
        'v1\$$_iterations\$${base64UrlEncode(salt)}\$${base64UrlEncode(hash)}';
    await _preferences.setString(storageKey, record);
    _record = record;
  }

  bool verify(String password) {
    final record = _record;
    if (record == null) return false;
    final parts = record.split(r'$');
    if (parts.length != 4 || parts[0] != 'v1') return false;
    final iterations = int.tryParse(parts[1]);
    if (iterations == null || iterations < 1000) return false;
    try {
      final salt = base64Url.decode(parts[2]);
      final expected = base64Url.decode(parts[3]);
      final actual = _derive(password, salt, iterations);
      return _constantTimeEquals(actual, expected);
    } catch (_) {
      return false;
    }
  }

  static List<int> _derive(String password, List<int> salt, int iterations) {
    final hmac = Hmac(sha256, salt);
    var digest = hmac.convert(utf8.encode(password)).bytes;
    for (var index = 1; index < iterations; index++) {
      digest = hmac.convert(digest).bytes;
    }
    return digest;
  }

  static bool _constantTimeEquals(List<int> left, List<int> right) {
    var difference = left.length ^ right.length;
    final length = left.length < right.length ? left.length : right.length;
    for (var index = 0; index < length; index++) {
      difference |= left[index] ^ right[index];
    }
    return difference == 0;
  }
}

Future<String?> showSetPasswordDialog(
  BuildContext context, {
  bool isChange = false,
}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _SetPasswordDialog(isChange: isChange),
  );
}

Future<bool> showUnlockPasswordDialog(
  BuildContext context,
  PasswordService service, {
  String title = '输入解锁密码',
  String message = '这篇笔记已上锁，验证密码后才能打开。',
  String confirmLabel = '解锁',
}) async {
  if (!service.hasPassword) return false;
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _UnlockPasswordDialog(
      service: service,
      title: title,
      message: message,
      confirmLabel: confirmLabel,
    ),
  );
  return result == true;
}

class _SetPasswordDialog extends StatefulWidget {
  const _SetPasswordDialog({required this.isChange});

  final bool isChange;

  @override
  State<_SetPasswordDialog> createState() => _SetPasswordDialogState();
}

class _SetPasswordDialogState extends State<_SetPasswordDialog> {
  final formKey = GlobalKey<FormState>();
  final passwordController = TextEditingController();
  final confirmController = TextEditingController();
  bool obscureNew = true;
  bool obscureConfirm = true;

  @override
  void dispose() {
    passwordController.dispose();
    confirmController.dispose();
    super.dispose();
  }

  void _submit() {
    if (formKey.currentState?.validate() ?? false) {
      Navigator.pop(context, passwordController.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AlertDialog(
      title: Text(widget.isChange ? '修改解锁密码' : '设置解锁密码'),
      content: SizedBox(
        width: 360,
        child: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.isChange
                    ? '请输入新的解锁密码。修改后，已打开的笔记会重新上锁。'
                    : '设置后，打开上锁笔记需要输入此密码。请牢记密码，忘记后无法打开已上锁的笔记。',
                style: TextStyle(fontSize: 13, color: palette.textSecondary),
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: const Key('new-password'),
                controller: passwordController,
                autofocus: true,
                obscureText: obscureNew,
                maxLength: 32,
                decoration: InputDecoration(
                  labelText: '新密码',
                  hintText: '4-32 个字符',
                  prefixIcon: const Icon(Icons.password),
                  suffixIcon: IconButton(
                    tooltip: obscureNew ? '显示密码' : '隐藏密码',
                    icon: Icon(
                      obscureNew
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () => setState(() => obscureNew = !obscureNew),
                  ),
                ),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) return '请输入密码';
                  if (value.length < 4) return '密码至少需要 4 个字符';
                  if (value.length > 32) return '密码不能超过 32 个字符';
                  return null;
                },
              ),
              const SizedBox(height: 4),
              TextFormField(
                key: const Key('confirm-password'),
                controller: confirmController,
                obscureText: obscureConfirm,
                maxLength: 32,
                decoration: InputDecoration(
                  labelText: '确认密码',
                  prefixIcon: const Icon(Icons.verified_user_outlined),
                  suffixIcon: IconButton(
                    tooltip: obscureConfirm ? '显示确认密码' : '隐藏确认密码',
                    icon: Icon(
                      obscureConfirm
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () =>
                        setState(() => obscureConfirm = !obscureConfirm),
                  ),
                ),
                validator: (value) {
                  if (value != passwordController.text) return '两次输入的密码不一致';
                  return null;
                },
                onFieldSubmitted: (_) => _submit(),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        ElevatedButton(
          key: const Key('save-password'),
          onPressed: _submit,
          child: Text(widget.isChange ? '保存新密码' : '设置并保存'),
        ),
      ],
    );
  }
}

class _UnlockPasswordDialog extends StatefulWidget {
  const _UnlockPasswordDialog({
    required this.service,
    required this.title,
    required this.message,
    required this.confirmLabel,
  });

  final PasswordService service;
  final String title;
  final String message;
  final String confirmLabel;

  @override
  State<_UnlockPasswordDialog> createState() => _UnlockPasswordDialogState();
}

class _UnlockPasswordDialogState extends State<_UnlockPasswordDialog> {
  final controller = TextEditingController();
  String? errorText;
  bool obscure = true;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.service.verify(controller.text)) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      errorText = '密码错误，请重试';
      controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: controller.text.length,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.lock_outline, color: AppPalette.of(context).primary),
          const SizedBox(width: 8),
          Expanded(child: Text(widget.title)),
        ],
      ),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.message,
              style: TextStyle(
                fontSize: 13,
                color: AppPalette.of(context).textSecondary,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const Key('unlock-password'),
              controller: controller,
              autofocus: true,
              obscureText: obscure,
              maxLength: 32,
              onChanged: (_) {
                if (errorText != null) setState(() => errorText = null);
              },
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: '解锁密码',
                prefixIcon: const Icon(Icons.key_outlined),
                suffixIcon: IconButton(
                  tooltip: obscure ? '显示密码' : '隐藏密码',
                  icon: Icon(
                    obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () => setState(() => obscure = !obscure),
                ),
                errorText: errorText,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        ElevatedButton(
          key: const Key('unlock-confirm'),
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
