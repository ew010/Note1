import 'package:flutter/material.dart';

import 'theme.dart';
import 'wechat_import.dart';

/// 粘贴公众号文章链接并抓取的对话框，成功后返回 [WechatArticle]。
class WechatImportDialog extends StatefulWidget {
  const WechatImportDialog({Key? key}) : super(key: key);

  @override
  State<WechatImportDialog> createState() => _WechatImportDialogState();
}

class _WechatImportDialogState extends State<WechatImportDialog> {
  final TextEditingController controller = TextEditingController();
  bool loading = false;
  String? errorText;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (loading) return;
    final input = controller.text.trim();
    if (input.isEmpty) {
      setState(() => errorText = '请先粘贴公众号文章链接');
      return;
    }
    if (extractWechatUrl(input) == null) {
      setState(
        () => errorText = '未识别到公众号文章链接，请粘贴 mp.weixin.qq.com 的文章地址',
      );
      return;
    }

    setState(() {
      loading = true;
      errorText = null;
    });
    try {
      final article = await fetchWechatArticle(input);
      if (!mounted) return;
      Navigator.of(context).pop(article);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        loading = false;
        errorText = error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.public, color: palette.primary),
          const SizedBox(width: 8),
          const Expanded(child: Text('导入公众号文章')),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '粘贴微信公众号文章链接，App 会联网抓取文章正文并保存为笔记，存放在当前选中的文件夹中。',
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 13,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const Key('wechat-link-input'),
                controller: controller,
                enabled: !loading,
                autofocus: true,
                minLines: 2,
                maxLines: 4,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => submit(),
                decoration: InputDecoration(
                  labelText: '文章链接',
                  hintText: 'https://mp.weixin.qq.com/s/...',
                  prefixIcon: const Icon(Icons.link),
                  errorText: errorText,
                  errorMaxLines: 4,
                ),
              ),
              if (loading)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '正在抓取文章内容，请稍候…',
                        style: TextStyle(color: palette.textBody),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: loading ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        ElevatedButton(
          key: const Key('wechat-import-confirm'),
          onPressed: loading ? null : submit,
          child: Text(loading ? '抓取中…' : '抓取并保存'),
        ),
      ],
    );
  }
}
