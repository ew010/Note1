import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'markdown_format.dart';
import 'markdown_preview.dart';
import 'theme.dart';

/// 富文本编辑器的块类型。
enum RichBlockKind {
  paragraph,
  heading1,
  heading2,
  heading3,
  bullet,
  numbered,
  quote,
  divider,
  code,
  image,
}

/// 富文本块：记录显示文本与在全文 Markdown 中的精确区间，
/// 未修改的块在序列化时保持原文不变，避免往返编辑破坏排版。
class RichBlock {
  const RichBlock({
    required this.kind,
    required this.text,
    required this.start,
    required this.end,
    this.alt = '图片',
    this.ordinal = 1,
  });

  final RichBlockKind kind;
  final String text;
  final int start;
  final int end;
  final String alt;
  final int ordinal;

  RichBlock copyWith({
    RichBlockKind? kind,
    String? text,
    int? start,
    int? end,
    String? alt,
    int? ordinal,
  }) {
    return RichBlock(
      kind: kind ?? this.kind,
      text: text ?? this.text,
      start: start ?? this.start,
      end: end ?? this.end,
      alt: alt ?? this.alt,
      ordinal: ordinal ?? this.ordinal,
    );
  }

  bool get isHeading =>
      kind == RichBlockKind.heading1 ||
      kind == RichBlockKind.heading2 ||
      kind == RichBlockKind.heading3;

  bool get isTextEditable => kind != RichBlockKind.image && kind != RichBlockKind.divider;

  String get prefix {
    switch (kind) {
      case RichBlockKind.heading1:
        return '# ';
      case RichBlockKind.heading2:
        return '## ';
      case RichBlockKind.heading3:
        return '### ';
      case RichBlockKind.bullet:
        return '- ';
      case RichBlockKind.numbered:
        return '$ordinal. ';
      case RichBlockKind.quote:
        return '> ';
      case RichBlockKind.code:
        return '```\n';
      default:
        return '';
    }
  }

  String get suffix => kind == RichBlockKind.code ? '\n```' : '';

  String get raw {
    switch (kind) {
      case RichBlockKind.image:
        return '![${alt.isEmpty ? '图片' : alt}]($text)';
      case RichBlockKind.divider:
        return '---';
      case RichBlockKind.code:
        return '```\n$text\n```';
      default:
        return '$prefix$text';
    }
  }
}

final RegExp _imageLinePattern =
    RegExp(r'^!\[([^\]]*)\]\(\s*<?([^)\s>]+)>?\s*\)$');
final RegExp _dividerPattern = RegExp(r'^\s*(?:-{3,}|\*{3,}|_{3,})\s*$');
final RegExp _headingPattern = RegExp(r'^(#{1,3})\s+(.*)$');
final RegExp _bulletPattern = RegExp(r'^\s*[-*+]\s+(.*)$');
final RegExp _numberedPattern = RegExp(r'^\s*(\d+)\.\s+(.*)$');
final RegExp _quotePattern = RegExp(r'^>\s?(.*)$');

/// 把 Markdown 全文解析为可独立编辑的富文本块。
List<RichBlock> parseRichBlocks(String source) {
  final blocks = <RichBlock>[];
  final lines = source.split('\n');
  var offset = 0;
  RichBlockKind? paragraphKind;
  var paragraphStart = 0;
  var paragraphEnd = 0;
  final paragraphLines = <String>[];
  var numberedOrdinal = 1;

  void flushParagraph() {
    if (paragraphLines.isEmpty) return;
    blocks.add(RichBlock(
      kind: paragraphKind ?? RichBlockKind.paragraph,
      text: paragraphLines.join('\n'),
      start: paragraphStart,
      end: paragraphEnd,
    ));
    paragraphLines.clear();
    paragraphKind = null;
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final lineStart = offset;
    final hasCR = line.endsWith('\r');
    final rawLine = hasCR ? line.substring(0, line.length - 1) : line;
    final lineEnd = lineStart + rawLine.length;
    offset = lineStart + line.length + 1;

    if (rawLine.trimLeft().startsWith('```')) {
      flushParagraph();
      final codeStart = lineStart;
      final codeLines = <String>[];
      var codeEnd = lineEnd;
      var j = i + 1;
      for (; j < lines.length; j++) {
        final inner = lines[j];
        final innerStart = offset;
        final innerHasCR = inner.endsWith('\r');
        final innerRaw = innerHasCR ? inner.substring(0, inner.length - 1) : inner;
        offset = innerStart + inner.length + 1;
        if (innerRaw.trimLeft().startsWith('```')) {
          codeEnd = innerStart + innerRaw.length;
          break;
        }
        codeLines.add(innerRaw);
      }
      blocks.add(RichBlock(
        kind: RichBlockKind.code,
        text: codeLines.join('\n'),
        start: codeStart,
        end: i == j ? lineEnd : codeEnd,
      ));
      i = j;
      continue;
    }

    if (rawLine.trim().isEmpty) {
      flushParagraph();
      continue;
    }

    final imageMatch = _imageLinePattern.firstMatch(rawLine);
    if (imageMatch != null) {
      flushParagraph();
      blocks.add(RichBlock(
        kind: RichBlockKind.image,
        text: imageMatch.group(2) ?? '',
        alt: imageMatch.group(1) ?? '图片',
        start: lineStart,
        end: lineEnd,
      ));
      continue;
    }

    if (_dividerPattern.hasMatch(rawLine)) {
      flushParagraph();
      blocks.add(RichBlock(
        kind: RichBlockKind.divider,
        text: '',
        start: lineStart,
        end: lineEnd,
      ));
      continue;
    }

    final headingMatch = _headingPattern.firstMatch(rawLine);
    if (headingMatch != null) {
      flushParagraph();
      final level = (headingMatch.group(1) ?? '#').length;
      blocks.add(RichBlock(
        kind: level == 1
            ? RichBlockKind.heading1
            : (level == 2 ? RichBlockKind.heading2 : RichBlockKind.heading3),
        text: headingMatch.group(2) ?? '',
        start: lineStart,
        end: lineEnd,
      ));
      continue;
    }

    final bulletMatch = _bulletPattern.firstMatch(rawLine);
    if (bulletMatch != null) {
      flushParagraph();
      blocks.add(RichBlock(
        kind: RichBlockKind.bullet,
        text: bulletMatch.group(1) ?? '',
        start: lineStart,
        end: lineEnd,
      ));
      continue;
    }

    final numberedMatch = _numberedPattern.firstMatch(rawLine);
    if (numberedMatch != null) {
      flushParagraph();
      numberedOrdinal = int.tryParse(numberedMatch.group(1) ?? '1') ?? 1;
      blocks.add(RichBlock(
        kind: RichBlockKind.numbered,
        text: numberedMatch.group(2) ?? '',
        start: lineStart,
        end: lineEnd,
        ordinal: numberedOrdinal,
      ));
      continue;
    }

    final quoteMatch = _quotePattern.firstMatch(rawLine);
    if (quoteMatch != null) {
      flushParagraph();
      blocks.add(RichBlock(
        kind: RichBlockKind.quote,
        text: quoteMatch.group(1) ?? '',
        start: lineStart,
        end: lineEnd,
      ));
      continue;
    }

    if (paragraphLines.isEmpty) {
      paragraphKind = RichBlockKind.paragraph;
      paragraphStart = lineStart;
    }
    paragraphLines.add(rawLine);
    paragraphEnd = lineEnd;
  }
  flushParagraph();

  // 连续编号列表在展示时按自然序号递增。
  var lastNumber = 0;
  for (var i = 0; i < blocks.length; i++) {
    final block = blocks[i];
    if (block.kind == RichBlockKind.numbered) {
      lastNumber++;
      if (block.ordinal != lastNumber) {
        blocks[i] = block.copyWith(ordinal: lastNumber);
      }
    } else {
      lastNumber = 0;
    }
  }
  return blocks;
}

/// 按块重新拼装 Markdown，未编辑的区间直接保留原文。
String serializeRichBlocks(String source, List<RichBlock> blocks) {
  final buffer = StringBuffer();
  var cursor = 0;
  for (final block in blocks) {
    if (block.start < cursor) continue;
    buffer.write(source.substring(cursor, block.start));
    buffer.write(block.raw);
    cursor = block.end;
  }
  buffer.write(source.substring(cursor));
  return buffer.toString();
}

/// 在指定偏移后插入图片块，返回新全文与第一个图片块的索引。
ImageInsertResult insertImageBlocks(
  String source,
  int offset,
  List<String> references,
) {
  final insertAt = offset.clamp(0, source.length);
  var insertion = '';
  for (final ref in references) {
    insertion += '\n\n![图片]($ref)';
  }
  insertion += '\n\n';
  final nextSource =
      source.substring(0, insertAt) + insertion + source.substring(insertAt);
  final blocks = parseRichBlocks(nextSource);
  var firstIndex = -1;
  for (var i = 0; i < blocks.length; i++) {
    if (blocks[i].start >= insertAt && blocks[i].kind == RichBlockKind.image) {
      firstIndex = i;
      break;
    }
  }
  return ImageInsertResult(source: nextSource, firstImageIndex: firstIndex);
}

class ImageInsertResult {
  const ImageInsertResult({
    required this.source,
    required this.firstImageIndex,
  });

  final String source;
  final int firstImageIndex;
}

class _BlockState {
  _BlockState(this.block)
      : controller = TextEditingController(text: block.text),
        focusNode = FocusNode(),
        key = GlobalKey();

  RichBlock block;
  final TextEditingController controller;
  final FocusNode focusNode;
  final GlobalKey key;

  void dispose() {
    controller.dispose();
    focusNode.dispose();
  }
}

/// 富文本块级所见即所得编辑器。
///
/// 底层继续以 Markdown 文本存储，保证搜索、导出、备份、翻译、目录与
/// 图片 ZIP 打包等既有能力完全一致；编辑时按标题、段落、列表、引用、
/// 代码块、图片分块展示，图片直接呈现缩略图，无需手动编写 Markdown 语法。
class RichTextEditor extends StatefulWidget {
  const RichTextEditor({
    Key? key,
    required this.value,
    required this.onChanged,
    required this.scale,
    required this.palette,
    this.imageDirectory,
    this.scrollController,
    this.trailingToolbar,
  }) : super(key: key);

  final String value;
  final ValueChanged<String> onChanged;
  final double scale;
  final AppPalette palette;
  final String? imageDirectory;
  final ScrollController? scrollController;
  final Widget? trailingToolbar;

  @override
  State<RichTextEditor> createState() => RichTextEditorState();
}

class RichTextEditorState extends State<RichTextEditor> {
  late String _source;
  List<_BlockState> _blocks = <_BlockState>[];
  int _focusedIndex = -1;

  /// 解析块，并保证存在可输入的正文块。
  ///
  /// 空笔记如果没有任何块，编辑器只会显示提示文字而没有输入框；
  /// 块末尾按回车产生的空行也会被 [parseRichBlocks] 忽略，导致无法换行分段。
  /// 这两种情况都补一个空段落块，序列化时保持原文不变。
  List<RichBlock> _parseBlocks(String source) {
    final blocks = parseRichBlocks(source);
    if (blocks.isEmpty) {
      blocks.add(const RichBlock(
        kind: RichBlockKind.paragraph,
        text: '',
        start: 0,
        end: 0,
      ));
      return blocks;
    }
    final last = blocks.last;
    if (last.end < source.length) {
      final trailing = source.substring(last.end);
      if (trailing.trim().isEmpty) {
        blocks.add(RichBlock(
          kind: RichBlockKind.paragraph,
          text: '',
          start: source.length,
          end: source.length,
        ));
      }
    }
    return blocks;
  }

  @override
  void initState() {
    super.initState();
    _source = widget.value;
    _rebuildStates(_parseBlocks(_source));
  }

  @override
  void didUpdateWidget(covariant RichTextEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _source) {
      final hadFocus = _focusedIndex;
      final hadSelection = hadFocus >= 0 && hadFocus < _blocks.length
          ? _blocks[hadFocus].controller.selection
          : null;
      _source = widget.value;
      _rebuildStates(_parseBlocks(_source));
      if (hadFocus >= 0 && hadFocus < _blocks.length) {
        _focusedIndex = hadFocus;
        if (hadSelection != null && _blocks[hadFocus].block.isTextEditable) {
          _blocks[hadFocus].controller.selection = hadSelection;
        }
      }
    }
  }

  @override
  void dispose() {
    for (final block in _blocks) {
      block.dispose();
    }
    super.dispose();
  }

  void _rebuildStates(List<RichBlock> blocks, {int? focusIndex}) {
    for (final block in _blocks) {
      block.dispose();
    }
    _blocks = blocks.map((block) => _BlockState(block)).toList();
    for (var i = 0; i < _blocks.length; i++) {
      final index = i;
      _blocks[i].controller.addListener(() => _onBlockTextChanged(index));
      _blocks[i].focusNode.addListener(() {
        if (_blocks[index].focusNode.hasFocus) {
          _focusedIndex = index;
        }
      });
    }
    _focusedIndex = focusIndex ?? -1;
  }

  void _emitSource() {
    widget.onChanged(_source);
  }

  void _onBlockTextChanged(int index) {
    if (index >= _blocks.length) return;
    final state = _blocks[index];
    final old = state.block;
    final newText = state.controller.text;
    if (newText == old.text) return;

    // 输入换行时自动拆分块，提供类似富文本编辑器的回车体验。
    final selection = state.controller.selection;
    if (selection.isCollapsed &&
        newText.length == old.text.length + 1 &&
        selection.start > 0 &&
        selection.start <= newText.length &&
        newText[selection.start - 1] == '\n') {
      final breakAt = selection.start - 1;
      scheduleMicrotask(() {
        if (mounted) _splitBlockAtNewline(index, breakAt);
      });
      return;
    }

    final newRaw = old.kind == RichBlockKind.image
        ? old.raw
        : (old.kind == RichBlockKind.code
            ? '```\n$newText\n```'
            : '${old.prefix}$newText');
    final delta = newRaw.length - (old.end - old.start);
    _source = _source.substring(0, old.start) +
        newRaw +
        _source.substring(old.end);
    state.block = old.copyWith(
      text: newText,
      end: old.start + newRaw.length,
    );
    for (var i = index + 1; i < _blocks.length; i++) {
      final next = _blocks[i].block;
      if (next.start < old.end) continue;
      _blocks[i].block = next.copyWith(
        start: next.start + delta,
        end: next.end + delta,
      );
    }
    _emitSource();
  }

  /// 结构性修改后按新全文重建块，并尽量恢复光标。
  void _replaceSource(String nextSource, {int? focusIndex, int? cursor}) {
    final target = focusIndex ?? _focusedIndex;
    final selection = target >= 0 &&
            target < _blocks.length &&
            _blocks[target].block.isTextEditable
        ? _blocks[target].controller.selection
        : null;
    _source = nextSource;
    _rebuildStates(_parseBlocks(nextSource));
    if (target >= 0 && target < _blocks.length) {
      final block = _blocks[target];
      if (block.block.isTextEditable) {
        final offset = cursor ??
            (selection?.start.clamp(0, block.controller.text.length) ??
                block.controller.text.length);
        block.controller.selection = TextSelection.collapsed(offset: offset);
        _focusedIndex = target;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) block.focusNode.requestFocus();
        });
      }
    }
    _emitSource();
  }

  /// 把当前块切换为另一种块类型（保留文本内容）。
  void changeBlockKind(int index, RichBlockKind kind) {
    if (index < 0 || index >= _blocks.length) return;
    final state = _blocks[index];
    final old = state.block;
    if (!old.isTextEditable || old.kind == kind) return;
    final next = old.copyWith(kind: kind, ordinal: 1);
    final nextSource = _source.substring(0, old.start) +
        next.raw +
        _source.substring(old.end);
    _replaceSource(nextSource, focusIndex: index);
  }

  /// 在当前块之后插入一个或多个图片块，返回插入数量。
  int insertImages(List<String> references) {
    if (references.isEmpty) return 0;
    final insertAt = _focusedIndex >= 0 && _focusedIndex < _blocks.length
        ? _blocks[_focusedIndex].block.end
        : _source.length;
    final result = insertImageBlocks(_source, insertAt, references);
    _replaceSource(result.source, focusIndex: -1);
    if (result.firstImageIndex >= 0) {
      _scrollToBlock(result.firstImageIndex);
    }
    return references.length;
  }

  /// 删除指定图片块（同时清理紧随其后的一个空行，避免留下空白）。
  void removeImageBlock(int index) {
    if (index < 0 || index >= _blocks.length) return;
    final block = _blocks[index].block;
    if (block.kind != RichBlockKind.image) return;
    var end = block.end;
    final remaining = _source.substring(end);
    if (remaining.startsWith('\n\n')) {
      end += 2;
    } else if (remaining.startsWith('\r\n\r\n')) {
      end += 4;
    } else if (remaining.startsWith('\n')) {
      end += 1;
    }
    var start = block.start;
    final before = _source.substring(0, start);
    if (before.endsWith('\n\n')) {
      start -= 2;
    } else if (before.endsWith('\r\n\r\n')) {
      start -= 4;
    }
    _replaceSource(
      _source.substring(0, start) + _source.substring(end),
      focusIndex: index > 0 ? index - 1 : 0,
    );
  }

  /// 对当前焦点块应用行内 Markdown 格式。
  void applyFormat(MarkdownFormat format) {
    final index = _focusedIndex;
    if (index < 0 || index >= _blocks.length) return;
    final state = _blocks[index];
    if (!state.block.isTextEditable) return;
    applyMarkdownFormat(state.controller, format);
  }

  /// 按目录中的标题序号滚动到对应标题块。
  void scrollToHeading(int headingIndex) {
    if (headingIndex < 0) return;
    var count = 0;
    var target = -1;
    for (var i = 0; i < _blocks.length; i++) {
      if (_blocks[i].block.isHeading) {
        if (count == headingIndex) {
          target = i;
          break;
        }
        count++;
      }
    }
    if (target < 0) {
      // 未构建的远距标题：按块位置比例做一次近似滚动。
      final controller = widget.scrollController;
      if (controller != null && controller.hasClients && _blocks.isNotEmpty) {
        final ratio = (headingIndex + 1) / (count + 1);
        final position = controller.position;
        controller.jumpTo(
          (position.maxScrollExtent * ratio).clamp(0.0, position.maxScrollExtent),
        );
      }
      return;
    }
    _scrollToBlock(target);
  }

  void _scrollToBlock(int index) {
    if (index < 0 || index >= _blocks.length) return;
    final context = _blocks[index].key.currentContext;
    if (context != null) {
      Scrollable.ensureVisible(
        context,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        alignment: 0.15,
      );
    }
  }

  /// 在当前块的光标换行处拆分出新的富文本块。
  void _splitBlockAtNewline(int index, int breakAt) {
    if (index >= _blocks.length) return;
    final state = _blocks[index];
    final old = state.block;
    if (!old.isTextEditable) return;
    final text = state.controller.text;
    if (breakAt < 0 || breakAt >= text.length) return;
    final before = text.substring(0, breakAt);
    final after = text.substring(breakAt + 1);
    final newKind = old.kind == RichBlockKind.bullet ||
            old.kind == RichBlockKind.numbered
        ? old.kind
        : RichBlockKind.paragraph;
    final nextOrdinal =
        old.kind == RichBlockKind.numbered ? old.ordinal + 1 : 1;
    final newBlock = RichBlock(
      kind: newKind,
      text: after,
      start: 0,
      end: 0,
      ordinal: nextOrdinal,
    );
    final updatedCurrent = old.copyWith(text: before);
    final nextSource = '${_source.substring(0, old.start)}'
        '${updatedCurrent.raw}\n${newBlock.raw}'
        '${_source.substring(old.end)}';
    _replaceSource(
      nextSource,
      focusIndex: index + 1,
      cursor: 0,
    );
  }

  Widget _formatButton(
    String label,
    IconData icon,
    MarkdownFormat format,
  ) {
    return Tooltip(
      message: label,
      child: IconButton(
        onPressed: () => applyFormat(format),
        icon: Icon(icon, size: 19, color: widget.palette.textSecondary),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Widget _kindButton(String label, IconData icon, RichBlockKind kind) {
    final active = _focusedIndex >= 0 &&
        _focusedIndex < _blocks.length &&
        _blocks[_focusedIndex].block.kind == kind;
    return Tooltip(
      message: label,
      child: IconButton(
        onPressed: () {
          if (_focusedIndex >= 0) changeBlockKind(_focusedIndex, kind);
        },
        icon: Icon(
          icon,
          size: 19,
          color: active ? widget.palette.primary : widget.palette.textSecondary,
        ),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Widget _buildToolbar() {
    final palette = widget.palette;
    return Container(
      height: 44,
      color: palette.sidebar,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          _kindButton('正文', Icons.notes, RichBlockKind.paragraph),
          _kindButton('一级标题', Icons.title, RichBlockKind.heading1),
          _kindButton('二级标题', Icons.format_size, RichBlockKind.heading2),
          _kindButton('三级标题', Icons.format_size, RichBlockKind.heading3),
          _kindButton('无序列表', Icons.format_list_bulleted, RichBlockKind.bullet),
          _kindButton('有序列表', Icons.format_list_numbered, RichBlockKind.numbered),
          _kindButton('引用', Icons.format_quote, RichBlockKind.quote),
          _kindButton('代码块', Icons.data_object, RichBlockKind.code),
          Container(
            width: 1,
            height: 22,
            margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 11),
            color: palette.divider,
          ),
          _formatButton(shortcutLabel('粗体 Ctrl+B'), Icons.format_bold,
              MarkdownFormat.bold),
          _formatButton(shortcutLabel('斜体 Ctrl+I'), Icons.format_italic,
              MarkdownFormat.italic),
          _formatButton(shortcutLabel('删除线 Ctrl+Shift+X'),
              Icons.format_strikethrough, MarkdownFormat.strikethrough),
          _formatButton(shortcutLabel('行内代码 Ctrl+E'), Icons.code,
              MarkdownFormat.inlineCode),
          _formatButton(shortcutLabel('链接 Ctrl+K'), Icons.link,
              MarkdownFormat.link),
          if (widget.trailingToolbar != null) widget.trailingToolbar!,
        ],
      ),
    );
  }

  TextStyle _blockTextStyle(RichBlock block) {
    final scale = widget.scale;
    final palette = widget.palette;
    switch (block.kind) {
      case RichBlockKind.heading1:
        return TextStyle(
            fontSize: 24 * scale, fontWeight: FontWeight.w700, color: palette.textStrong);
      case RichBlockKind.heading2:
        return TextStyle(
            fontSize: 20 * scale, fontWeight: FontWeight.w700, color: palette.textStrong);
      case RichBlockKind.heading3:
        return TextStyle(
            fontSize: 17 * scale, fontWeight: FontWeight.w700, color: palette.textStrong);
      case RichBlockKind.code:
        return TextStyle(
            fontSize: 14 * scale, height: 1.6, color: palette.textBody, fontFamily: 'monospace');
      case RichBlockKind.quote:
        return TextStyle(
            fontSize: 15 * scale, height: 1.7, color: palette.textSecondary);
      default:
        return TextStyle(fontSize: 16 * scale, height: 1.75, color: palette.textBody);
    }
  }

  Widget _buildBlock(int index) {
    final state = _blocks[index];
    final block = state.block;
    final palette = widget.palette;
    final style = _blockTextStyle(block);
    final field = TextField(
      key: Key('rich-block-$index'),
      controller: state.controller,
      focusNode: state.focusNode,
      minLines: 1,
      maxLines: null,
      keyboardType: TextInputType.multiline,
      style: style,
      decoration: InputDecoration(
        hintText: _blocks.length == 1 &&
                block.kind == RichBlockKind.paragraph &&
                block.text.isEmpty
            ? '开始输入正文，富文本模式支持直接插入图片…'
            : '输入内容…',
        border: InputBorder.none,
        filled: false,
        contentPadding: EdgeInsets.zero,
      ),
      onTap: () => setState(() => _focusedIndex = index),
    );

    Widget content;
    switch (block.kind) {
      case RichBlockKind.divider:
        content = Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Divider(color: palette.divider, height: 1),
        );
        break;
      case RichBlockKind.image:
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            NoteImage(
              source: block.text,
              alt: block.alt,
              palette: palette,
              imageDirectory: widget.imageDirectory,
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: Key('remove-image-$index'),
                onPressed: () => removeImageBlock(index),
                icon: Icon(Icons.delete_outline, size: 16, color: palette.textMuted),
                label: Text('删除图片', style: TextStyle(fontSize: 12, color: palette.textMuted)),
              ),
            ),
          ],
        );
        break;
      case RichBlockKind.bullet:
        content = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 22,
              child: Text('•', style: TextStyle(fontSize: 16 * widget.scale, color: palette.primary)),
            ),
            Expanded(child: field),
          ],
        );
        break;
      case RichBlockKind.numbered:
        content = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 26,
              child: Text('${block.ordinal}.', style: TextStyle(fontSize: 16 * widget.scale, color: palette.primary)),
            ),
            Expanded(child: field),
          ],
        );
        break;
      case RichBlockKind.quote:
        content = Container(
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: palette.primary, width: 3)),
          ),
          padding: const EdgeInsets.only(left: 12),
          child: field,
        );
        break;
      case RichBlockKind.code:
        content = Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: palette.sidebar,
            borderRadius: BorderRadius.circular(8),
          ),
          child: field,
        );
        break;
      default:
        content = field;
    }

    final verticalPadding = block.isHeading ? 10.0 : 4.0;
    return KeyedSubtree(
      key: state.key,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: verticalPadding),
        child: content,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: <LogicalKeySet, Intent>{
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyB):
            const MarkdownFormatIntent(MarkdownFormat.bold),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyB):
            const MarkdownFormatIntent(MarkdownFormat.bold),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyI):
            const MarkdownFormatIntent(MarkdownFormat.italic),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyI):
            const MarkdownFormatIntent(MarkdownFormat.italic),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyE):
            const MarkdownFormatIntent(MarkdownFormat.inlineCode),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyE):
            const MarkdownFormatIntent(MarkdownFormat.inlineCode),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyK):
            const MarkdownFormatIntent(MarkdownFormat.link),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyK):
            const MarkdownFormatIntent(MarkdownFormat.link),
      },
      child: Actions(
        actions: {
          MarkdownFormatIntent: _RichFormatAction(applyFormat),
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: widget.palette.divider)),
              ),
              child: _buildToolbar(),
            ),
            Expanded(
              child: ListView.builder(
                controller: widget.scrollController,
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
                itemCount: _blocks.length,
                itemBuilder: (context, index) => _buildBlock(index),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RichFormatAction extends Action<MarkdownFormatIntent> {
  _RichFormatAction(this.onFormat);

  final void Function(MarkdownFormat format) onFormat;

  @override
  void invoke(MarkdownFormatIntent intent) => onFormat(intent.format);
}
