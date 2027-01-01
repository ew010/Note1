import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pasteboard/pasteboard.dart';

import 'markdown_preview.dart';
import 'note_images.dart';
import 'rich_html.dart';
import 'theme.dart';

/// 正文中的一段样式区间（UTF-16 字符偏移）。
class RichStyleRange {
  const RichStyleRange(this.start, this.end, this.style);

  final int start;
  final int end;
  final RichSpanStyle style;
}

class _OffsetSpan {
  const _OffsetSpan(this.start, this.end, this.span);

  final int start;
  final int end;
  final RichSpan span;
}

/// 支持自定义行内样式（字体颜色、字号、粗体等）的文本控制器。
///
/// Flutter 的 EditableText 会调用 [buildTextSpan] 绘制文本，
/// 因此选中文字设置颜色后可直接看到真实的彩色文字，而不是 Markdown 符号。
class RichTextEditingController extends TextEditingController {
  List<RichStyleRange> _ranges = <RichStyleRange>[];

  List<RichStyleRange> get ranges => List.unmodifiable(_ranges);

  void setRanges(List<RichStyleRange> ranges) {
    _ranges = ranges;
    notifyListeners();
  }

  /// 对 [start, end) 区间应用样式。
  ///
  /// 约定：`color: ''` 表示清除该区间颜色，`fontSize: 0` 表示恢复默认字号。
  void applyStyle(int start, int end, RichSpanStyle delta) {
    if (end <= start || text.isEmpty) return;
    final from = start.clamp(0, text.length);
    final toEnd = end.clamp(0, text.length);
    if (toEnd <= from) return;
    final clearColor = delta.color == '';
    final clearFontSize = delta.fontSize == 0;
    final effective = clearColor || clearFontSize
        ? RichSpanStyle(
            color: clearColor ? null : delta.color,
            fontSize: clearFontSize ? null : delta.fontSize,
            bold: delta.bold,
            italic: delta.italic,
            underline: delta.underline,
            strike: delta.strike,
            code: delta.code,
            link: delta.link,
          )
        : delta;
    RichSpanStyle overlapStyle(RichSpanStyle original) {
      final merged = original.merge(effective);
      if (!clearColor && !clearFontSize) return merged;
      return RichSpanStyle(
        color: clearColor ? null : merged.color,
        fontSize: clearFontSize ? null : merged.fontSize,
        bold: merged.bold,
        italic: merged.italic,
        underline: merged.underline,
        strike: merged.strike,
        code: merged.code,
        link: merged.link,
      );
    }

    final next = <RichStyleRange>[];
    for (final range in _ranges) {
      if (range.end <= from || range.start >= toEnd) {
        next.add(range);
        continue;
      }
      if (range.start < from) {
        next.add(RichStyleRange(range.start, from, range.style));
      }
      if (range.end > toEnd) {
        next.add(RichStyleRange(toEnd, range.end, range.style));
      }
      next.add(RichStyleRange(from, toEnd, overlapStyle(range.style)));
    }
    if (!next.any((r) => r.start == from && r.end == toEnd)) {
      next.add(RichStyleRange(from, toEnd, effective));
    }
    _ranges = _mergeRanges(next);
    notifyListeners();
  }

  List<RichStyleRange> _mergeRanges(List<RichStyleRange> input) {
    final sorted = [...input]..sort((a, b) => a.start.compareTo(b.start));
    final merged = <RichStyleRange>[];
    for (final range in sorted) {
      if (merged.isNotEmpty &&
          merged.last.end == range.start &&
          merged.last.style.color == range.style.color &&
          merged.last.style.fontSize == range.style.fontSize &&
          merged.last.style.bold == range.style.bold &&
          merged.last.style.italic == range.style.italic &&
          merged.last.style.underline == range.style.underline &&
          merged.last.style.strike == range.style.strike &&
          merged.last.style.code == range.style.code &&
          merged.last.style.link == range.style.link) {
        merged[merged.length - 1] =
            RichStyleRange(merged.last.start, range.end, range.style);
      } else {
        merged.add(range);
      }
    }
    return merged;
  }

  List<RichSpan> toSpans() =>
      _offsetSpans().map((item) => item.span).toList(growable: false);

  List<_OffsetSpan> _offsetSpans({Set<int> extraBoundaries = const <int>{}}) {
    if (text.isEmpty) return <_OffsetSpan>[];
    final boundaries = <int>{0, text.length, ...extraBoundaries};
    for (final range in _ranges) {
      if (range.start >= 0 && range.start <= text.length) {
        boundaries.add(range.start);
      }
      if (range.end >= 0 && range.end <= text.length) {
        boundaries.add(range.end);
      }
    }
    final points = boundaries.toList()..sort();
    final spans = <_OffsetSpan>[];
    for (var i = 0; i < points.length - 1; i++) {
      final start = points[i];
      final end = points[i + 1];
      if (end <= start) continue;
      var style = const RichSpanStyle();
      for (final range in _ranges) {
        if (range.start <= start && range.end >= end) {
          style = style.merge(range.style);
        }
      }
      spans.add(_OffsetSpan(start, end, RichSpan(text.substring(start, end), style)));
    }
    return spans;
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext? context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final base = style ?? const TextStyle();
    final hasComposing = withComposing &&
        value.composing.isValid &&
        value.isComposingRangeValid;
    final composingStart = hasComposing ? value.composing.start : -1;
    final composingEnd = hasComposing ? value.composing.end : -1;
    final spans = _offsetSpans(
      extraBoundaries: hasComposing
          ? <int>{composingStart, composingEnd}
          : const <int>{},
    );
    if (spans.isEmpty) return TextSpan(style: base, text: text);
    return TextSpan(
      style: base,
      children: [
        for (final item in spans)
          TextSpan(
            text: item.span.text,
            // 行内样式必须覆盖基础样式，否则 TextField 默认文字色会盖掉所选颜色。
            style: base.merge(_styleOf(item.span.style)).merge(
                  hasComposing &&
                          item.start >= composingStart &&
                          item.end <= composingEnd
                      ? const TextStyle(decoration: TextDecoration.underline)
                      : null,
                ),
          ),
      ],
    );
  }

  TextStyle _styleOf(RichSpanStyle style) => TextStyle(
        color: style.color != null ? _parseColor(style.color) : null,
        fontSize: style.fontSize,
        fontWeight: style.bold ? FontWeight.w700 : null,
        fontStyle: style.italic ? FontStyle.italic : null,
        decoration: _decorationOf(style),
        fontFamily: style.code ? 'monospace' : null,
      );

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

class _BlockState {
  _BlockState(this.block)
      : controller = RichTextEditingController(),
        focusNode = FocusNode(),
        key = GlobalKey();

  RichBlock block;
  final RichTextEditingController controller;
  final FocusNode focusNode;
  final GlobalKey key;

  void syncFromBlock() {
    controller.value = TextEditingValue(text: block.text);
    controller.setRanges(_rangesFromSpans(block.spans));
  }

  void dispose() {
    controller.dispose();
    focusNode.dispose();
  }
}

List<RichStyleRange> _rangesFromSpans(List<RichSpan> spans) {
  final ranges = <RichStyleRange>[];
  var offset = 0;
  for (final span in spans) {
    final end = offset + span.text.length;
    if (!span.style.isEmpty) {
      ranges.add(RichStyleRange(offset, end, span.style));
    }
    offset = end;
  }
  return ranges;
}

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

/// 所见即所得富文本编辑器：支持字体颜色、字号、行内样式、图片与剪贴板粘贴。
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
  }) : super(key: key);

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
  late String _source;
  List<_BlockState> _blocks = <_BlockState>[];
  int _focusedIndex = -1;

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

  /// 保证至少有一个可输入块，且末尾空行也有对应块。
  List<RichBlock> _parseBlocks(String html) {
    final blocks = parseRichHtml(html);
    if (blocks.isEmpty) {
      blocks.add(RichBlock(kind: RichBlockKind.paragraph));
      return blocks;
    }
    final last = blocks.last;
    if (last.kind == RichBlockKind.paragraph &&
        last.text.isEmpty &&
        last.spans.isEmpty) {
      return blocks;
    }
    blocks.add(RichBlock(kind: RichBlockKind.paragraph));
    return blocks;
  }

  void _rebuildStates(List<RichBlock> blocks, {int? focusIndex}) {
    for (final block in _blocks) {
      block.dispose();
    }
    _blocks = blocks.map((block) {
      final state = _BlockState(block);
      state.syncFromBlock();
      return state;
    }).toList();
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
    // 必须同步 _source：否则输入后父组件 setState 时 didUpdateWidget
    // 会误判为外部改写而销毁所有块控制器，打断中文输入法组合并清空选区。
    _source = serializeRichHtml(
      _blocks.map((state) => state.block).toList(),
    );
    widget.onChanged(_source);
  }

  void _onBlockTextChanged(int index) {
    if (index >= _blocks.length) return;
    final state = _blocks[index];
    final old = state.block;
    final newText = state.controller.text;
    if (newText == old.text) return;
    // 中文等输入法组合期间不要把拼音中间态同步到正文/数据库，
    // 等候选字上屏（composing 结束）后再统一落定。
    if (state.controller.value.composing.isValid) return;

    // 输入换行时拆分为新的富文本块，提供自然的换行体验。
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

    state.block = old.copyWith(spans: state.controller.toSpans());
    _emitSource();
  }

  void _replaceSource(String nextHtml, {int? focusIndex, int? cursor}) {
    final target = focusIndex ?? _focusedIndex;
    final selection = target >= 0 &&
            target < _blocks.length &&
            _blocks[target].block.isTextEditable
        ? _blocks[target].controller.selection
        : null;
    _source = nextHtml;
    _rebuildStates(_parseBlocks(nextHtml));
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

  /// 对当前焦点块的选区应用行内样式（字体颜色、字号、粗体等）。
  void applyStyle(RichSpanStyle delta) {
    final index = _focusedIndex;
    if (index < 0 || index >= _blocks.length || widget.readOnly) return;
    final state = _blocks[index];
    if (!state.block.isTextEditable) return;
    final selection = state.controller.selection;
    if (selection.isCollapsed) {
      widget.onImageError?.call('请先选中要设置样式的文字');
      return;
    }
    state.controller.applyStyle(selection.start, selection.end, delta);
    state.block = state.block.copyWith(spans: state.controller.toSpans());
    _emitSource();
  }

  /// 切换当前块类型。
  void changeBlockKind(int index, RichBlockKind kind) {
    if (index < 0 || index >= _blocks.length || widget.readOnly) return;
    final state = _blocks[index];
    if (!state.block.isTextEditable || state.block.kind == kind) return;
    state.block = state.block.copyWith(kind: kind);
    _replaceSource(
      serializeRichHtml(_blocks.map((s) => s.block).toList()),
      focusIndex: index,
    );
  }

  /// 在当前块之后插入图片块，返回插入数量。
  int insertImages(List<String> references) {
    if (references.isEmpty || widget.readOnly) return 0;
    final insertAt = (_focusedIndex >= 0 && _focusedIndex < _blocks.length)
        ? _focusedIndex + 1
        : _blocks.length;
    final next = List<RichBlock>.from(_blocks.map((state) => state.block));
    for (final ref in references) {
      next.insert(insertAt, RichBlock(kind: RichBlockKind.image, imageRef: ref));
    }
    _replaceSource(serializeRichHtml(next), focusIndex: -1);
    return references.length;
  }

  void removeImageBlock(int index) {
    if (index < 0 || index >= _blocks.length || widget.readOnly) return;
    if (_blocks[index].block.kind != RichBlockKind.image) return;
    final next = List<RichBlock>.from(_blocks.map((s) => s.block));
    next.removeAt(index);
    _replaceSource(
      serializeRichHtml(next),
      focusIndex: index > 0 ? index - 1 : 0,
    );
  }

  /// 按目录标题序号滚动到对应标题块。
  void scrollToHeading(int headingIndex) {
    if (headingIndex < 0) return;
    var count = 0;
    for (var i = 0; i < _blocks.length; i++) {
      if (_blocks[i].block.isHeading) {
        if (count == headingIndex) {
          final context = _blocks[i].key.currentContext;
          if (context != null) {
            Scrollable.ensureVisible(
              context,
              duration: const Duration(milliseconds: 220),
              alignment: 0.15,
            );
          }
          return;
        }
        count++;
      }
    }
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
    final index = _focusedIndex >= 0 && _focusedIndex < _blocks.length
        ? _focusedIndex
        : 0;
    if (index >= _blocks.length || !_blocks[index].block.isTextEditable) return;
    final controller = _blocks[index].controller;
    final selection = controller.selection;
    final start = selection.start.clamp(0, controller.text.length);
    final end = selection.end.clamp(start, controller.text.length);
    controller.value = TextEditingValue(
      text:
          '${controller.text.substring(0, start)}$text${controller.text.substring(end)}',
      selection: TextSelection.collapsed(
        offset: (start + text.length)
            .clamp(0, controller.text.length + text.length),
      ),
    );
  }

  void _splitBlockAtNewline(int index, int breakAt) {
    if (index >= _blocks.length) return;
    final state = _blocks[index];
    final old = state.block;
    if (!old.isTextEditable) return;
    final text = state.controller.text;
    if (breakAt < 0 || breakAt >= text.length) return;
    final newKind = old.kind == RichBlockKind.bullet ||
            old.kind == RichBlockKind.numbered
        ? old.kind
        : RichBlockKind.paragraph;
    final nextOrdinal =
        old.kind == RichBlockKind.numbered ? old.ordinal + 1 : 1;
    final next = List<RichBlock>.from(_blocks.map((s) => s.block));
    next[index] = old.copyWith(spans: _sliceSpans(old.spans, 0, breakAt));
    next.insert(
      index + 1,
      RichBlock(
        kind: newKind,
        spans: _sliceSpans(old.spans, breakAt + 1, text.length),
        ordinal: nextOrdinal,
      ),
    );
    _replaceSource(serializeRichHtml(next), focusIndex: index + 1, cursor: 0);
  }

  List<RichSpan> _sliceSpans(List<RichSpan> spans, int start, int end) {
    final result = <RichSpan>[];
    var offset = 0;
    for (final span in spans) {
      final spanEnd = offset + span.text.length;
      final from = start > offset ? start : offset;
      final to = end < spanEnd ? end : spanEnd;
      if (to > from) {
        result.add(
          RichSpan(
            span.text.substring(from - offset, to - offset),
            span.style,
          ),
        );
      }
      offset = spanEnd;
    }
    return result;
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
    if (picked == null) return;
    if (picked.isEmpty) {
      applyStyle(const RichSpanStyle(color: ''));
    } else {
      applyStyle(RichSpanStyle(color: picked));
    }
  }

  Future<void> _showFontSizePicker() async {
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
    if (picked == null) return;
    applyStyle(RichSpanStyle(fontSize: picked == 0 ? 0 : picked));
  }

  Widget _buildToolbar() {
    final palette = widget.palette;
    final current = _focusedIndex >= 0 && _focusedIndex < _blocks.length
        ? _blocks[_focusedIndex].block
        : null;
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
                () => changeBlockKind(_focusedIndex, RichBlockKind.paragraph),
                active: current?.kind == RichBlockKind.paragraph),
            _toolButton('一级标题', Icons.title,
                () => changeBlockKind(_focusedIndex, RichBlockKind.heading1),
                active: current?.kind == RichBlockKind.heading1),
            _toolButton('二级标题', Icons.format_size,
                () => changeBlockKind(_focusedIndex, RichBlockKind.heading2),
                active: current?.kind == RichBlockKind.heading2),
            _toolButton('三级标题', Icons.subject,
                () => changeBlockKind(_focusedIndex, RichBlockKind.heading3),
                active: current?.kind == RichBlockKind.heading3),
            _toolButton('无序列表', Icons.format_list_bulleted,
                () => changeBlockKind(_focusedIndex, RichBlockKind.bullet),
                active: current?.kind == RichBlockKind.bullet),
            _toolButton('有序列表', Icons.format_list_numbered,
                () => changeBlockKind(_focusedIndex, RichBlockKind.numbered),
                active: current?.kind == RichBlockKind.numbered),
            _toolButton('引用', Icons.format_quote,
                () => changeBlockKind(_focusedIndex, RichBlockKind.quote),
                active: current?.kind == RichBlockKind.quote),
            _toolButton('代码块', Icons.data_object,
                () => changeBlockKind(_focusedIndex, RichBlockKind.code),
                active: current?.kind == RichBlockKind.code),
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

  TextStyle _blockTextStyle(RichBlock block) {
    final scale = widget.scale;
    final palette = widget.palette;
    switch (block.kind) {
      case RichBlockKind.heading1:
        return TextStyle(
            fontSize: 24 * scale,
            fontWeight: FontWeight.w700,
            color: palette.textStrong);
      case RichBlockKind.heading2:
        return TextStyle(
            fontSize: 20 * scale,
            fontWeight: FontWeight.w700,
            color: palette.textStrong);
      case RichBlockKind.heading3:
        return TextStyle(
            fontSize: 17 * scale,
            fontWeight: FontWeight.w700,
            color: palette.textStrong);
      case RichBlockKind.code:
        return TextStyle(
            fontSize: 14 * scale,
            height: 1.6,
            color: palette.textBody,
            fontFamily: 'monospace');
      case RichBlockKind.quote:
        return TextStyle(
            fontSize: 15 * scale,
            height: 1.7,
            color: palette.textSecondary);
      default:
        return TextStyle(
            fontSize: 16 * scale, height: 1.75, color: palette.textBody);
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
      readOnly: widget.readOnly,
      minLines: 1,
      maxLines: null,
      keyboardType: TextInputType.multiline,
      style: style,
      decoration: InputDecoration(
        // 只在编辑一篇完全空白的新笔记时显示一次引导文案；
        // 空块（含导入 HTML 的空段落、末尾换行块）与只读模式不显示占位灰字。
        hintText: !widget.readOnly &&
                _blocks.length == 1 &&
                block.kind == RichBlockKind.paragraph &&
                block.text.isEmpty
            ? '开始输入正文，可设置字体颜色、插入或粘贴图片…'
            : null,
        border: InputBorder.none,
        filled: false,
        contentPadding: EdgeInsets.zero,
      ),
      onTap: () => setState(() => _focusedIndex = index),
      onEditingComplete: () {},
      onSubmitted: (_) {},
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
              source: block.imageRef ?? '',
              alt: block.imageAlt,
              palette: palette,
              imageDirectory: widget.imageDirectory,
            ),
            if (!widget.readOnly)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  key: Key('remove-image-$index'),
                  onPressed: () => removeImageBlock(index),
                  icon: Icon(Icons.delete_outline,
                      size: 16, color: palette.textMuted),
                  label: Text('删除图片',
                      style: TextStyle(fontSize: 12, color: palette.textMuted)),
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
              child: Text('•',
                  style: TextStyle(
                      fontSize: 16 * widget.scale, color: palette.primary)),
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
              child: Text('${block.ordinal}.',
                  style: TextStyle(
                      fontSize: 16 * widget.scale, color: palette.primary)),
            ),
            Expanded(child: field),
          ],
        );
        break;
      case RichBlockKind.quote:
        content = Container(
          decoration: BoxDecoration(
              border: Border(left: BorderSide(color: palette.primary, width: 3))),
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

    return KeyedSubtree(
      key: state.key,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: block.isHeading ? 10.0 : 4.0),
        child: content,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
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
