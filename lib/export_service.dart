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

String noteToMarkdown(Note note) {
  final body = note.format == NoteFormat.rich && isRichHtml(note.content)
      ? richHtmlToMarkdown(note.content)
      : note.content;
  return '# ${note.title}\n\n$body';
}

String folderMarkdownFileName(String folderName) {
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${safeFileName(folderName)}_markdown_${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}.zip';
}

/// 将笔记列表打包为 ZIP，每个笔记对应一个 Markdown 文件。
///
/// 传入 [imageDirectory] 时，会把正文引用且存在的本地图片一并放入
/// ZIP 的 `images/` 目录，Markdown 中的相对引用可直接生效。
List<int> buildFolderMarkdownZip(
  Iterable<Note> notes, {
  String? imageDirectory,
}) {
  final archive = Archive();
  final usedNames = <String>{};
  final addedImages = <String>{};
  for (final note in notes) {
    final base = safeFileName(note.title);
    var index = 1;
    var fileName = '$base.md';
    while (!usedNames.add(fileName.toLowerCase())) {
      index++;
      fileName = '${base}_$index.md';
    }
    final bytes = utf8.encode(noteToMarkdown(note));
    archive.addFile(ArchiveFile(fileName, bytes.length, bytes));
    _addReferencedImages(
      archive,
      note.content,
      imageDirectory: imageDirectory,
      added: addedImages,
    );
  }
  return ZipEncoder().encode(archive) ?? <int>[];
}

/// 将单篇笔记连同正文引用的本地图片打包为 ZIP，Markdown 文件放在压缩包根目录。
List<int> buildNoteMarkdownZip(Note note, {String? imageDirectory}) {
  final archive = Archive();
  final fileName = '${safeFileName(note.title)}.md';
  final bytes = utf8.encode(noteToMarkdown(note));
  archive.addFile(ArchiveFile(fileName, bytes.length, bytes));
  _addReferencedImages(
    archive,
    note.content,
    imageDirectory: imageDirectory,
    added: <String>{},
  );
  return ZipEncoder().encode(archive) ?? <int>[];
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
  return ZipEncoder().encode(archive) ?? <int>[];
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
  return exportBinaryFile(
    fileName: fileName,
    bytes: utf8.encode(content),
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
