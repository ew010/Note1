import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:pasteboard/pasteboard.dart';

import 'note_images.dart';
import 'rich_document.dart';
import 'rich_html.dart';
import 'theme.dart';

export 'rich_document.dart'
    show
        RichDocument,
        RichImageInsert,
        RichStyleRange,
        RichLineFormat,
        RichInlineImage;
export 'rich_html.dart' show richImagePlaceholder;

/// 连续画布的渲染配置，供控制器在 buildTextSpan 中渲染内联图片与前缀。
class RichCanvasStyle {
  const RichCanvasStyle({
    required this.palette,
    required this.scale,
    required this.readOnly,
    this.imageDirectory,
    this.onRemoveImage,
  });

  final AppPalette palette;
  final double scale;
  final bool readOnly;
  final String? imageDirectory;
  final void Function(int offset)? onRemoveImage;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RichCanvasStyle &&
          other.palette == palette &&
          other.scale == scale &&
          other.readOnly == readOnly &&
          other.imageDirectory == imageDirectory &&
          other.onRemoveImage == onRemoveImage;

  @override
  int get hashCode => Object.hash(
        palette,
        scale,
        readOnly,
        imageDirectory,
        onRemoveImage,
      );
}

/// 富文本正文流中的内联图片。
///
/// 先读取原图真实宽高比，再按等比规则算出目标显示尺寸；解码时只传 cacheWidth，
/// 让 Skia 按原比例推导解码高度，绝不把横图、竖图压成固定比例。
/// 配合 PlaceholderAlignment.top 从行顶向下撑开行高，不会遮挡上方工具栏。
class RichInlineImageView extends StatefulWidget {
  const RichInlineImageView({
    Key? key,
    required this.image,
    required this.palette,
    this.imageDirectory,
    this.onRemove,
  }) : super(key: key);

  static const double maxBoxWidth = 420;
  static const double minBoxWidth = 160;
  static const double maxBoxHeight = 280;
  static final Map<String, double> aspectRatioCache = <String, double>{};

  final RichInlineImage image;
  final AppPalette palette;
  final String? imageDirectory;
  final VoidCallback? onRemove;

  /// 按原图宽高比等比计算显示尺寸，绝不为凑最小宽度而拉伸变形。
  static Size fitSize(double maxWidth, double aspectRatio) {
    final ratio = aspectRatio > 0 ? aspectRatio : 1.0;
    var width = maxWidth;
    var height = width / ratio;
    if (height > maxBoxHeight) {
      height = maxBoxHeight;
      width = height * ratio;
    }
    return Size(width, height);
  }

  @override
  State<RichInlineImageView> createState() => _RichInlineImageViewState();
}

class _RichInlineImageViewState extends State<RichInlineImageView> {
  static final Map<String, Uint8List> _decodedDataCache = <String, Uint8List>{};

  ImageStream? _imageStream;
  ImageStreamListener? _listener;
  String? _cacheKey;

  @override
  void initState() {
    super.initState();
    _loadAspectRatio();
  }

  @override
  void didUpdateWidget(covariant RichInlineImageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image.ref != widget.image.ref ||
        oldWidget.imageDirectory != widget.imageDirectory) {
      _loadAspectRatio();
    }
  }

  @override
  void dispose() {
    if (_listener != null) _imageStream?.removeListener(_listener!);
    super.dispose();
  }

  ImageProvider? _providerOf(String src) {
    final lower = src.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return NetworkImage(src);
    }
    if (lower.startsWith('data:')) {
      final bytes = _decodeDataImage(src);
      return bytes == null ? null : MemoryImage(bytes);
    }
    final path = NoteImageStore.resolveImagePath(
      src,
      directory: widget.imageDirectory,
    );
    return (path != null && File(path).existsSync())
        ? FileImage(File(path))
        : null;
  }

  void _loadAspectRatio() {
    if (_listener != null) _imageStream?.removeListener(_listener!);
    _listener = null;
    final src = widget.image.ref.trim();
    final provider = _providerOf(src);
    final key = '${widget.imageDirectory ?? ''}::$src';
    _cacheKey = key;
    if (provider == null ||
        RichInlineImageView.aspectRatioCache.containsKey(key)) {
      return;
    }
    final listener = ImageStreamListener((info, _) {
      final img = info.image;
      if (img.width <= 0 || img.height <= 0 || !mounted) return;
      if (RichInlineImageView.aspectRatioCache.containsKey(key)) return;
      setState(() => RichInlineImageView.aspectRatioCache[key] =
          img.width / img.height);
    });
    _listener = listener;
    _imageStream = provider.resolve(ImageConfiguration.empty)
      ..addListener(listener);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth.isFinite && constraints.maxWidth > 0
            ? constraints.maxWidth
            : 320.0;
        final maxWidth = available.clamp(
          RichInlineImageView.minBoxWidth,
          RichInlineImageView.maxBoxWidth,
        );
        final ratio =
            RichInlineImageView.aspectRatioCache[_cacheKey] ?? 1.0;
        final size = RichInlineImageView.fitSize(maxWidth, ratio);
        // 只限制解码宽度：同时传 cacheWidth 与 cacheHeight 会让 Skia
        // 把原图强行拉伸成指定像素尺寸，BoxFit.contain 也无法还原。
        final cacheWidth = (size.width * 2).round();
        return _buildContent(cacheWidth, size);
      },
    );
  }

  Widget _buildContent(int cacheWidth, Size size) {
    final src = widget.image.ref.trim();
    final lower = src.toLowerCase();
    Widget content;
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      content = Image.network(
        src,
        width: size.width,
        height: size.height,
        fit: BoxFit.contain,
        cacheWidth: cacheWidth,
        errorBuilder: (_, __, ___) => _broken(),
      );
    } else if (lower.startsWith('data:')) {
      final bytes = _decodeDataImage(src);
      content = bytes == null
          ? _broken()
          : Image.memory(
              bytes,
              width: size.width,
              height: size.height,
              fit: BoxFit.contain,
              cacheWidth: cacheWidth,
              errorBuilder: (_, __, ___) => _broken(),
            );
    } else {
      final path = NoteImageStore.resolveImagePath(
        src,
        directory: widget.imageDirectory,
      );
      content = (path != null && File(path).existsSync())
          ? Image.file(
              File(path),
              width: size.width,
              height: size.height,
              fit: BoxFit.contain,
              cacheWidth: cacheWidth,
              errorBuilder: (_, __, ___) => _broken(),
            )
          : _broken();
    }
    return Stack(
      clipBehavior: Clip.antiAlias,
      children: [
        Container(
          width: size.width,
          height: size.height,
          decoration: BoxDecoration(
            color: widget.palette.surface,
            border: Border.all(color: widget.palette.divider),
            borderRadius: BorderRadius.circular(8),
          ),
          clipBehavior: Clip.antiAlias,
          child: Center(child: content),
        ),
        if (widget.onRemove != null)
          Positioned(
            right: 4,
            top: 4,
            child: InkWell(
              key: const Key('remove-inline-image'),
              onTap: widget.onRemove,
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: const Icon(Icons.close, size: 16, color: Colors.white),
              ),
            ),
          ),
      ],
    );
  }

  Widget _broken() => Icon(
        Icons.broken_image_outlined,
        size: 20,
        color: widget.palette.textSecondary,
      );

  static Uint8List? _decodeDataImage(String src) {
    final cached = _decodedDataCache[src];
    if (cached != null) return cached;
    final comma = src.indexOf(',');
    if (comma < 0 || !src.substring(0, comma).contains(';base64')) return null;
    try {
      final bytes = base64Decode(src.substring(comma + 1));
      if (_decodedDataCache.length >= 12) {
        _decodedDataCache.remove(_decodedDataCache.keys.first);
      }
      return _decodedDataCache[src] = bytes;
    } catch (_) {
      return null;
    }
  }
}

/// 连续画布富文本控制器：整篇笔记只有一个 TextField，
/// 字体颜色、字号、行级格式与内联图片都附着在连续文本偏移上。
class RichTextEditingController extends TextEditingController {
  RichTextEditingController({RichDocument? document})
      : _doc = document ?? RichDocument(text: '') {
    value = TextEditingValue(text: _doc.text);
  }

  RichDocument _doc;
  RichCanvasStyle? _canvasStyle;
  final Map<RichSpanStyle, TextStyle> _spanStyleCache = <RichSpanStyle, TextStyle>{};
  final Map<RichBlockKind, TextStyle> _lineStyleCache = <RichBlockKind, TextStyle>{};

  RichCanvasStyle? get canvasStyle => _canvasStyle;

  set canvasStyle(RichCanvasStyle? value) {
    if (_canvasStyle == value) return;
    _canvasStyle = value;
    _lineStyleCache.clear();
    notifyListeners();
  }

  RichDocument get document {
    if (_doc.text != text) _doc = _doc.syncText(text);
    return _doc;
  }

  /// 对 [start, end) 应用行内样式（兼容直接设置 value 的调用方）。
  void applyStyle(int start, int end, RichSpanStyle delta) {
    _doc = document.applyStyle(start, end, delta);
    notifyListeners();
  }

  /// 按样式区间切分当前文本，供导出与测试断言。
  List<RichSpan> toSpans() {
    final doc = document;
    final boundaries = <int>{0, doc.text.length};
    for (final range in doc.styles) {
      if (range.start >= 0 && range.start <= doc.text.length) {
        boundaries.add(range.start);
      }
      if (range.end >= 0 && range.end <= doc.text.length) {
        boundaries.add(range.end);
      }
    }
    final points = boundaries.toList()..sort();
    final spans = <RichSpan>[];
    for (var i = 0; i < points.length - 1; i++) {
      final from = points[i];
      final to = points[i + 1];
      if (to <= from) continue;
      var style = const RichSpanStyle();
      for (final range in doc.styles) {
        if (range.start <= from && range.end >= to) {
          style = style.merge(range.style);
        }
      }
      spans.add(RichSpan(doc.text.substring(from, to), style));
    }
    return spans;
  }

  /// 用外部文档整体替换正文（仅在加载/切换笔记时调用）。
  void setDocument(RichDocument document) {
    _doc = document;
    value = TextEditingValue(
      text: document.text,
      selection: TextSelection.collapsed(
        offset: value.selection.baseOffset.clamp(0, document.text.length),
      ),
    );
    notifyListeners();
  }

  /// 输入过程中按文本变更同步样式、图片与行格式偏移，不改写 TextEditingValue。
  void syncText(String nextText) {
    if (nextText == _doc.text) return;
    _doc = _doc.syncText(nextText);
    notifyListeners();
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext? context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final base = style ?? const TextStyle();
    if (text.isEmpty) return TextSpan(style: base, text: text);
    final doc = document;
    final length = text.length;

    // 只在真正改变渲染样式的位置切分：样式范围、图片、显式行格式、
    // 行首前缀与 IME 组合区间。连续相同格式的行合并为一个 TextSpan，
    // 大幅减少 Android 9 等低性能设备上每次输入的段落排版次数。
    final boundaries = <int>{0, length};
    final activeBoundaries = <RichStyleRange>[];
    for (final range in doc.sortedStyles) {
      if (range.start >= length) break;
      if (range.end <= 0) continue;
      activeBoundaries.add(range);
      boundaries.add(range.start.clamp(0, length));
      boundaries.add(range.end.clamp(0, length));
    }
    final imageIndex = doc.imageIndex;
    for (final image in doc.images) {
      if (image.offset >= 0 && image.offset < length) {
        boundaries.add(image.offset);
        boundaries.add(image.offset + 1);
      }
    }
    for (final start in doc.lineFormats.keys) {
      if (start < 0 || start > length) continue;
      boundaries.add(start);
      final prefix = doc.formatForLine(start).prefix;
      if (prefix.isNotEmpty && start + prefix.length <= length) {
        boundaries.add(start + prefix.length);
      }
    }
    final hasComposing = withComposing &&
        value.composing.isValid &&
        value.isComposingRangeValid;
    if (hasComposing) {
      boundaries.add(value.composing.start.clamp(0, length));
      boundaries.add(value.composing.end.clamp(0, length));
    }

    final points = boundaries.toList()..sort();
    final children = <InlineSpan>[];
    final lineStarts = doc.lineStarts;
    var lineIndex = 0;
    var currentLineStart = 0;
    var currentFormat = doc.formatForLine(0);
    var styleCursor = 0;
    final activeStyles = <RichStyleRange>[];
    for (var i = 0; i < points.length - 1; i++) {
      final from = points[i];
      final to = points[i + 1];
      if (to <= from) continue;
      while (styleCursor < activeBoundaries.length &&
          activeBoundaries[styleCursor].start <= from) {
        activeStyles.add(activeBoundaries[styleCursor]);
        styleCursor++;
      }
      if (activeStyles.isNotEmpty) {
        activeStyles.removeWhere((range) => range.end <= from);
      }
      final image = imageIndex[from];
      if (image != null && to == from + 1) {
        children.add(WidgetSpan(
          alignment: PlaceholderAlignment.top,
          child: _buildInlineImage(image),
        ));
        continue;
      }
      var inline = const RichSpanStyle();
      for (final range in activeStyles) {
        if (range.end >= to) inline = inline.merge(range.style);
      }
      // 分段按偏移递增，用单调游标替代每段重复二分查找行起点与行格式。
      while (lineIndex + 1 < lineStarts.length &&
          lineStarts[lineIndex + 1] <= from) {
        lineIndex++;
      }
      final lineStart = lineStarts[lineIndex];
      if (lineStart != currentLineStart) {
        currentLineStart = lineStart;
        currentFormat = doc.formatForLine(lineStart);
      }
      final format = currentFormat;
      final prefix = format.prefix;
      final isPrefix = prefix.isNotEmpty &&
          from >= lineStart &&
          from < lineStart + prefix.length &&
          to <= lineStart + prefix.length;
      final composingUnderline = hasComposing &&
          from >= value.composing.start &&
          to <= value.composing.end;
      children.add(TextSpan(
        text: text.substring(from, to),
        style: base
            .merge(_lineStyleOf(format))
            .merge(_styleOf(inline))
            .merge(isPrefix
                ? TextStyle(color: canvasStyle?.palette.primary)
                : null)
            .merge(composingUnderline
                ? const TextStyle(decoration: TextDecoration.underline)
                : null),
      ));
    }
    return TextSpan(style: base, children: children);
  }

  Widget _buildInlineImage(RichInlineImage image) {
    final cfg = canvasStyle;
    return RichInlineImageView(
      image: image,
      palette: cfg?.palette ?? const AppPalette.light(),
      imageDirectory: cfg?.imageDirectory,
      onRemove: (cfg == null || cfg.readOnly || cfg.onRemoveImage == null)
          ? null
          : () => cfg.onRemoveImage!.call(image.offset),
    );
  }

  TextStyle _lineStyleOf(RichLineFormat format) {
    final cached = _lineStyleCache[format.kind];
    if (cached != null) return cached;
    final scale = canvasStyle?.scale ?? 1.0;
    final palette = canvasStyle?.palette ?? const AppPalette.light();
    final TextStyle result;
    switch (format.kind) {
      case RichBlockKind.heading1:
        result = TextStyle(
            fontSize: 24 * scale,
            fontWeight: FontWeight.w700,
            color: palette.textStrong);
        break;
      case RichBlockKind.heading2:
        result = TextStyle(
            fontSize: 20 * scale,
            fontWeight: FontWeight.w700,
            color: palette.textStrong);
        break;
      case RichBlockKind.heading3:
        result = TextStyle(
            fontSize: 17 * scale,
            fontWeight: FontWeight.w700,
            color: palette.textStrong);
        break;
      case RichBlockKind.code:
        result = TextStyle(
            fontSize: 14 * scale,
            height: 1.6,
            color: palette.textBody,
            fontFamily: 'monospace');
        break;
      case RichBlockKind.quote:
        result = TextStyle(
            fontSize: 15 * scale,
            height: 1.7,
            color: palette.textSecondary);
        break;
      default:
        // 正文颜色沿用 TextField 基础样式，避免盖掉暗色主题或调用方传入的默认色。
        result = TextStyle(fontSize: 16 * scale, height: 1.75);
    }
    return _lineStyleCache[format.kind] = result;
  }

  TextStyle _styleOf(RichSpanStyle style) {
    if (style.isEmpty) return const TextStyle();
    final cached = _spanStyleCache[style];
    if (cached != null) return cached;
    return _spanStyleCache[style] = TextStyle(
          color: style.color != null ? _parseColor(style.color) : null,
          fontSize: style.fontSize,
          fontWeight: style.bold ? FontWeight.w700 : null,
          fontStyle: style.italic ? FontStyle.italic : null,
          decoration: _decorationOf(style),
          fontFamily: style.code ? 'monospace' : null,
        );
  }

  TextDecoration? _decorationOf(RichSpanStyle style) {
    final decorations = <TextDecoration>[];
    if (style.underline) decorations.add(TextDecoration.underline);
    if (style.strike) decorations.add(TextDecoration.lineThrough);
    if (decorations.isEmpty) return null;
    return TextDecoration.combine(decorations);
  }

  Color? _parseColor(String? value) {
    if (value == null || value.isEmpty) return null;
    final hex = value.replaceFirst('#', '');
    try {
      if (hex.length == 6) {
        return Color(int.parse('FF$hex', radix: 16));
      }
      if (hex.length == 8) {
        return Color(int.parse(hex, radix: 16));
      }
      if (hex.length == 3) {
        final expanded = hex.split('').map((c) => '$c$c').join();
        return Color(int.parse('FF$expanded', radix: 16));
      }
    } catch (_) {
      return null;
    }
    return _namedColors[value.toLowerCase()];
  }
}

const Map<String, Color> _namedColors = <String, Color>{
  'black': Colors.black,
  'white': Colors.white,
  'red': Colors.red,
  'green': Colors.green,
  'blue': Colors.blue,
  'gray': Colors.grey,
  'grey': Colors.grey,
  'orange': Colors.orange,
  'purple': Colors.purple,
  'yellow': Colors.yellow,
};

const List<Color> _paletteColors = <Color>[
  Color(0xFFE53935),
  Color(0xFFFB8C00),
  Color(0xFFFDD835),
  Color(0xFF43A047),
  Color(0xFF00ACC1),
  Color(0xFF1E88E5),
  Color(0xFF5E35B1),
  Color(0xFFD81B60),
  Color(0xFF424242),
  Color(0xFF757575),
  Color(0xFFFFFFFF),
  Color(0xFF000000),
];

/// 连续画布式所见即所得富文本编辑器。
/// 整篇笔记只有一个输入框，支持字体颜色、字号、行内样式、行级格式、
/// 内联图片与剪贴板图片粘贴，正文仍以 HTML 持久化。
class RichTextEditor extends StatefulWidget {
  const RichTextEditor({
    Key? key,
    required this.value,
    required this.onChanged,
    required this.readOnly,
    required this.scale,
    required this.palette,
    this.imageDirectory,
    this.scrollController,
    this.onInsertImage,
    this.onPasteImageBytes,
    this.onImageError,
    this.keyboardOpen = false,
  }) : super(key: key);

  final bool keyboardOpen;
  final String value;
  final ValueChanged<String> onChanged;
  final bool readOnly;
  final double scale;
  final AppPalette palette;
  final String? imageDirectory;
  final ScrollController? scrollController;
  final VoidCallback? onInsertImage;
  final Future<String?> Function(Uint8List bytes)? onPasteImageBytes;
  final ValueChanged<String>? onImageError;

  @override
  State<RichTextEditor> createState() => RichTextEditorState();
}

class RichTextEditorState extends State<RichTextEditor> {
  final RichTextEditingController _controller = RichTextEditingController();
  final FocusNode _focusNode = FocusNode();
  final GlobalKey _scrollKey = GlobalKey();
  final ScrollController _innerScrollController = ScrollController();
  late String _source;
  String _lastText = '';
  bool _updating = false;
  late final void Function(int) _removeImageCallback = removeImageAt;

  ScrollController get _effectiveScrollController =>
      widget.scrollController ?? _innerScrollController;

  @override
  void initState() {
    super.initState();
    _source = widget.value;
    _lastText = RichDocument.fromHtml(_source).text;
    _controller.setDocument(RichDocument.fromHtml(_source));
    _controller.addListener(_onControllerChanged);
    _updateCanvasStyle();
  }

  @override
  void didUpdateWidget(covariant RichTextEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateCanvasStyle();
    if (widget.value != _source) {
      _source = widget.value;
      final doc = RichDocument.fromHtml(_source);
      _lastText = doc.text;
      _controller.setDocument(doc);
    }
    if (widget.keyboardOpen != oldWidget.keyboardOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureCaretVisible());
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    _focusNode.dispose();
    _innerScrollController.dispose();
    super.dispose();
  }

  void _updateCanvasStyle() {
    final next = RichCanvasStyle(
      palette: widget.palette,
      scale: widget.scale,
      readOnly: widget.readOnly,
      imageDirectory: widget.imageDirectory,
      onRemoveImage: _removeImageCallback,
    );
    _controller.canvasStyle = next;
  }

  RichDocument get document => _controller.document;

  void _onControllerChanged() {
    if (!_updating && _controller.text != _lastText) {
      _onChanged();
    }
    // 输入过程中不要主动滚动：与 Android 输入法争抢滚动位置会导致光标跳动甚至键盘收起。
    if (mounted) setState(() {});
  }

  void _onChanged() {
    if (widget.readOnly) return;
    _updating = true;
    final text = _handleNewlinePrefix(_controller.text);
    _lastText = text;
    _controller.syncText(text);
    if (!_controller.value.composing.isValid) {
      _emitSource();
    }
    _updating = false;
    if (mounted) setState(() {});
  }

  /// 在带前缀的行（列表/引用）按回车后自动补上同款前缀。
  String _handleNewlinePrefix(String nextText) {
    final oldText = _lastText;
    if (nextText.length != oldText.length + 1) return nextText;
    final cursor = _controller.selection.baseOffset;
    if (cursor < 1 || cursor > nextText.length) return nextText;
    if (nextText.codeUnitAt(cursor - 1) != 10) return nextText;
    final lineStart = _controller.document.lineStartOf(cursor);
    if (lineStart != cursor) return nextText;
    final prefix = _controller.document.formatForLine(lineStart).prefix;
    if (prefix.isEmpty) return nextText;
    final updated =
        nextText.substring(0, cursor) + prefix + nextText.substring(cursor);
    _controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: cursor + prefix.length),
    );
    return updated;
  }

  void _emitSource() {
    final html = _controller.document.toHtml();
    _source = html;
    widget.onChanged(html);
  }

  /// 用新的文档整体替换编辑器内容（工具栏样式/格式/图片操作）。
  void _replaceDocument(RichDocument document) {
    _updating = true;
    _controller.setDocument(document);
    _lastText = document.text;
    _updating = false;
    if (mounted) setState(() {});
  }

  /// 对当前选区应用行内样式；`color: ''` 清除颜色，`fontSize: 0` 恢复默认字号。
  void applyStyle(RichSpanStyle delta) {
    if (widget.readOnly) return;
    final selection = _controller.selection;
    if (!selection.isValid || selection.start == selection.end) {
      widget.onImageError?.call('请先选中要设置样式的文字');
      return;
    }
    _replaceDocument(
      _controller.document.applyStyle(selection.start, selection.end, delta),
    );
    _controller.selection = selection;
    _emitSource();
  }

  /// 切换当前光标所在行的块格式（标题/列表/引用/代码/正文）。
  void changeLineFormat(RichBlockKind kind) {
    if (widget.readOnly) return;
    final lineStart = _controller.document.lineStartOf(
      _controller.selection.baseOffset,
    );
    final oldTailLength = _controller.text.length - lineStart;
    final updated = _controller.document.setLineFormat(lineStart, kind);
    final delta = updated.text.length - lineStart - oldTailLength;
    final cursor =
        (_controller.selection.baseOffset + delta).clamp(0, updated.text.length);
    _replaceDocument(updated);
    _controller.selection = TextSelection.collapsed(offset: cursor);
    _emitSource();
  }

  /// 在当前光标处插入内联图片并自动独占一行，返回插入数量。
  int insertImages(List<String> references) {
    if (references.isEmpty || widget.readOnly) return 0;
    var doc = _controller.document;
    var cursor = _controller.selection.extentOffset.clamp(0, doc.text.length);
    final lineStart = doc.lineStartOf(cursor);
    if (cursor > lineStart &&
        doc.text.substring(lineStart, cursor).trim().isNotEmpty) {
      doc = doc.insertText(cursor, '\n');
      cursor += 1;
    }
    for (final ref in references) {
      final result = doc.insertImage(cursor, ref);
      doc = result.document;
      cursor = result.offset;
      if (cursor < doc.text.length && doc.text.codeUnitAt(cursor) != 10) {
        doc = doc.insertText(cursor, '\n');
        cursor += 1;
      }
    }
    _replaceDocument(doc);
    _controller.selection = TextSelection.collapsed(offset: cursor);
    _emitSource();
    return references.length;
  }

  void removeImageAt(int offset) {
    if (widget.readOnly) return;
    final updated = _controller.document.removeImageAt(offset);
    if (updated.text.length == _controller.text.length) return;
    final cursor =
        (_controller.selection.baseOffset - 1).clamp(0, updated.text.length);
    _replaceDocument(updated);
    _controller.selection = TextSelection.collapsed(offset: cursor);
    _emitSource();
  }

  /// 软键盘弹出或光标移动后，把光标滚动到可见区域，避免被键盘完全遮住。
  void _ensureCaretVisible() {
    if (!mounted) return;
    final scrollContext = _scrollKey.currentContext;
    if (scrollContext == null) return;
    final scrollRender = scrollContext.findRenderObject();
    if (scrollRender is! RenderBox || !scrollRender.hasSize) return;
    RenderEditable? editable;
    void visit(RenderObject object) {
      if (editable != null) return;
      if (object is RenderEditable) {
        editable = object;
        return;
      }
      object.visitChildren(visit);
    }

    visit(scrollRender);
    final target = editable;
    if (target == null) return;
    final controller = _effectiveScrollController;
    if (!controller.hasClients) return;
    final offset =
        _controller.selection.baseOffset.clamp(0, _controller.text.length);
    final caretRect = target.getLocalRectForCaret(TextPosition(offset: offset));
    final caretTop = target.localToGlobal(caretRect.topLeft).dy -
        scrollRender.localToGlobal(Offset.zero).dy;
    final caretBottom = caretTop + caretRect.height;
    final visibleHeight = scrollRender.size.height;
    const margin = 48.0;
    if (caretTop >= margin && caretBottom <= visibleHeight - margin) return;
    final desired = controller.offset + caretTop - visibleHeight * 0.35;
    controller.animateTo(
      desired.clamp(0.0, controller.position.maxScrollExtent),
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
    );
  }

  /// 按目录标题序号滚动到对应标题。
  void scrollToHeading(int headingIndex) {
    final offsets = _controller.document.headingOffsets();
    if (headingIndex < 0 || headingIndex >= offsets.length) return;
    final offset = offsets[headingIndex];
    _controller.selection = TextSelection.collapsed(offset: offset);
    final scrollContext = _scrollKey.currentContext;
    final scrollRender = scrollContext?.findRenderObject();
    if (scrollContext == null || scrollRender == null) return;
    RenderEditable? editable;
    void visit(RenderObject object) {
      if (editable != null) return;
      if (object is RenderEditable) {
        editable = object;
        return;
      }
      object.visitChildren(visit);
    }

    visit(scrollRender);
    final target = editable;
    if (target == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.of(scrollContext)?.position.ensureVisible(
            target,
            alignment: 0.15,
            duration: const Duration(milliseconds: 220),
          );
    });
  }

  Future<String?> _savePastedImage(Uint8List bytes) async {
    try {
      if (widget.onPasteImageBytes != null) {
        return await widget.onPasteImageBytes!(bytes);
      }
      return await NoteImageStore.saveImageBytes(
        bytes,
        originalName: 'pasted_${DateTime.now().microsecondsSinceEpoch}.png',
      );
    } catch (error) {
      widget.onImageError?.call('粘贴图片失败：$error');
      return null;
    }
  }

  Future<void> pasteImageFromClipboard() async {
    if (widget.readOnly) return;
    try {
      final image = await Pasteboard.image;
      if (image == null) {
        widget.onImageError?.call('剪贴板中没有图片');
        return;
      }
      final ref = await _savePastedImage(image);
      if (ref != null) insertImages([ref]);
    } catch (error) {
      widget.onImageError?.call('读取剪贴板图片失败：$error');
    }
  }

  Future<void> _handlePasteIntent() async {
    if (widget.readOnly) return;
    Uint8List? image;
    try {
      image = await Pasteboard.image;
    } catch (_) {}
    if (image != null) {
      final ref = await _savePastedImage(image);
      if (ref != null) insertImages([ref]);
      return;
    }
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    final selection = _controller.selection;
    final start = selection.start.clamp(0, _controller.text.length);
    final end = selection.end.clamp(start, _controller.text.length);
    _controller.value = TextEditingValue(
      text:
          '${_controller.text.substring(0, start)}$text${_controller.text.substring(end)}',
      selection: TextSelection.collapsed(offset: start + text.length),
    );
    _onChanged();
  }

  Widget _toolButton(String label, IconData icon, VoidCallback onPressed,
      {bool active = false}) {
    return Tooltip(
      message: label,
      child: IconButton(
        key: label == '插入图片'
            ? const Key('insert-image-button')
            : Key('rich-tool-$label'),
        onPressed: onPressed,
        icon: Icon(icon,
            size: 19,
            color: active
                ? widget.palette.primary
                : widget.palette.textSecondary),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Future<void> _showColorPicker() async {
    final savedSelection = _controller.selection;
    final picked = await showDialog<String?>(
      context: context,
      builder: (dialogContext) {
        final input = TextEditingController();
        return AlertDialog(
          title: const Text('字体颜色'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final color in _paletteColors)
                    InkWell(
                      key: Key(
                          'rich-color-#${color.value.toRadixString(16).substring(2).toUpperCase()}'),
                      onTap: () => Navigator.pop(dialogContext,
                          '#${color.value.toRadixString(16).substring(2).toUpperCase()}'),
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.grey.shade500),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              TextField(
                controller: input,
                decoration: const InputDecoration(
                  labelText: '自定义颜色，如 #FF5722',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, ''),
              child: const Text('清除颜色'),
            ),
            TextButton(
              onPressed: () {
                final value = input.text.trim();
                Navigator.pop(dialogContext, value.isEmpty ? null : value);
              },
              child: const Text('确定'),
            ),
          ],
        );
      },
    );
    if (picked == null || !mounted) return;
    _controller.selection = savedSelection;
    if (picked.isEmpty) {
      applyStyle(const RichSpanStyle(color: ''));
    } else {
      applyStyle(RichSpanStyle(color: picked));
    }
  }

  Future<void> _showFontSizePicker() async {
    final savedSelection = _controller.selection;
    final picked = await showDialog<double?>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('字体大小'),
        children: [
          for (final size in [12.0, 14.0, 16.0, 18.0, 20.0, 24.0, 28.0])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, size),
              child: Text('${size.toInt()} px'),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext, 0),
            child: const Text('恢复默认'),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    _controller.selection = savedSelection;
    applyStyle(RichSpanStyle(fontSize: picked == 0 ? 0 : picked));
  }

  Widget _buildToolbar() {
    final palette = widget.palette;
    final current = _controller.document
        .formatForLine(
          _controller.document.lineStartOf(_controller.selection.baseOffset),
        )
        .kind;
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: palette.divider)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Row(
          children: [
            _toolButton('正文', Icons.notes,
                () => changeLineFormat(RichBlockKind.paragraph),
                active: current == RichBlockKind.paragraph),
            _toolButton('一级标题', Icons.title,
                () => changeLineFormat(RichBlockKind.heading1),
                active: current == RichBlockKind.heading1),
            _toolButton('二级标题', Icons.format_size,
                () => changeLineFormat(RichBlockKind.heading2),
                active: current == RichBlockKind.heading2),
            _toolButton('三级标题', Icons.subject,
                () => changeLineFormat(RichBlockKind.heading3),
                active: current == RichBlockKind.heading3),
            _toolButton('无序列表', Icons.format_list_bulleted,
                () => changeLineFormat(RichBlockKind.bullet),
                active: current == RichBlockKind.bullet),
            _toolButton('有序列表', Icons.format_list_numbered,
                () => changeLineFormat(RichBlockKind.numbered),
                active: current == RichBlockKind.numbered),
            _toolButton('引用', Icons.format_quote,
                () => changeLineFormat(RichBlockKind.quote),
                active: current == RichBlockKind.quote),
            _toolButton('代码块', Icons.data_object,
                () => changeLineFormat(RichBlockKind.code),
                active: current == RichBlockKind.code),
            Container(
              width: 1,
              height: 22,
              margin: const EdgeInsets.symmetric(horizontal: 6),
              color: palette.divider,
            ),
            _toolButton('粗体', Icons.format_bold,
                () => applyStyle(const RichSpanStyle(bold: true))),
            _toolButton('斜体', Icons.format_italic,
                () => applyStyle(const RichSpanStyle(italic: true))),
            _toolButton('下划线', Icons.format_underlined,
                () => applyStyle(const RichSpanStyle(underline: true))),
            _toolButton('删除线', Icons.strikethrough_s,
                () => applyStyle(const RichSpanStyle(strike: true))),
            _toolButton('字体颜色', Icons.format_color_text, _showColorPicker),
            _toolButton('字号', Icons.text_fields, _showFontSizePicker),
            Container(
              width: 1,
              height: 22,
              margin: const EdgeInsets.symmetric(horizontal: 6),
              color: palette.divider,
            ),
            _toolButton('插入图片', Icons.image_outlined,
                () => widget.onInsertImage?.call()),
            _toolButton('粘贴图片', Icons.content_paste_go_outlined,
                pasteImageFromClipboard),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Shortcuts(
      shortcuts: <LogicalKeySet, Intent>{
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyV):
            const PasteTextIntent(SelectionChangedCause.keyboard),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyV):
            const PasteTextIntent(SelectionChangedCause.keyboard),
      },
      child: Actions(
        actions: {
          PasteTextIntent: CallbackAction<PasteTextIntent>(
            onInvoke: (intent) {
              unawaited(_handlePasteIntent());
              return true;
            },
          ),
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!widget.readOnly) _buildToolbar(),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // 按当前真实可用高度决定输入区最小高度：小屏上键盘弹出后
                  // 既能点空白聚焦，又不会因为固定 minLines 把正文撑出屏幕。
                  final minFieldHeight = constraints.maxHeight.isFinite
                      ? (constraints.maxHeight - 48).clamp(64.0, 240.0)
                      : 120.0;
                  return SingleChildScrollView(
                    key: _scrollKey,
                    controller: _effectiveScrollController,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: minFieldHeight),
                      child: TextField(
                        key: const Key('rich-canvas-field'),
                        controller: _controller,
                        focusNode: _focusNode,
                        readOnly: widget.readOnly,
                        maxLines: null,
                        minLines: 1,
                        keyboardType: TextInputType.multiline,
                        style: TextStyle(
                          fontSize: 16 * widget.scale,
                          height: 1.75,
                          color: palette.textBody,
                        ),
                        decoration: InputDecoration(
                          hintText: widget.readOnly
                              ? null
                              : '开始输入正文，可设置字体颜色、插入或粘贴图片…',
                          border: InputBorder.none,
                          filled: false,
                          contentPadding:
                              const EdgeInsets.fromLTRB(24, 16, 24, 32),
                        ),
                        onChanged: (_) => _onChanged(),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
