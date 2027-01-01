import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

class MarkdownDraft {
  const MarkdownDraft({
    required this.sourceName,
    required this.title,
    required this.content,
  });

  final String sourceName;
  final String title;
  final String content;
}

MarkdownDraft parseMarkdown(String raw, {required String fileName}) {
  var text = raw
      .replaceFirst('\uFEFF', '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');

  String? frontMatterTitle;
  if (text.startsWith('---\n')) {
    final closing =
        RegExp(r'^---[ \t]*$', multiLine: true).firstMatch(text.substring(4));
    if (closing != null) {
      final end = closing.start + 4;
      final frontMatter = text.substring(4, end);
      for (final line in frontMatter.split('\n')) {
        final match = RegExp(r'^\s*title\s*:\s*(.+?)\s*$').firstMatch(line);
        if (match != null) {
          frontMatterTitle = _cleanInline(match.group(1) ?? '');
          break;
        }
      }
      final afterFrontMatter = text.substring(end + closing.group(0)!.length);
      text = afterFrontMatter.startsWith('\n')
          ? afterFrontMatter.substring(1)
          : afterFrontMatter;
    }
  }

  String? headingTitle;
  final lines = text.split('\n');
  var headingIndex = -1;
  for (var index = 0; index < lines.length; index++) {
    final line = lines[index].trim();
    if (line.isEmpty) continue;
    final match = RegExp(r'^#\s+(.+?)\s*#*\s*$').firstMatch(line);
    if (match != null) {
      headingTitle = _cleanInline(match.group(1) ?? '');
      headingIndex = index;
    }
    break;
  }

  if (headingIndex >= 0) {
    lines.removeAt(headingIndex);
    if (headingIndex < lines.length && lines[headingIndex].trim().isEmpty) {
      lines.removeAt(headingIndex);
    }
  }

  final fallbackTitle = _titleFromFileName(fileName);
  final title =
      _firstNonEmpty([frontMatterTitle, headingTitle, fallbackTitle]) ??
          '未命名笔记';
  final content = lines.join('\n').trim();

  return MarkdownDraft(
    sourceName: fileName,
    title: title,
    content: content,
  );
}

String _cleanInline(String value) {
  var text = value.trim();
  text = text.replaceAllMapped(
    RegExp(r'!\[([^\]]*)\]\([^)]*\)'),
    (match) => match.group(1) ?? '',
  );
  text = text.replaceAllMapped(
    RegExp(r'\[([^\]]+)\]\([^)]*\)'),
    (match) => match.group(1) ?? '',
  );
  text = text.replaceAll('**', '').replaceAll('__', '');
  if (text.length >= 2 &&
      ((text.startsWith('`') && text.endsWith('`')) ||
          (text.startsWith('"') && text.endsWith('"')) ||
          (text.startsWith("'") && text.endsWith("'")))) {
    text = text.substring(1, text.length - 1).trim();
  }
  return text;
}

String? _firstNonEmpty(List<String?> values) {
  for (final value in values) {
    if (value != null && value.trim().isNotEmpty) return value.trim();
  }
  return null;
}

String _titleFromFileName(String fileName) {
  var name = fileName.replaceAll('\\', '/').split('/').last;
  final dot = name.lastIndexOf('.');
  if (dot > 0) name = name.substring(0, dot);
  return name.trim();
}

Future<List<MarkdownDraft>> pickMarkdownFiles() async {
  final result = await FilePicker.platform.pickFiles(
    dialogTitle: '选择 Markdown 文件（可多选）',
    type: FileType.custom,
    allowedExtensions: ['md', 'markdown'],
    allowMultiple: true,
    withData: true,
  );
  if (result == null) return [];

  final drafts = <MarkdownDraft>[];
  for (final file in result.files) {
    List<int>? bytes = file.bytes;
    if (bytes == null && file.path != null) {
      bytes = await File(file.path!).readAsBytes();
    }
    if (bytes == null) continue;
    final text = utf8.decode(bytes, allowMalformed: true);
    drafts.add(parseMarkdown(text, fileName: file.name));
  }
  return drafts;
}
