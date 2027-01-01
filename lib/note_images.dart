import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

/// 单张图片大小上限：20 MB。
const int maxNoteImageBytes = 20 * 1024 * 1024;

/// 选择图片的结果：成功保存的图片引用与因过大被跳过的文件名。
class PickedNoteImages {
  const PickedNoteImages({
    required this.references,
    this.skipped = const <String>[],
  });

  final List<String> references;
  final List<String> skipped;
}

/// 笔记图片仓库。
///
/// 图片保存在应用文档目录的 `note_images/` 下，正文里使用
/// `![图片](images/<文件名>)` 相对引用，这样导出的 Markdown/ZIP
/// 在外部编辑器里也能直接看到图片目录结构。
class NoteImageStore {
  NoteImageStore._();

  static const String folderName = 'note_images';
  static const String markdownPrefix = 'images/';
  static const String generatedFilePrefix = 'img_';

  static final RegExp _imagePattern =
      RegExp(r'!\[[^\]]*\]\(\s*<?([^)\s>]+)');
  static final RegExp _htmlImagePattern =
      RegExp(r'<img\b[^>]*\bsrc\s*=\s*([^\s>]+)', caseSensitive: false);
  static final RegExp _imageExtPattern = RegExp(r'^\.[a-zA-Z0-9]{1,5}$');
  static final RegExp _windowsDrivePattern = RegExp(r'^[a-zA-Z]:[\\/]');
  static final Random _random = Random();

  static String? _baseDirectory;
  static Future<String?>? _initializing;

  /// 当前图片目录（未初始化或初始化失败时为 null）。
  static String? get baseDirectory => _baseDirectory;

  /// 仅用于测试：强制指定图片目录，传 null 恢复默认。
  static void configureForTesting(String? directory) {
    _baseDirectory = directory;
    _initializing = null;
  }

  /// 初始化图片目录；失败时返回 null，不抛出异常。
  static Future<String?> init() => ensureDirectory();

  static Future<String?> ensureDirectory() async {
    final existing = _baseDirectory;
    if (existing != null) {
      try {
        await Directory(existing).create(recursive: true);
      } catch (_) {
        // 目录存在性检查失败时继续使用已有路径。
      }
      return existing;
    }
    _initializing ??= _createBaseDirectory();
    try {
      return await _initializing;
    } catch (_) {
      _initializing = null;
      return null;
    }
  }

  static Future<String?> _createBaseDirectory() async {
    final documents = await getApplicationDocumentsDirectory();
    final dir = Directory(
      '${documents.path}${Platform.pathSeparator}$folderName',
    );
    await dir.create(recursive: true);
    _baseDirectory = dir.path;
    return dir.path;
  }

  /// 保存图片字节并返回 Markdown 中使用的相对引用 `images/<文件名>`。
  static Future<String> saveImageBytes(
    List<int> bytes, {
    required String originalName,
  }) async {
    if (bytes.isEmpty) {
      throw const FormatException('图片内容为空');
    }
    if (bytes.length > maxNoteImageBytes) {
      throw const FormatException('图片超过 20 MB 上限');
    }
    final dir = await ensureDirectory();
    if (dir == null) {
      throw StateError('无法访问图片存储目录');
    }
    final extension = _extensionOf(originalName);
    var fileName = _generateFileName(extension);
    var file = File('$dir${Platform.pathSeparator}$fileName');
    var attempts = 0;
    while (await file.exists() && attempts < 5) {
      fileName = _generateFileName(extension);
      file = File('$dir${Platform.pathSeparator}$fileName');
      attempts++;
    }
    await file.writeAsBytes(bytes, flush: true);
    return '$markdownPrefix$fileName';
  }

  /// 解析正文中的图片引用，只返回本应用保存的 `images/<文件名>` 列表（去重、保序）。
  static List<String> referencedImages(String markdown) {
    final result = <String>[];
    final seen = <String>{};
    for (final match in _imagePattern.allMatches(markdown)) {
      final raw = (match.group(1) ?? '').trim();
      final name = _localImageName(raw);
      if (name == null) continue;
      if (seen.add(name)) result.add('$markdownPrefix$name');
    }
    // 兼容富文本 HTML 里的图片嵌入。
    for (final match in _htmlImagePattern.allMatches(markdown)) {
      final raw = (match.group(1) ?? '')
          .replaceAll('"', '')
          .replaceAll("'", '')
          .trim();
      final name = _localImageName(raw);
      if (name == null) continue;
      if (seen.add(name)) result.add('$markdownPrefix$name');
    }
    return result;
  }

  /// 正文引用到的图片文件名列表（不含 `images/` 前缀）。
  static List<String> referencedImageNames(String markdown) {
    return referencedImages(markdown).map((ref) => ref.substring(markdownPrefix.length)).toList();
  }

  /// 返回正文中引用且在本机真实存在的图片文件名。
  static List<String> existingImageNames(
    String markdown, {
    String? directory,
  }) {
    final dir = directory ?? _baseDirectory;
    if (dir == null) return const <String>[];
    final names = <String>[];
    for (final name in referencedImageNames(markdown)) {
      final path = _join(dir, name);
      if (File(path).existsSync()) names.add(name);
    }
    return names;
  }

  /// 把正文中的图片引用解析为本地文件路径；网络地址或不支持的引用返回 null。
  static String? resolveImagePath(String reference, {String? directory}) {
    var ref = reference.trim();
    if (ref.isEmpty) return null;
    if (ref.startsWith('<') && ref.endsWith('>') && ref.length > 2) {
      ref = ref.substring(1, ref.length - 1);
    }
    if (ref.contains('#')) {
      ref = ref.split('#').first;
    }
    final lower = ref.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('data:')) {
      return null;
    }
    final decoded = _decode(ref);
    if (decoded.toLowerCase().startsWith('file://')) {
      try {
        return Uri.parse(decoded).toFilePath();
      } catch (_) {
        return null;
      }
    }
    // Windows 盘符绝对路径。
    if (_windowsDrivePattern.hasMatch(decoded)) {
      return decoded;
    }
    if (decoded.startsWith('/') || decoded.startsWith('\\\\')) {
      return decoded;
    }
    // images/xxx 或 ./images/xxx 引用应用图片目录。
    var relative = decoded;
    while (relative.startsWith('./')) {
      relative = relative.substring(2);
    }
    final isManaged = relative.startsWith(markdownPrefix) ||
        relative.startsWith('$folderName/');
    if (isManaged) {
      final name = _safeFileName(relative);
      if (name == null) return null;
      final dir = directory ?? _baseDirectory;
      if (dir == null) return null;
      return _join(dir, name);
    }
    // 其他相对路径：仅按文件名到应用图片目录里查找，找不到会显示占位。
    final name = _safeFileName(relative);
    if (name == null) return null;
    final dir = directory ?? _baseDirectory;
    if (dir == null) return null;
    return _join(dir, name);
  }

  /// 从备份压缩包中恢复图片，已存在的同名文件不重复写入。
  static Future<int> restoreImages(Map<String, List<int>> images) async {
    if (images.isEmpty) return 0;
    final dir = await ensureDirectory();
    if (dir == null) return 0;
    var restored = 0;
    for (final entry in images.entries) {
      final name = _safeFileName(entry.key);
      if (name == null) continue;
      if (entry.value.isEmpty || entry.value.length > maxNoteImageBytes) {
        continue;
      }
      final file = File(_join(dir, name));
      try {
        if (!await file.exists()) {
          await file.writeAsBytes(entry.value, flush: true);
        }
        restored++;
      } catch (_) {
        // 单张恢复失败不影响其余图片。
      }
    }
    return restored;
  }

  /// 删除已不再被任何笔记引用的图片文件，返回删除数量。
  static Future<int> pruneUnusedImages(Iterable<String> markdownContents) async {
    final dir = _baseDirectory;
    if (dir == null) return 0;
    try {
      final directory = Directory(dir);
      if (!await directory.exists()) return 0;
      final used = <String>{};
      for (final content in markdownContents) {
        used.addAll(referencedImageNames(content));
      }
      var removed = 0;
      await for (final entity in directory.list()) {
        if (entity is! File) continue;
        final name = _fileNameOf(entity.path);
        if (!name.startsWith(generatedFilePrefix)) continue;
        if (used.contains(name)) continue;
        try {
          await entity.delete();
          removed++;
        } catch (_) {
          // 忽略单个文件删除失败。
        }
      }
      return removed;
    } catch (_) {
      return 0;
    }
  }

  /// 选择本地图片并保存到图片目录，返回可在笔记中插入的引用列表。
  static Future<PickedNoteImages> pickImages() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择图片（可多选）',
      type: FileType.image,
      allowMultiple: true,
      withData: false,
    );
    if (result == null || result.files.isEmpty) {
      return const PickedNoteImages(references: <String>[]);
    }
    final references = <String>[];
    final skipped = <String>[];
    for (final file in result.files) {
      try {
        Uint8List? bytes;
        final path = file.path;
        if (path != null && path.isNotEmpty) {
          final local = File(path);
          if (await local.exists()) {
            if (await local.length() > maxNoteImageBytes) {
              skipped.add(file.name);
              continue;
            }
            bytes = await local.readAsBytes();
          }
        }
        bytes ??= file.bytes;
        if (bytes == null || bytes.isEmpty) {
          skipped.add(file.name);
          continue;
        }
        if (bytes.length > maxNoteImageBytes) {
          skipped.add(file.name);
          continue;
        }
        references.add(
          await saveImageBytes(bytes, originalName: file.name),
        );
      } catch (_) {
        skipped.add(file.name);
      }
    }
    return PickedNoteImages(references: references, skipped: skipped);
  }

  static String _generateFileName(String extension) {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final random = _random.nextInt(0xFFFFFF).toRadixString(16).padLeft(6, '0');
    return '$generatedFilePrefix${stamp}_$random$extension';
  }

  static String _extensionOf(String originalName) {
    final name = _fileNameOf(originalName).replaceAll(RegExp(r'[\s]+'), '');
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return '.png';
    final extension = name.substring(dot).toLowerCase();
    return _imageExtPattern.hasMatch(extension) ? extension : '.png';
  }

  /// 将任意引用/路径转为安全的纯文件名；非法时返回 null。
  static String? _safeFileName(String value) {
    final decoded = _decode(value);
    final normalized = decoded.replaceAll('\\', '/');
    final parts = normalized.split('/').where((part) => part.isNotEmpty).toList();
    if (parts.isEmpty) return null;
    final name = parts.last.trim();
    if (name.isEmpty || name == '.' || name == '..') return null;
    if (name.contains('\u0000')) return null;
    return name;
  }

  /// 尝试把 `images/<文件名>` 引用转成文件名，仅接受受管理目录引用。
  static String? _localImageName(String reference) {
    var ref = reference.trim();
    if (ref.startsWith('<') && ref.endsWith('>') && ref.length > 2) {
      ref = ref.substring(1, ref.length - 1);
    }
    if (ref.contains('#')) ref = ref.split('#').first;
    final lower = ref.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('data:') ||
        lower.startsWith('file://')) {
      return null;
    }
    if (_windowsDrivePattern.hasMatch(ref) || ref.startsWith('/')) return null;
    var decoded = _decode(ref);
    while (decoded.startsWith('./')) {
      decoded = decoded.substring(2);
    }
    if (decoded.startsWith(markdownPrefix)) {
      return _safeFileName(decoded.substring(markdownPrefix.length));
    }
    if (decoded.startsWith('$folderName/')) {
      return _safeFileName(decoded.substring(folderName.length + 1));
    }
    return null;
  }

  static String _decode(String value) {
    if (!value.contains('%')) return value;
    try {
      return Uri.decodeComponent(value);
    } catch (_) {
      return value;
    }
  }

  static String _fileNameOf(String path) {
    final normalized = path.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    return index < 0 ? normalized : normalized.substring(index + 1);
  }

  static String _join(String directory, String name) {
    return '$directory${Platform.pathSeparator}$name';
  }
}

/// 在光标处插入图片 Markdown；多个图片各占一行，光标落到插入内容之后。
///
/// 返回插入的 Markdown 片段，便于调用方提示或测试。
String insertNoteImages(
  TextEditingController controller,
  List<String> references, {
  String alt = '图片',
}) {
  if (references.isEmpty) return '';
  final text = controller.text;
  final selection = controller.selection;
  var start = selection.isValid ? selection.start : text.length;
  var end = selection.isValid ? selection.end : text.length;
  if (start < 0 || start > text.length) start = text.length;
  if (end < start || end > text.length) end = start;
  final snippet = references
      .map((ref) => '![$alt]($ref)')
      .join('\n');
  final before = text.substring(0, start);
  final after = text.substring(end);
  final leading = before.isNotEmpty && !before.endsWith('\n') ? '\n' : '';
  const trailing = '\n';
  final insertion = '$leading$snippet$trailing';
  final nextText = '$before$insertion$after';
  final cursor = (start + insertion.length).clamp(0, nextText.length);
  controller.value = TextEditingValue(
    text: nextText,
    selection: TextSelection.collapsed(offset: cursor),
  );
  return snippet;
}
