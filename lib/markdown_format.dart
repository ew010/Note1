import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// 在 macOS 上把快捷键提示中的 Ctrl 显示为 ⌘。
String shortcutLabel(String label) {
  if (defaultTargetPlatform == TargetPlatform.macOS) {
    return label.replaceFirst('Ctrl', '⌘');
  }
  return label;
}

class MarkdownFormatIntent extends Intent {
  const MarkdownFormatIntent(this.format);

  final MarkdownFormat format;
}

enum MarkdownFormat {
  bold,
  italic,
  strikethrough,
  inlineCode,
  link,
  heading1,
  heading2,
  heading3,
  bulletList,
  numberedList,
  quote,
  codeBlock,
}

const Map<String, String> _wrapTokens = {
  'bold': '**',
  'italic': '*',
  'strikethrough': '~~',
  'inlineCode': '`',
};

const Map<String, String> _linePrefixes = {
  'bulletList': '- ',
  'numberedList': '1. ',
  'quote': '> ',
};

/// 对当前光标/选区应用 Markdown 格式，保留未选中的正文。
///
/// 若选区已经被相同行内标记包裹，则再次调用会取消该格式。
void applyMarkdownFormat(
  TextEditingController controller,
  MarkdownFormat format,
) {
  final value = controller.value;
  final text = value.text;
  final selection = value.selection;
  final start = selection.start < 0 ? text.length : selection.start;
  final end = selection.end < 0 ? text.length : selection.end;
  final selected = text.substring(start, end);

  switch (format) {
    case MarkdownFormat.bold:
    case MarkdownFormat.italic:
    case MarkdownFormat.strikethrough:
    case MarkdownFormat.inlineCode:
      _applyWrap(controller, text, start, end, selected,
          _wrapTokens[format.name]!);
      return;

    case MarkdownFormat.link:
      if (selected.isEmpty) {
        controller.value = TextEditingValue(
          text: '${text.substring(0, start)}[链接文字](https://)${text.substring(end)}',
          selection: TextSelection(baseOffset: start + 1, extentOffset: start + 5),
        );
      } else {
        final urlOffset = start + selected.length + 3;
        controller.value = TextEditingValue(
          text: '${text.substring(0, start)}[$selected](https://)${text.substring(end)}',
          selection: TextSelection(baseOffset: urlOffset, extentOffset: urlOffset + 8),
        );
      }
      return;

    case MarkdownFormat.codeBlock:
      const fence = '```';
      if (selected.startsWith(fence) && selected.endsWith(fence) &&
          selected.length >= fence.length * 2) {
        final replacement =
            selected.substring(fence.length, selected.length - fence.length).trim();
        controller.value = TextEditingValue(
          text: '${text.substring(0, start)}$replacement${text.substring(end)}',
          selection: TextSelection.collapsed(offset: start),
        );
      } else {
        final replacement = '$fence\n$selected\n$fence';
        controller.value = TextEditingValue(
          text: '${text.substring(0, start)}$replacement${text.substring(end)}',
          selection: TextSelection(
            baseOffset: start + fence.length + 1,
            extentOffset: start + fence.length + 1 + selected.length,
          ),
        );
      }
      return;

    case MarkdownFormat.heading1:
    case MarkdownFormat.heading2:
    case MarkdownFormat.heading3:
      final level = format == MarkdownFormat.heading1
          ? 1
          : (format == MarkdownFormat.heading2 ? 2 : 3);
      _applyLineTransform(
        controller,
        start,
        end,
        (line) => _setHeadingLevel(line, level),
      );
      return;

    case MarkdownFormat.bulletList:
    case MarkdownFormat.numberedList:
    case MarkdownFormat.quote:
      final prefix = _linePrefixes[format.name]!;
      final pattern = format == MarkdownFormat.quote
          ? RegExp(r'^([ \t]*)>\s?')
          : RegExp(r'^([ \t]*)([-*+]\s+|[0-9]+\.\s+)');
      _applyLineTransform(
        controller,
        start,
        end,
        (line) => _toggleLinePrefix(line, pattern, prefix),
      );
      return;
  }
}

void _applyWrap(
  TextEditingController controller,
  String text,
  int start,
  int end,
  String selected,
  String token,
) {
  final selectedWrapped = selected.startsWith(token) &&
      selected.endsWith(token) &&
      selected.length >= token.length * 2;
  final hasOuterTokens = !selectedWrapped &&
      start >= token.length &&
      end + token.length <= text.length &&
      text.substring(start - token.length, start) == token &&
      text.substring(end, end + token.length) == token;
  final removeStart = hasOuterTokens ? start - token.length : start;
  final removeEnd = hasOuterTokens ? end + token.length : end;

  if (selectedWrapped || hasOuterTokens) {
    final inner = text.substring(
      removeStart + token.length,
      removeEnd - token.length,
    );
    controller.value = TextEditingValue(
      text: '${text.substring(0, removeStart)}$inner${text.substring(removeEnd)}',
      selection: TextSelection(
        baseOffset: removeStart,
        extentOffset: removeStart + inner.length,
      ),
    );
    return;
  }

  final replacement = '$token$selected$token';
  final updated = '${text.substring(0, start)}$replacement${text.substring(end)}';
  final selection = selected.isNotEmpty
      ? TextSelection(
          baseOffset: start + token.length,
          extentOffset: start + token.length + selected.length,
        )
      : TextSelection.collapsed(offset: start + token.length);
  controller.value = TextEditingValue(text: updated, selection: selection);
}

void _applyLineTransform(
  TextEditingController controller,
  int start,
  int end,
  String Function(String) transform,
) {
  final text = controller.value.text;
  final lineStart = start <= 0 ? 0 : text.lastIndexOf('\n', start - 1) + 1;
  final endLineBreak = end < text.length ? text.indexOf('\n', end) : -1;
  final lineEnd = endLineBreak < 0 ? text.length : endLineBreak;
  final block = text.substring(lineStart, lineEnd);
  final lines = block.split('\n');
  final transformedLines = lines.map((line) {
    final cr = line.endsWith('\r') ? '\r' : '';
    final body = cr.isEmpty ? line : line.substring(0, line.length - 1);
    return transform(body) + cr;
  }).toList();
  final transformed = transformedLines.join('\n');
  final updated = '${text.substring(0, lineStart)}$transformed${text.substring(lineEnd)}';

  final offsetDelta = transformedLines.first.length - lines.first.length;
  final cursor = start == end
      ? lineStart + (start - lineStart) + offsetDelta
      : lineStart + (end - start);
  controller.value = TextEditingValue(
    text: updated,
    selection: TextSelection.collapsed(offset: cursor.clamp(0, updated.length)),
  );
}

String _setHeadingLevel(String line, int level) {
  final match = RegExp(r'^(#{1,6})\s+').firstMatch(line);
  if (match != null) {
    final body = line.substring(match.end);
    if (match.group(1)!.length == level) return body;
    return '${'#' * level} $body';
  }
  return '${'#' * level} $line';
}

String _toggleLinePrefix(String line, RegExp pattern, String prefix) {
  final match = pattern.firstMatch(line);
  if (match != null) {
    return '${match.group(1) ?? ''}${line.substring(match.end)}';
  }
  return '$prefix$line';
}
