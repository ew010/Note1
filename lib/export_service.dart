import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'models.dart';
import 'note_format.dart';
import 'note_images.dart';
import 'rich_html.dart';

class ExportResult {
  const ExportResult(this.message);

  final String message;
}

const String backupJsonEntryName = 'backup.json';

/// 单篇/文件夹导出可选格式。
enum NoteExportFormat {
  /// Markdown 兼容文本，颜色与字号以 HTML 内联标签保留。
  markdown,

  /// Markdown 兼容文本，忽略颜色与字号，仅保留常规 Markdown 样式。
  markdownPlain,

  /// 独立 HTML 文件，完整保留富文本彩色排版与内联图片。
  html;

  String get extension => this == NoteExportFormat.html ? '.html' : '.md';

  String get mimeType =>
      this == NoteExportFormat.html ? 'text/html' : 'text/markdown';

  String get label {
    switch (this) {
      case NoteExportFormat.markdown:
        return 'Markdown（保留颜色与字号）';
      case NoteExportFormat.markdownPlain:
        return 'Markdown（纯文本样式）';
      case NoteExportFormat.html:
        return 'HTML 文件（完整富文本）';
    }
  }

  String get description {
    switch (this) {
      case NoteExportFormat.markdown:
        return '标题、列表、粗斜体转为 Markdown，颜色与字号以 HTML 内联标签保留';
      case NoteExportFormat.markdownPlain:
        return '忽略颜色与字号，仅保留通用 Markdown 语法，便于纯文本编辑器阅读';
      case NoteExportFormat.html:
        return '独立 .html 文件（UTF-8 带 BOM），完整保留彩色排版、字号与内联图片，请用浏览器打开';
    }
  }
}

String backupFileName() {
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  return 'simple_note_backup_${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}.json';
}

/// 含图片的备份压缩包文件名。
String backupArchiveFileName() =>
    backupFileName().replaceFirst(RegExp(r'\.json$'), '.zip');

String safeFileName(String value) {
  final cleaned = value.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  return cleaned.isEmpty ? '未命名笔记' : cleaned;
}

String _escapeHtml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// UTF-8 BOM：Windows 记事本、Excel、WPS 等程序据此正确识别中文编码，
/// 浏览器会自动忽略 BOM，不影响页面渲染。
const List<int> utf8Bom = <int>[0xEF, 0xBB, 0xBF];

List<int> htmlFileBytes(String content) => <int>[
      ...utf8Bom,
      ...utf8.encode(content),
    ];

/// 编码 ZIP 并补齐中央目录的 UTF-8 文件名标志位（bit 11）。
///
/// archive 3.1.11 只在本地文件头写入 0x0800，中央目录却硬编码为 0，
/// 导致 Windows 资源管理器等解压器按 GBK/CP437 解读中文文件名，
/// 把「笔记.html」显示为乱码甚至忽略，看起来像「包里只有图片」。
List<int> encodeUtf8Zip(Archive archive) {
  final bytes = ZipEncoder().encode(archive) ?? <int>[];
  var eocd = -1;
  for (var i = bytes.length - 22; i >= 0; i--) {
    if (bytes[i] == 0x50 &&
        bytes[i + 1] == 0x4b &&
        bytes[i + 2] == 0x05 &&
        bytes[i + 3] == 0x06) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0 || eocd + 22 > bytes.length) return bytes;
  final entryCount = bytes[eocd + 10] | (bytes[eocd + 11] << 8);
  var offset = bytes[eocd + 16] |
      (bytes[eocd + 17] << 8) |
      (bytes[eocd + 18] << 16) |
      (bytes[eocd + 19] << 24);
  for (var n = 0; n < entryCount; n++) {
    if (offset + 46 > bytes.length) break;
    if (bytes[offset] != 0x50 ||
        bytes[offset + 1] != 0x4b ||
        bytes[offset + 2] != 0x01 ||
        bytes[offset + 3] != 0x02) {
      break;
    }
    final flags = (bytes[offset + 8] | (bytes[offset + 9] << 8)) | 0x0800;
    bytes[offset + 8] = flags;
    bytes[offset + 9] = flags >> 8;
    final nameLen = bytes[offset + 28] | (bytes[offset + 29] << 8);
    final extraLen = bytes[offset + 30] | (bytes[offset + 31] << 8);
    final commentLen = bytes[offset + 32] | (bytes[offset + 33] << 8);
    offset += 46 + nameLen + extraLen + commentLen;
  }
  return bytes;
}

String noteToMarkdown(Note note, {bool preserveRichStyles = true}) {
  final body = note.format == NoteFormat.rich && isRichHtml(note.content)
      ? richHtmlToMarkdown(note.content,
          preserveInlineStyles: preserveRichStyles)
      : note.content;
  return '# ${note.title}\n\n$body';
}

String noteToHtml(Note note) {
  // 富文本正文先做一次规范化解析/序列化，剔除编辑器内部占位符与非法标签，
  // 确保导出的是能被浏览器直接正确渲染的标准 HTML。
  final body = note.format == NoteFormat.rich && isRichHtml(note.content)
      ? serializeRichHtml(
          parseRichHtml(note.content.replaceAll('\uFFFC', '')),
        )
      : markdownToSimpleHtml(note.content);
  return '<!DOCTYPE html>\n'
      '<html lang="zh-CN">\n'
      '<head>\n'
      '<meta charset="utf-8">\n'
      '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
      '<title>${_escapeHtml(note.title)}</title>\n'
      '<style>\n'
      'body{max-width:820px;margin:40px auto;padding:0 20px;line-height:1.8;'
      'font-family:-apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif;'
      'color:#222;background:#fff}\n'
      'img{max-width:100%;height:auto}\n'
      'pre{background:#f5f5f5;padding:12px;border-radius:6px;overflow-x:auto}\n'
      'blockquote{border-left:4px solid #ddd;margin:1em 0;padding-left:12px;color:#666}\n'
      '</style>\n'
      '</head>\n'
      '<body>\n'
      '<h1>${_escapeHtml(note.title)}</h1>\n'
      '$body\n'
      '</body>\n'
      '</html>\n';
}

String noteToExport(Note note, NoteExportFormat format) {
  switch (format) {
    case NoteExportFormat.markdown:
      return noteToMarkdown(note);
    case NoteExportFormat.markdownPlain:
      return noteToMarkdown(note, preserveRichStyles: false);
    case NoteExportFormat.html:
      return noteToHtml(note);
  }
}

/// 把 Markdown 笔记正文转为轻量 HTML，供 HTML 导出使用。
String markdownToSimpleHtml(String markdown) {
  final lines = markdown.split('\n');
  final out = <String>[];
  final paragraph = <String>[];
  final bullets = <String>[];
  final numbered = <String>[];
  final codeLines = <String>[];

  String inline(String text) {
    var html = _escapeHtml(text);
    html = html.replaceAllMapped(
      RegExp(r'!\[([^\]]*)\]\(([^)\s]+)\)'),
      (m) => '<img src="${m.group(2)}" alt="${m.group(1)}">',
    );
    html = html.replaceAllMapped(
      RegExp(r'`([^`]+)`'),
      (m) => '<code>${m.group(1)}</code>',
    );
    html = html.replaceAllMapped(
      RegExp(r'\*\*([^*]+)\*\*'),
      (m) => '<strong>${m.group(1)}</strong>',
    );
    html = html.replaceAllMapped(
      RegExp(r'\*([^*]+)\*'),
      (m) => '<em>${m.group(1)}</em>',
    );
    html = html.replaceAllMapped(
      RegExp(r'~~([^~]+)~~'),
      (m) => '<s>${m.group(1)}</s>',
    );
    html = html.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\(([^)\s]+)\)'),
      (m) => '<a href="${m.group(2)}">${m.group(1)}</a>',
    );
    return html;
  }

  void flushParagraph() {
    if (paragraph.isEmpty) return;
    out.add('<p>${paragraph.map(inline).join('<br>')}</p>');
    paragraph.clear();
  }

  void flushLists() {
    if (bullets.isNotEmpty) {
      out.add('<ul>${bullets.map((e) => '<li>${inline(e)}</li>').join()}</ul>');
      bullets.clear();
    }
    if (numbered.isNotEmpty) {
      out.add('<ol>${numbered.map((e) => '<li>${inline(e)}</li>').join()}</ol>');
      numbered.clear();
    }
  }

  void flushCode() {
    if (codeLines.isEmpty) return;
    out.add('<pre><code>${_escapeHtml(codeLines.join('\n'))}</code></pre>');
    codeLines.clear();
  }

  var inCode = false;
  for (final line in lines) {
    if (line.trim().startsWith('```')) {
      flushParagraph();
      flushLists();
      if (inCode) {
        flushCode();
      }
      inCode = !inCode;
      continue;
    }
    if (inCode) {
      codeLines.add(line);
      continue;
    }
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      flushParagraph();
      flushLists();
      continue;
    }
    final heading = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(trimmed);
    if (heading != null) {
      flushParagraph();
      flushLists();
      final level = heading.group(1)!.length;
      out.add('<h$level>${inline(heading.group(2)!)}</h$level>');
      continue;
    }
    if (trimmed == '---' || trimmed == '***') {
      flushParagraph();
      flushLists();
      out.add('<hr>');
      continue;
    }
    final bullet = RegExp(r'^[-*+]\s+(.*)$').firstMatch(trimmed);
    if (bullet != null) {
      flushParagraph();
      if (numbered.isNotEmpty) flushLists();
      bullets.add(bullet.group(1)!);
      continue;
    }
    final ordered = RegExp(r'^\d+\.\s+(.*)$').firstMatch(trimmed);
    if (ordered != null) {
      flushParagraph();
      if (bullets.isNotEmpty) flushLists();
      numbered.add(ordered.group(1)!);
      continue;
    }
    if (trimmed.startsWith('> ')) {
      flushParagraph();
      flushLists();
      out.add('<blockquote>${inline(trimmed.substring(2))}</blockquote>');
      continue;
    }
    flushLists();
    paragraph.add(line);
  }
  flushParagraph();
  flushLists();
  flushCode();
  return out.join('\n');
}

String folderExportFileName(
    String folderName, NoteExportFormat format) {
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  final kind = format == NoteExportFormat.html ? 'html' : 'markdown';
  return '${safeFileName(folderName)}_${kind}_${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}.zip';
}

String folderMarkdownFileName(String folderName) =>
    folderExportFileName(folderName, NoteExportFormat.markdown);

/// 将笔记列表打包为 ZIP，每个笔记对应一个导出文件。
///
/// 传入 [imageDirectory] 时，会把正文引用且存在的本地图片一并放入
/// ZIP 的 `images/` 目录，正文中的相对引用可直接生效。
List<int> buildFolderMarkdownZip(
  Iterable<Note> notes, {
  String? imageDirectory,
  NoteExportFormat format = NoteExportFormat.markdown,
}) {
  final archive = Archive();
  final usedNames = <String>{};
  final addedImages = <String>{};
  for (final note in notes) {
    final base = safeFileName(note.title);
    var index = 1;
    var fileName = '$base${format.extension}';
    while (!usedNames.add(fileName.toLowerCase())) {
      index++;
      fileName = '${base}_$index${format.extension}';
    }
    final bytes = format == NoteExportFormat.html
        ? htmlFileBytes(noteToExport(note, format))
        : utf8.encode(noteToExport(note, format));
    archive.addFile(ArchiveFile(fileName, bytes.length, bytes));
    _addReferencedImages(
      archive,
      note.content,
      imageDirectory: imageDirectory,
      added: addedImages,
    );
  }
  return encodeUtf8Zip(archive);
}

/// 将单篇笔记连同正文引用的本地图片打包为 ZIP，导出文件放在压缩包根目录。
List<int> buildNoteMarkdownZip(
  Note note, {
  String? imageDirectory,
  NoteExportFormat format = NoteExportFormat.markdown,
}) {
  final archive = Archive();
  final fileName = '${safeFileName(note.title)}${format.extension}';
  final bytes = format == NoteExportFormat.html
      ? htmlFileBytes(noteToExport(note, format))
      : utf8.encode(noteToExport(note, format));
  archive.addFile(ArchiveFile(fileName, bytes.length, bytes));
  _addReferencedImages(
    archive,
    note.content,
    imageDirectory: imageDirectory,
    added: <String>{},
  );
  return encodeUtf8Zip(archive);
}

/// 将 JSON 备份与所有被笔记引用的本地图片打包为 ZIP，便于换机迁移。
List<int> buildBackupZip(
  String json, {
  Iterable<String> markdownContents = const <String>[],
  String? imageDirectory,
}) {
  final archive = Archive();
  final jsonBytes = utf8.encode(json);
  archive.addFile(
    ArchiveFile(backupJsonEntryName, jsonBytes.length, jsonBytes),
  );
  final added = <String>{};
  for (final content in markdownContents) {
    _addReferencedImages(
      archive,
      content,
      imageDirectory: imageDirectory,
      added: added,
    );
  }
  return encodeUtf8Zip(archive);
}

void _addReferencedImages(
  Archive archive,
  String markdown, {
  required String? imageDirectory,
  required Set<String> added,
}) {
  if (imageDirectory == null || imageDirectory.isEmpty) return;
  for (final name in NoteImageStore.referencedImageNames(markdown)) {
    final entryName = '${NoteImageStore.markdownPrefix}$name';
    if (!added.add(entryName)) continue;
    final file = File('$imageDirectory${Platform.pathSeparator}$name');
    if (!file.existsSync()) continue;
    try {
      final bytes = file.readAsBytesSync();
      archive.addFile(ArchiveFile(entryName, bytes.length, bytes));
    } catch (_) {
      // 单张图片读取失败时跳过，不影响其余内容导出。
    }
  }
}

/// 备份导入来源：可能是旧版 JSON，也可能是带图片的新版 ZIP。
class BackupImportSource {
  const BackupImportSource({
    required this.json,
    this.images = const <String, List<int>>{},
  });

  final String json;
  final Map<String, List<int>> images;

  bool get hasImages => images.isNotEmpty;
}

bool isZipBytes(List<int> bytes) {
  return bytes.length >= 4 &&
      bytes[0] == 0x50 &&
      bytes[1] == 0x4B &&
      bytes[2] == 0x03 &&
      bytes[3] == 0x04;
}

/// 识别并解析备份内容：JSON 直接解码，ZIP 解出 `backup.json` 与 `images/`。
BackupImportSource decodeBackupSource(List<int> bytes) {
  if (!isZipBytes(bytes)) {
    return BackupImportSource(
      json: utf8.decode(bytes, allowMalformed: true),
    );
  }
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes, verify: true);
  } catch (error) {
    throw const FormatException('备份压缩包已损坏或格式不正确');
  }
  String? json;
  final images = <String, List<int>>{};
  for (final file in archive.files) {
    if (!file.isFile) continue;
    final name = file.name.replaceAll('\\', '/');
    final content = file.content;
    if (content is! List<int>) continue;
    if (name == backupJsonEntryName) {
      json = utf8.decode(content, allowMalformed: true);
    } else if (name.startsWith(NoteImageStore.markdownPrefix)) {
      final fileName = name.substring(NoteImageStore.markdownPrefix.length);
      if (fileName.isEmpty || fileName.contains('/')) continue;
      images[fileName] = List<int>.from(content);
    }
  }
  if (json == null) {
    throw const FormatException('备份压缩包中缺少 backup.json');
  }
  return BackupImportSource(json: json, images: images);
}

Future<ExportResult> exportTextFile({
  required String fileName,
  required String content,
  required String mimeType,
  String? shareTitle,
}) {
  final bytes = fileName.toLowerCase().endsWith('.html')
      ? htmlFileBytes(content)
      : utf8.encode(content);
  return exportBinaryFile(
    fileName: fileName,
    bytes: bytes,
    mimeType: mimeType,
    shareTitle: shareTitle,
  );
}

Future<ExportResult> exportBinaryFile({
  required String fileName,
  required List<int> bytes,
  required String mimeType,
  String? shareTitle,
}) async {
  final isDesktop = defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS;

  if (isDesktop) {
    final path = await FilePicker.platform.saveFile(
      dialogTitle: '导出文件',
      fileName: fileName,
      type: FileType.custom,
      allowedExtensions: [fileName.split('.').last],
      lockParentWindow: true,
    );
    if (path == null) return const ExportResult('已取消导出');
    await File(path).writeAsBytes(bytes, flush: true);
    return ExportResult('已导出到 $path');
  }

  final tempDir = await getTemporaryDirectory();
  final file = File('${tempDir.path}/$fileName');
  await file.writeAsBytes(bytes, flush: true);
  await Share.shareXFiles(
    [XFile(file.path, mimeType: mimeType)],
    subject: shareTitle,
  );
  return const ExportResult('已生成导出文件，可在分享面板中保存');
}

Future<String?> pickJsonFile() async {
  final result = await FilePicker.platform.pickFiles(
    dialogTitle: '选择简记备份文件',
    type: FileType.custom,
    allowedExtensions: ['json'],
    withData: true,
  );
  if (result == null || result.files.isEmpty) return null;
  final bytes = result.files.single.bytes;
  if (bytes == null) {
    final path = result.files.single.path;
    if (path == null) return null;
    return File(path).readAsString();
  }
  return utf8.decode(bytes);
}

/// 选择备份文件：兼容旧版 `.json` 与带图片的 `.zip`。
Future<BackupImportSource?> pickBackupSource() async {
  final result = await FilePicker.platform.pickFiles(
    dialogTitle: '选择简记备份文件（.json / .zip）',
    type: FileType.custom,
    allowedExtensions: ['json', 'zip'],
    withData: true,
  );
  if (result == null || result.files.isEmpty) return null;
  final file = result.files.single;
  List<int>? bytes = file.bytes;
  if (bytes == null && file.path != null) {
    bytes = await File(file.path!).readAsBytes();
  }
  if (bytes == null || bytes.isEmpty) return null;
  return decodeBackupSource(bytes);
}
