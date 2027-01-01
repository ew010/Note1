import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import 'document_outline.dart';
import 'note_images.dart';
import 'theme.dart';

const int previewSectionSoftLimit = 6000;
const int defaultVisiblePreviewSections = 5;
const int defaultLoadMorePreviewSections = 4;

final RegExp _fencePattern = RegExp(r'^\s*(```+|~~~+)');

MarkdownStyleSheet markdownPreviewStyleSheet(
  AppPalette palette, [
  double scale = 1.0,
]) {
  return MarkdownStyleSheet(
    p: TextStyle(
      fontSize: 16 * scale,
      height: 1.75,
      color: palette.textBody,
    ),
    h1: TextStyle(
      fontSize: 26 * scale,
      height: 1.35,
      fontWeight: FontWeight.w700,
      color: palette.textStrong,
    ),
    h2: TextStyle(
      fontSize: 22 * scale,
      height: 1.35,
      fontWeight: FontWeight.w700,
      color: palette.textStrong,
    ),
    h3: TextStyle(
      fontSize: 19 * scale,
      height: 1.4,
      fontWeight: FontWeight.w700,
      color: palette.textTitle,
    ),
    h4: TextStyle(
      fontSize: 17 * scale,
      height: 1.4,
      fontWeight: FontWeight.w700,
      color: palette.textTitle,
    ),
    h5: TextStyle(
      fontSize: 16 * scale,
      height: 1.4,
      fontWeight: FontWeight.w600,
      color: palette.textTitle,
    ),
    h6: TextStyle(
      fontSize: 15 * scale,
      height: 1.4,
      fontWeight: FontWeight.w600,
      color: palette.textTitle,
    ),
    strong: const TextStyle(fontWeight: FontWeight.w700),
    em: const TextStyle(fontStyle: FontStyle.italic),
    del: const TextStyle(decoration: TextDecoration.lineThrough),
    a: TextStyle(
      color: palette.primary,
      decoration: TextDecoration.underline,
    ),
    code: TextStyle(
      fontSize: 14 * scale,
      fontFamily: 'monospace',
      backgroundColor: palette.sidebar,
      color: palette.primaryText,
    ),
    listBullet: TextStyle(fontSize: 16 * scale, color: palette.textBody),
    blockquote: TextStyle(
      fontSize: 15 * scale,
      height: 1.7,
      color: palette.textSecondary,
    ),
    blockquotePadding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
    blockquoteDecoration: BoxDecoration(
      color: palette.infoBanner,
      borderRadius: BorderRadius.circular(8),
      border: Border(left: BorderSide(color: palette.primary, width: 3)),
    ),
    codeblockPadding: const EdgeInsets.all(12),
    codeblockDecoration: BoxDecoration(
      color: palette.sidebar,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: palette.divider),
    ),
    horizontalRuleDecoration: BoxDecoration(
      border: Border(top: BorderSide(color: palette.divider, width: 1)),
    ),
    tableHead: TextStyle(
      fontSize: 14 * scale,
      fontWeight: FontWeight.w700,
      color: palette.textStrong,
    ),
    tableBody: TextStyle(
      fontSize: 14 * scale,
      color: palette.textBody,
    ),
    tableBorder: TableBorder.all(color: palette.divider),
    tableCellsPadding: const EdgeInsets.all(8),
    tableCellsDecoration: BoxDecoration(color: palette.surface),
    blockSpacing: 10,
  );
}

/// 预览中的一个渲染分段。
///
/// [headingIndex] 为该分段对应的标题下标；非标题开头的分段为 -1。
class PreviewSection {
  const PreviewSection({required this.text, this.headingIndex = -1});

  final String text;
  final int headingIndex;
}

class _SectionSpan {
  const _SectionSpan(this.start, this.end, this.headingIndex);

  final int start;
  final int end;
  final int headingIndex;
}

/// 将 Markdown 正文拆成适合分段渲染的片段：
/// 优先按标题切分，没有标题或单个标题章节过长时在代码块外的空行处继续切分。
List<PreviewSection> splitPreviewSections(
  String data,
  List<DocumentHeading> headings, {
  int softLimit = previewSectionSoftLimit,
}) {
  if (data.isEmpty) return const <PreviewSection>[];
  final spans = <_SectionSpan>[];
  if (headings.isEmpty) {
    spans.add(_SectionSpan(0, data.length, -1));
  } else {
    if (headings.first.offset > 0) {
      spans.add(_SectionSpan(0, headings.first.offset, -1));
    }
    for (var i = 0; i < headings.length; i++) {
      final end =
          i + 1 < headings.length ? headings[i + 1].offset : data.length;
      spans.add(_SectionSpan(headings[i].offset, end, i));
    }
  }

  final sections = <PreviewSection>[];
  for (final span in spans) {
    final text = data.substring(span.start, span.end);
    if (text.trim().isEmpty) continue;
    final pieces = _splitSpan(text, softLimit);
    for (var i = 0; i < pieces.length; i++) {
      sections.add(
        PreviewSection(
          text: pieces[i],
          headingIndex: i == 0 ? span.headingIndex : -1,
        ),
      );
    }
  }
  return sections;
}

List<String> _splitSpan(String text, int softLimit) {
  if (softLimit <= 0 || text.length <= softLimit) return <String>[text];
  final pieces = <String>[];
  var start = 0;
  while (text.length - start > softLimit) {
    final cut = _findSafeCut(text, start, softLimit);
    if (cut == null || cut <= start || cut >= text.length) break;
    pieces.add(text.substring(start, cut));
    start = cut;
  }
  if (start < text.length) pieces.add(text.substring(start));
  return pieces;
}

/// 在代码块之外的第一个空行处寻找切点，避免把代码块切断。
int? _findSafeCut(String text, int start, int softLimit) {
  final threshold = start + softLimit;
  var pos = start;
  var inFence = false;
  var fenceChar = '';
  var sawFence = false;

  while (pos < text.length) {
    final lineEnd = text.indexOf('\n', pos);
    final contentEnd = lineEnd == -1 ? text.length : lineEnd;
    final rawLine = text.substring(pos, contentEnd);
    final line = rawLine.endsWith('\r')
        ? rawLine.substring(0, rawLine.length - 1)
        : rawLine;
    final lineNext = lineEnd == -1 ? text.length : lineEnd + 1;

    final fence = _fencePattern.firstMatch(line);
    if (fence != null) {
      sawFence = true;
      final marker = fence.group(1) ?? '';
      final markerChar = marker.isNotEmpty ? marker[0] : '';
      if (!inFence) {
        inFence = true;
        fenceChar = markerChar;
      } else if (markerChar == fenceChar) {
        inFence = false;
        fenceChar = '';
      }
    } else if (!inFence && line.trim().isEmpty && lineNext >= threshold) {
      return lineNext;
    }
    pos = lineNext;
  }

  // 全文没有安全空行时：若从未出现代码块，允许在阈值附近硬切；
  // 出现过代码块则保持整段，避免破坏代码块渲染。
  if (sawFence) return null;
  if (threshold >= text.length) return null;
  var cut = threshold;
  final lastNewline = text.lastIndexOf('\n', threshold - 1);
  if (lastNewline > start) cut = lastNewline + 1;
  if (cut >= text.length) return null;
  if (cut > start + 1) {
    final prev = text.codeUnitAt(cut - 1);
    final next = text.codeUnitAt(cut);
    if (prev >= 0xD800 && prev <= 0xDBFF && next >= 0xDC00 && next <= 0xDFFF) {
      cut -= 1;
    }
  }
  return cut;
}

/// 分段渲染 Markdown，长文档先渲染前几段，滚动到底部或点击按钮再继续加载。
class MarkdownPreview extends StatefulWidget {
  const MarkdownPreview({
    Key? key,
    required this.data,
    required this.palette,
    required this.headings,
    required this.headingKeys,
    this.scale = 1.0,
    this.initialSections = defaultVisiblePreviewSections,
    this.loadMoreSections = defaultLoadMorePreviewSections,
    this.softLimit = previewSectionSoftLimit,
    this.imageDirectory,
  }) : super(key: key);

  final String data;
  final AppPalette palette;
  final List<DocumentHeading> headings;
  final List<GlobalKey> headingKeys;
  final double scale;
  final int initialSections;
  final int loadMoreSections;
  final int softLimit;

  /// 本地图片所在目录（默认使用 [NoteImageStore.baseDirectory]）。
  final String? imageDirectory;

  @override
  MarkdownPreviewState createState() => MarkdownPreviewState();
}

class MarkdownPreviewState extends State<MarkdownPreview> {
  late List<PreviewSection> _sections;
  late int _visibleCount;

  @override
  void initState() {
    super.initState();
    _rebuildSections();
  }

  @override
  void didUpdateWidget(covariant MarkdownPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = oldWidget.data != widget.data ||
        oldWidget.headings != widget.headings ||
        oldWidget.softLimit != widget.softLimit;
    if (changed) {
      _rebuildSections();
    }
  }

  void _rebuildSections() {
    _sections = splitPreviewSections(
      widget.data,
      widget.headings,
      softLimit: widget.softLimit,
    );
    final initial = widget.initialSections < 1 ? 1 : widget.initialSections;
    _visibleCount = _sections.length < initial ? _sections.length : initial;
  }

  bool get hasMoreSections => _visibleCount < _sections.length;

  /// 再渲染下一批分段。
  void loadMore() {
    if (!hasMoreSections) return;
    setState(() {
      final next = _visibleCount + widget.loadMoreSections;
      _visibleCount = next >= _sections.length ? _sections.length : next;
    });
  }

  /// 确保指定标题已渲染并滚动到可见位置，供文档目录跳转使用。
  Future<void> ensureHeadingVisible(int headingIndex) async {
    final sectionIndex = _sections.indexWhere(
      (section) => section.headingIndex == headingIndex,
    );
    if (sectionIndex < 0) return;
    if (sectionIndex >= _visibleCount) {
      setState(() => _visibleCount = sectionIndex + 1);
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!mounted) return;
    final key = headingIndex < widget.headingKeys.length
        ? widget.headingKeys[headingIndex]
        : null;
    final headingContext = key?.currentContext;
    if (headingContext == null) return;
    await Scrollable.ensureVisible(
      headingContext,
      alignment: 0.05,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = markdownPreviewStyleSheet(widget.palette, widget.scale);
    final children = <Widget>[];
    for (var i = 0; i < _visibleCount && i < _sections.length; i++) {
      final section = _sections[i];
      final body = MarkdownBody(
        data: section.text,
        selectable: true,
        fitContent: false,
        styleSheet: style,
        imageBuilder: (uri, title, alt) => NoteImage(
          source: uri.toString(),
          title: title,
          alt: alt,
          palette: widget.palette,
          imageDirectory: widget.imageDirectory,
        ),
      );
      final headingIndex = section.headingIndex;
      if (headingIndex >= 0 && headingIndex < widget.headingKeys.length) {
        children.add(
          KeyedSubtree(
            key: widget.headingKeys[headingIndex],
            child: body,
          ),
        );
      } else {
        children.add(body);
      }
    }

    if (hasMoreSections) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Center(
            child: TextButton(
              onPressed: loadMore,
              child: Text(
                '继续加载剩余内容（已显示 $_visibleCount / ${_sections.length} 段）',
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

/// 渲染笔记中的图片：支持网络图片、应用图片目录中的本地图片与 data URI。
///
/// 图片不存在或加载失败时显示占位提示，不影响其余正文渲染。
class NoteImage extends StatelessWidget {
  const NoteImage({
    Key? key,
    required this.source,
    required this.palette,
    this.title,
    this.alt,
    this.imageDirectory,
  }) : super(key: key);

  final String source;
  final AppPalette palette;
  final String? title;
  final String? alt;
  final String? imageDirectory;

  @override
  Widget build(BuildContext context) {
    final src = source.trim();
    if (src.isEmpty) return _placeholder('图片地址为空');
    final lower = src.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return _frame(
        Image.network(
          src,
          fit: BoxFit.scaleDown,
          errorBuilder: (context, error, stackTrace) => _placeholder('网络图片加载失败'),
        ),
      );
    }
    if (lower.startsWith('data:')) {
      final bytes = _decodeDataUri(src);
      if (bytes == null) return _placeholder('不支持的图片数据');
      return _frame(
        Image.memory(
          bytes,
          fit: BoxFit.scaleDown,
          errorBuilder: (context, error, stackTrace) => _placeholder('图片无法显示'),
        ),
      );
    }
    final path = NoteImageStore.resolveImagePath(
      src,
      directory: imageDirectory,
    );
    if (path == null || !File(path).existsSync()) {
      final label = (alt != null && alt!.trim().isNotEmpty)
          ? alt!.trim()
          : '未找到图片文件';
      return _placeholder('图片不存在：$label');
    }
    return _frame(
      Image.file(
        File(path),
        fit: BoxFit.scaleDown,
        errorBuilder: (context, error, stackTrace) => _placeholder('图片无法显示'),
      ),
    );
  }

  Widget _frame(Widget image) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final fallbackWidth = MediaQuery.of(context).size.width - 72;
          final maxWidth = constraints.hasBoundedWidth
              ? constraints.maxWidth
              : (fallbackWidth > 120 ? fallbackWidth : 120.0);
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: maxWidth,
              maxHeight: 560,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: image,
            ),
          );
        },
      ),
    );
  }

  Widget _placeholder(String message) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: palette.sidebar,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.divider),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.broken_image_outlined, size: 16, color: palette.textMuted),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: palette.textMuted),
            ),
          ),
        ],
      ),
    );
  }

  static Uint8List? _decodeDataUri(String source) {
    final comma = source.indexOf(',');
    if (comma < 0) return null;
    final header = source.substring(0, comma).toLowerCase();
    final payload = source.substring(comma + 1);
    try {
      if (header.contains(';base64')) {
        return base64Decode(payload);
      }
      return Uint8List.fromList(Uri.decodeComponent(payload).codeUnits);
    } catch (_) {
      return null;
    }
  }
}
