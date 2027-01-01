import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'theme.dart';
import 'translation_checkpoint.dart';
import 'translation_proxy.dart';
import 'translation_service.dart';

typedef TranslationTask = Future<TranslationResult> Function(
  String text, {
  required String targetLanguage,
  int startChunk,
  String initialText,
  String initialDetectedLanguage,
  void Function(
    int completed,
    int total,
    String translatedSoFar,
    String detectedLanguage,
  )?
      onChunkDone,
  bool Function()? shouldStop,
});

class TranslationOutcome {
  const TranslationOutcome({
    required this.text,
    required this.replaceOriginal,
  });

  final String text;
  final bool replaceOriginal;
}

/// 翻译对话框：选择目标语言、调用谷歌翻译、实时预览译文并支持暂停与断点续翻。
class TranslationDialog extends StatefulWidget {
  const TranslationDialog({
    Key? key,
    required this.sourceText,
    required this.canReplace,
    this.noteId,
    this.translator,
  }) : super(key: key);

  final String sourceText;
  final bool canReplace;
  final String? noteId;
  final TranslationTask? translator;

  @override
  State<TranslationDialog> createState() => _TranslationDialogState();
}

class _TranslationDialogState extends State<TranslationDialog> {
  late String targetLanguage;
  bool loading = false;
  bool paused = false;
  bool _pauseRequested = false;
  String? errorText;
  String? resultText;
  String detectedLanguage = '';
  String progressText = '正在连接谷歌翻译…';
  TranslationCheckpoint? checkpoint;
  int completedChunks = 0;
  int totalChunks = 0;
  String customProxy = '';
  http.Client? _client;

  @override
  void initState() {
    super.initState();
    targetLanguage = suggestTargetLanguage(widget.sourceText);
    _restoreCheckpoint();
    loadTranslationProxy().then((value) {
      if (mounted) setState(() => customProxy = value);
    });
  }

  @override
  void dispose() {
    _client?.close();
    super.dispose();
  }

  Future<void> _restoreCheckpoint() async {
    final noteId = widget.noteId;
    if (noteId == null || noteId.isEmpty) return;
    final saved = await TranslationCheckpointStore.load(
      noteId,
      sourceHash: translationSourceHash(widget.sourceText),
    );
    if (!mounted || saved == null) return;
    setState(() {
      checkpoint = saved;
      targetLanguage = saved.targetLanguage;
      resultText = saved.translatedText;
      detectedLanguage = saved.detectedLanguage;
      completedChunks = saved.completedChunks;
      totalChunks = saved.totalChunks;
      paused = true;
    });
  }

  Future<bool> _saveCheckpoint({
    required String translatedText,
    required String detected,
    required int completed,
    required int total,
  }) async {
    final noteId = widget.noteId;
    if (noteId == null ||
        noteId.isEmpty ||
        translatedText.trim().isEmpty ||
        completed <= 0) {
      return false;
    }
    await TranslationCheckpointStore.save(
      TranslationCheckpoint(
        noteId: noteId,
        sourceHash: translationSourceHash(widget.sourceText),
        targetLanguage: targetLanguage,
        completedChunks: completed,
        totalChunks: total,
        translatedText: translatedText,
        detectedLanguage: detected,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    return true;
  }

  Future<void> _clearCheckpoint() async {
    final noteId = widget.noteId;
    if (noteId != null && noteId.isNotEmpty) {
      await TranslationCheckpointStore.clear(noteId);
    }
  }

  void requestPause() {
    if (!loading) return;
    _pauseRequested = true;
    _client?.close();
  }

  Future<void> cancel() async {
    if (loading) {
      _pauseRequested = true;
      final partial = resultText ?? '';
      if (partial.trim().isNotEmpty && completedChunks > 0) {
        await _saveCheckpoint(
          translatedText: partial,
          detected: detectedLanguage,
          completed: completedChunks,
          total: totalChunks,
        );
      }
    }
    _client?.close();
    _client = null;
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> discardCheckpoint() async {
    await _clearCheckpoint();
    if (!mounted) return;
    setState(() {
      checkpoint = null;
      resultText = null;
      errorText = null;
      paused = false;
      detectedLanguage = '';
      completedChunks = 0;
      totalChunks = 0;
    });
  }

  Future<void> _editProxy() async {
    final controller = TextEditingController(text: customProxy);
    final saved = await showDialog<String>(
      context: context,
      builder: (context) {
        final palette = AppPalette.of(context);
        return AlertDialog(
          title: const Text('翻译代理设置'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Windows 端默认不读取系统代理。若直连谷歌翻译超时，可填写本机代理'
                  '（例如 127.0.0.1:7890）；留空则自动读取系统代理或环境变量。',
                  style: TextStyle(
                    fontSize: 13,
                    color: palette.textSecondary,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  decoration: const InputDecoration(
                    labelText: 'HTTP 代理地址',
                    hintText: '127.0.0.1:7890',
                    border: OutlineInputBorder(),
                  ),
                  autofocus: true,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('保存'),
            ),
          ],
        );
      },
    );
    controller.dispose();
    if (saved == null || !mounted) return;
    final normalized = normalizeProxyAddress(saved);
    await saveTranslationProxy(saved);
    if (!mounted) return;
    setState(() => customProxy = normalized ?? '');
  }

  Future<void> runTranslation({bool resume = false}) async {
    if (loading) return;
    final activeCheckpoint = resume ? checkpoint : null;
    _pauseRequested = false;
    _client?.close();
    _client = await createTranslationHttpClient(customProxy: customProxy);
    setState(() {
      loading = true;
      paused = false;
      errorText = null;
      resultText = activeCheckpoint?.translatedText;
      detectedLanguage = activeCheckpoint?.detectedLanguage ?? '';
      completedChunks = activeCheckpoint?.completedChunks ?? 0;
      totalChunks = activeCheckpoint?.totalChunks ?? 0;
      progressText = activeCheckpoint == null
          ? '正在连接谷歌翻译…'
          : '正在从第 ${activeCheckpoint.completedChunks + 1} 段继续…';
    });
    try {
      final task = widget.translator ??
          (
            String text, {
            required String targetLanguage,
            int startChunk = 0,
            String initialText = '',
            String initialDetectedLanguage = '',
            void Function(
              int completed,
              int total,
              String translatedSoFar,
              String detectedLanguage,
            )?
                onChunkDone,
            bool Function()? shouldStop,
          }) async {
            return translateWithGoogle(
              text,
              targetLanguage: targetLanguage,
              client: _client,
              startChunk: startChunk,
              initialText: initialText,
              initialDetectedLanguage: initialDetectedLanguage,
              onProgress: (current, total) {
                if (!mounted) return;
                setState(() {
                  progressText =
                      total > 1 ? '正在翻译第 $current / $total 段…' : '正在翻译…';
                });
              },
              onChunkDone: onChunkDone,
              shouldStop: shouldStop,
            );
          };
      final result = await task(
        widget.sourceText,
        targetLanguage: targetLanguage,
        startChunk: activeCheckpoint?.completedChunks ?? 0,
        initialText: activeCheckpoint?.translatedText ?? '',
        initialDetectedLanguage: activeCheckpoint?.detectedLanguage ?? '',
        onChunkDone: (completed, total, translatedSoFar, detected) {
          if (!mounted) return;
          setState(() {
            completedChunks = completed;
            totalChunks = total;
            resultText = translatedSoFar;
            detectedLanguage = detected;
            progressText = total > 1 ? '正在翻译第 $completed / $total 段…' : '正在翻译…';
          });
        },
        shouldStop: () => _pauseRequested,
      );
      await _clearCheckpoint();
      if (!mounted) return;
      setState(() {
        loading = false;
        paused = false;
        checkpoint = null;
        resultText = result.text;
        detectedLanguage = result.detectedLanguage;
        completedChunks = result.totalChunks;
        totalChunks = result.totalChunks;
      });
    } on TranslationPausedException catch (error) {
      final saved = await _saveCheckpoint(
        translatedText: error.translatedText,
        detected: error.detectedLanguage,
        completed: error.completedChunks,
        total: error.totalChunks,
      );
      if (!mounted) return;
      setState(() {
        loading = false;
        paused = true;
        errorText = null;
        checkpoint = saved
            ? TranslationCheckpoint(
                noteId: widget.noteId ?? '',
                sourceHash: translationSourceHash(widget.sourceText),
                targetLanguage: targetLanguage,
                completedChunks: error.completedChunks,
                totalChunks: error.totalChunks,
                translatedText: error.translatedText,
                detectedLanguage: error.detectedLanguage,
                updatedAt: DateTime.now().millisecondsSinceEpoch,
              )
            : null;
        resultText = error.translatedText;
        detectedLanguage = error.detectedLanguage;
        completedChunks = error.completedChunks;
        totalChunks = error.totalChunks;
      });
    } catch (error) {
      final partial = resultText ?? '';
      final saved = completedChunks > 0 && partial.trim().isNotEmpty
          ? await _saveCheckpoint(
              translatedText: partial,
              detected: detectedLanguage,
              completed: completedChunks,
              total: totalChunks,
            )
          : false;
      if (!mounted) return;
      setState(() {
        loading = false;
        paused = false;
        checkpoint = saved
            ? TranslationCheckpoint(
                noteId: widget.noteId ?? '',
                sourceHash: translationSourceHash(widget.sourceText),
                targetLanguage: targetLanguage,
                completedChunks: completedChunks,
                totalChunks: totalChunks,
                translatedText: partial,
                detectedLanguage: detectedLanguage,
                updatedAt: DateTime.now().millisecondsSinceEpoch,
              )
            : null;
        resultText = saved ? partial : null;
        errorText = saved
            ? '$error\n\n已保存前 $completedChunks 段的译文，可点击「继续翻译」从断点继续。'
            : error.toString();
      });
    } finally {
      _client?.close();
      _client = null;
    }
  }

  void finish({required bool replaceOriginal}) {
    final text = resultText;
    if (text == null) return;
    Navigator.of(context).pop(
      TranslationOutcome(text: text, replaceOriginal: replaceOriginal),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final mainButtonLabel = loading
        ? '翻译中…'
        : (paused ? '继续翻译' : (resultText == null ? '开始翻译' : '重新翻译'));
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.translate, color: palette.primary),
          const SizedBox(width: 8),
          const Expanded(child: Text('翻译笔记')),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '使用谷歌翻译自动识别源语言，译文可另存为新笔记，或替换当前正文。',
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 13,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                key: const Key('translation-target'),
                value: targetLanguage,
                decoration: const InputDecoration(
                  labelText: '目标语言',
                  prefixIcon: Icon(Icons.language),
                ),
                items: [
                  for (final language in supportedTranslationLanguages)
                    DropdownMenuItem(
                      value: language.code,
                      child: Text(language.label),
                    ),
                ],
                onChanged: loading
                    ? null
                    : (value) async {
                        if (value == null) return;
                        await _clearCheckpoint();
                        if (!mounted) return;
                        setState(() {
                          targetLanguage = value;
                          resultText = null;
                          errorText = null;
                          detectedLanguage = '';
                          paused = false;
                          checkpoint = null;
                          completedChunks = 0;
                          totalChunks = 0;
                        });
                      },
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.vpn_key_outlined,
                      size: 16, color: palette.textMuted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      customProxy.isEmpty ? '代理：自动检测系统代理' : '代理：$customProxy',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: palette.textMuted),
                    ),
                  ),
                  TextButton(
                    key: const Key('translation-proxy'),
                    onPressed: loading ? null : _editProxy,
                    child: const Text('代理设置'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ElevatedButton.icon(
                    key: const Key('translation-run'),
                    onPressed:
                        loading ? null : () => runTranslation(resume: paused),
                    icon: loading
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Theme.of(context).colorScheme.onPrimary,
                            ),
                          )
                        : Icon(paused ? Icons.play_arrow : Icons.translate),
                    label: Text(mainButtonLabel),
                  ),
                  if (loading)
                    OutlinedButton.icon(
                      key: const Key('translation-pause'),
                      onPressed: requestPause,
                      icon: const Icon(Icons.pause, size: 18),
                      label: const Text('暂停翻译'),
                    ),
                ],
              ),
              if (loading)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        progressText,
                        key: const Key('translation-progress'),
                        style: TextStyle(
                          fontSize: 12,
                          color: palette.textBody,
                        ),
                      ),
                    ],
                  ),
                ),
              if (paused && totalChunks > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Container(
                    key: const Key('translation-checkpoint'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: palette.infoBanner,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: palette.primarySoftBorder),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.pause_circle_outline,
                          size: 18,
                          color: palette.infoText,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '已暂停：完成 $completedChunks / $totalChunks 段，进度已保存。下次打开这篇笔记仍可从断点继续。',
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.infoText,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (paused && (checkpoint != null || completedChunks > 0))
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    key: const Key('translation-discard'),
                    onPressed: discardCheckpoint,
                    child: const Text('放弃断点，重新开始'),
                  ),
                ),
              if (errorText != null)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Container(
                    key: const Key('translation-error'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: palette.errorBanner,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: palette.errorBorder),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.error_outline,
                          size: 18,
                          color: palette.errorText,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            errorText!,
                            style: TextStyle(
                              color: palette.errorText,
                              fontSize: 13,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (errorText != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '提示：谷歌翻译需要能够访问 Google 的网络；国内网络通常无法直连，可稍后换网络重试。',
                    style: TextStyle(
                      fontSize: 12,
                      color: palette.textSecondary,
                      height: 1.4,
                    ),
                  ),
                ),
              if (resultText != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            loading ? '实时译文' : (paused ? '已翻译内容' : '译文'),
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: palette.textTitle,
                            ),
                          ),
                          if (detectedLanguage.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Text(
                              '源语言：${translationLanguageLabel(detectedLanguage)}',
                              style: TextStyle(
                                fontSize: 12,
                                color: palette.textMuted,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        constraints: const BoxConstraints(maxHeight: 220),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: palette.previewFill,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: palette.border),
                        ),
                        child: SingleChildScrollView(
                          child: SelectableText(
                            resultText!,
                            key: const Key('translation-result'),
                            style: TextStyle(
                              fontSize: 14,
                              height: 1.6,
                              color: palette.textTitle,
                            ),
                          ),
                        ),
                      ),
                      if (!widget.canReplace)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            '当前笔记为只读，译文只能另存为新笔记。',
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.textSecondary,
                            ),
                          ),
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
          key: const Key('translation-cancel'),
          onPressed: cancel,
          child: Text(loading ? '取消翻译' : (resultText == null ? '取消' : '关闭')),
        ),
        if (resultText != null && !loading) ...[
          if (widget.canReplace)
            TextButton(
              key: const Key('translation-replace'),
              onPressed: () => finish(replaceOriginal: true),
              child: const Text('替换原文'),
            ),
          ElevatedButton(
            key: const Key('translation-save-new'),
            onPressed: () => finish(replaceOriginal: false),
            child: const Text('另存为新笔记'),
          ),
        ],
      ],
    );
  }
}
