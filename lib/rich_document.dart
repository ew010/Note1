import 'rich_html.dart';

/// 插入内联图片的结果。
class RichImageInsert {
  const RichImageInsert(this.document, this.offset);

  final RichDocument document;
  final int offset;
}

/// 连续画布中某一行的块格式。
class RichLineFormat {
  const RichLineFormat(this.kind, {this.ordinal = 1});

  final RichBlockKind kind;
  final int ordinal;

  /// 行首可见前缀（作为真实字符写入文本，保证光标与选区偏移精确）。
  String get prefix {
    switch (kind) {
      case RichBlockKind.bullet:
        return '• ';
      case RichBlockKind.numbered:
        return '$ordinal. ';
      case RichBlockKind.quote:
        return '│ ';
      case RichBlockKind.divider:
        return '────────';
      default:
        return '';
    }
  }
}

/// 连续文本中的行内样式范围。
class RichStyleRange {
  const RichStyleRange(this.start, this.end, this.style);

  final int start;
  final int end;
  final RichSpanStyle style;
}

/// 连续文本中的内联图片。
class RichInlineImage {
  const RichInlineImage(this.offset, this.ref, [this.alt = '图片']);

  /// 指向 text 中 richImagePlaceholder 的位置。
  final int offset;
  final String ref;
  final String alt;
}

/// 连续画布富文本文档：整篇只有一段连续文本，
/// 行内样式、行级格式与内联图片都通过字符偏移附着在文本上。
class RichDocument {
  RichDocument({
    required this.text,
    List<RichStyleRange>? styles,
    Map<int, RichLineFormat>? lineFormats,
    List<RichInlineImage>? images,
  })  : styles = styles ?? <RichStyleRange>[],
        lineFormats = lineFormats ?? <int, RichLineFormat>{},
        images = images ?? <RichInlineImage>[];

  final String text;
  final List<RichStyleRange> styles;
  /// key 为行起始字符偏移。
  final Map<int, RichLineFormat> lineFormats;
  final List<RichInlineImage> images;

  /// 把标准富文本 HTML 展平为连续文档。
  factory RichDocument.fromHtml(String html) {
    if (html.isEmpty) return RichDocument(text: '');
    final blocks = parseRichHtml(html);
    final buffer = StringBuffer();
    final styles = <RichStyleRange>[];
    final images = <RichInlineImage>[];
    final lineFormats = <int, RichLineFormat>{};
    final lineStarts = <int>[0];

    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      final format = RichLineFormat(block.kind, ordinal: block.ordinal);
      final firstLineOffset = lineStarts.last;
      final prefix = format.prefix;
      if (prefix.isNotEmpty) buffer.write(prefix);

      if (block.kind == RichBlockKind.image) {
        final offset = buffer.length;
        buffer.write(richImagePlaceholder);
        images.add(RichInlineImage(offset, block.imageRef ?? '', block.imageAlt));
      } else {
        for (final span in block.spans) {
          final start = buffer.length;
          if (span.imageRef != null) {
            buffer.write(richImagePlaceholder);
            images.add(RichInlineImage(start, span.imageRef!, span.imageAlt));
            continue;
          }
          buffer.write(span.text);
          final end = buffer.length;
          if (!span.style.isEmpty) {
            styles.add(RichStyleRange(start, end, span.style));
          }
          for (final match in '\n'.allMatches(span.text)) {
            lineStarts.add(start + match.start + 1);
          }
        }
      }
      lineFormats[firstLineOffset] = format;
      // 块内换行不单独写格式，交给 formatForLine 继承块首格式。

      if (i < blocks.length - 1) {
        buffer.write('\n');
        lineStarts.add(buffer.length);
      }
    }
    return RichDocument(
      text: buffer.toString(),
      styles: styles,
      lineFormats: lineFormats,
      images: images,
    );
  }

  RichDocument copyWith({
    String? text,
    List<RichStyleRange>? styles,
    Map<int, RichLineFormat>? lineFormats,
    List<RichInlineImage>? images,
  }) =>
      RichDocument(
        text: text ?? this.text,
        styles: styles ?? this.styles,
        lineFormats: lineFormats ?? this.lineFormats,
        images: images ?? this.images,
      );

  /// 所有行的起始偏移。
  List<int> get lineStarts {
    final result = <int>[0];
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 10) result.add(i + 1);
    }
    return result;
  }

  /// 给定字符偏移所在行的起始偏移。
  int lineStartOf(int offset) {
    final clamped = offset.clamp(0, text.length);
    var start = 0;
    for (var i = 0; i < clamped; i++) {
      if (text.codeUnitAt(i) == 10) start = i + 1;
    }
    return start;
  }

  /// 取某行的格式；未显式指定时继承上一行，形成自然的连续换行体验。
  RichLineFormat formatForLine(int lineStart) {
    var best = lineFormats[lineStart];
    if (best != null) return best;
    var nearest = -1;
    for (final entry in lineFormats.entries) {
      if (entry.key < lineStart && entry.key > nearest) {
        nearest = entry.key;
        best = entry.value;
      }
    }
    return best ?? const RichLineFormat(RichBlockKind.paragraph);
  }

  /// 按行首可见前缀校验显式格式；用户删掉前缀时把该行降级为正文。
  /// 块内继承行不单独校验，避免误判为无前缀。
  RichDocument reconcilePrefixes() {
    final formats = <int, RichLineFormat>{};
    for (final entry in lineFormats.entries) {
      final lineStart = entry.key;
      final format = entry.value;
      final prefix = format.prefix;
      if (prefix.isEmpty) {
        formats[lineStart] = format;
        continue;
      }
      final lineEnd = _lineEnd(lineStart);
      final hasPrefix = lineEnd - lineStart >= prefix.length &&
          text.substring(lineStart, lineStart + prefix.length) == prefix;
      formats[lineStart] = hasPrefix
          ? format
          : const RichLineFormat(RichBlockKind.paragraph);
    }
    return copyWith(lineFormats: formats);
  }

  int _lineEnd(int lineStart) {
    for (var i = lineStart; i < text.length; i++) {
      if (text.codeUnitAt(i) == 10) return i;
    }
    return text.length;
  }

  /// 将连续文本序列化回标准富文本 HTML，与现有解析/导出/搜索完全兼容。
  String toHtml() {
    if (text.isEmpty) return '';
    final starts = lineStarts;
    final buffer = StringBuffer();
    for (var i = 0; i < starts.length; i++) {
      final lineStart = starts[i];
      final lineEnd = i + 1 < starts.length ? starts[i + 1] - 1 : text.length;
      var format = formatForLine(lineStart);
      var contentStart = lineStart;
      final prefix = format.prefix;
      if (prefix.isNotEmpty) {
        if (lineEnd - lineStart >= prefix.length &&
            text.substring(lineStart, lineStart + prefix.length) == prefix) {
          contentStart = lineStart + prefix.length;
        } else {
          format = const RichLineFormat(RichBlockKind.paragraph);
        }
      }

      switch (format.kind) {
        case RichBlockKind.heading1:
          buffer.write('<h1>${_rangeToHtml(contentStart, lineEnd)}</h1>');
          break;
        case RichBlockKind.heading2:
          buffer.write('<h2>${_rangeToHtml(contentStart, lineEnd)}</h2>');
          break;
        case RichBlockKind.heading3:
          buffer.write('<h3>${_rangeToHtml(contentStart, lineEnd)}</h3>');
          break;
        case RichBlockKind.bullet:
          buffer.write('<ul><li>${_rangeToHtml(contentStart, lineEnd)}</li></ul>');
          break;
        case RichBlockKind.numbered:
          buffer.write('<ol><li>${_rangeToHtml(contentStart, lineEnd)}</li></ol>');
          break;
        case RichBlockKind.quote:
          buffer.write('<blockquote>${_rangeToHtml(contentStart, lineEnd)}</blockquote>');
          break;
        case RichBlockKind.code:
          buffer.write('<pre>${_escapeHtml(text.substring(contentStart, lineEnd))}</pre>');
          break;
        case RichBlockKind.divider:
          buffer.write('<hr>');
          break;
        case RichBlockKind.image:
          buffer.write(_rangeToHtml(contentStart, lineEnd));
          break;
        case RichBlockKind.paragraph:
          buffer.write('<p>${_rangeToHtml(contentStart, lineEnd)}</p>');
          break;
      }
    }
    return buffer.toString();
  }

  String _rangeToHtml(int start, int end) {
    if (end <= start) return '';
    final boundaries = <int>{start, end};
    for (final range in styles) {
      if (range.end <= start || range.start >= end) continue;
      boundaries.add(range.start.clamp(start, end));
      boundaries.add(range.end.clamp(start, end));
    }
    for (final image in images) {
      if (image.offset >= start && image.offset < end) {
        boundaries.add(image.offset);
        boundaries.add(image.offset + 1);
      }
    }
    for (var i = start; i < end; i++) {
      if (text.codeUnitAt(i) == 10) boundaries.add(i);
    }
    final points = boundaries.toList()..sort();
    final buffer = StringBuffer();
    for (var i = 0; i < points.length - 1; i++) {
      final from = points[i];
      final to = points[i + 1];
      if (to <= from) continue;
      final image = _imageAt(from);
      if (image != null && to == from + 1) {
        buffer.write(
          '<img src="${_escapeHtml(image.ref)}" alt="${_escapeHtml(image.alt)}">',
        );
        continue;
      }
      var style = const RichSpanStyle();
      for (final range in styles) {
        if (range.start <= from && range.end >= to) {
          style = style.merge(range.style);
        }
      }
      buffer.write(spansToHtml([RichSpan(text.substring(from, to), style)]));
    }
    return buffer.toString();
  }

  RichInlineImage? _imageAt(int offset) {
    for (final image in images) {
      if (image.offset == offset) return image;
    }
    return null;
  }

  /// 提取各级标题在连续文本中的起始偏移，用于文档目录跳转。
  List<int> headingOffsets() {
    final result = <int>[];
    for (final start in lineStarts) {
      final kind = formatForLine(start).kind;
      if (kind == RichBlockKind.heading1 ||
          kind == RichBlockKind.heading2 ||
          kind == RichBlockKind.heading3) {
        result.add(start);
      }
    }
    return result;
  }

  /// 根据旧文本到新文本的差异，平移样式范围、图片与行格式偏移。
  RichDocument syncText(String nextText) {
    if (nextText == text) return this;
    final oldLength = text.length;
    final newLength = nextText.length;
    var prefix = 0;
    final minLength = oldLength < newLength ? oldLength : newLength;
    while (prefix < minLength && text.codeUnitAt(prefix) == nextText.codeUnitAt(prefix)) {
      prefix++;
    }
    var suffix = 0;
    while (suffix < minLength - prefix &&
        text.codeUnitAt(oldLength - 1 - suffix) ==
            nextText.codeUnitAt(newLength - 1 - suffix)) {
      suffix++;
    }
    final oldEnd = oldLength - suffix;
    final newEnd = newLength - suffix;
    final delta = newEnd - oldEnd;

    final nextStyles = <RichStyleRange>[];
    for (final range in styles) {
      if (range.end <= prefix) {
        nextStyles.add(range);
      } else if (range.start >= oldEnd) {
        nextStyles.add(RichStyleRange(range.start + delta, range.end + delta, range.style));
      } else if (range.start < prefix && oldEnd <= newEnd) {
        // 选区尾部被删改，保留前半段样式。
        nextStyles.add(RichStyleRange(range.start, prefix, range.style));
      }
    }

    final nextImages = <RichInlineImage>[];
    for (final image in images) {
      if (image.offset < prefix) {
        nextImages.add(image);
      } else if (image.offset >= oldEnd) {
        nextImages.add(RichInlineImage(image.offset + delta, image.ref, image.alt));
      }
    }

    final nextFormats = <int, RichLineFormat>{};
    for (final entry in lineFormats.entries) {
      if (entry.key < prefix) {
        nextFormats[entry.key] = entry.value;
      } else if (entry.key >= oldEnd) {
        nextFormats[entry.key + delta] = entry.value;
      }
    }

    return RichDocument(
      text: nextText,
      styles: nextStyles,
      lineFormats: nextFormats,
      images: nextImages,
    ).reconcilePrefixes();
  }

  /// 在指定偏移处设置/取消行格式，自动维护行首可见前缀与样式范围偏移。
  RichDocument setLineFormat(int lineStart, RichBlockKind kind) {
    final lineEnd = _lineEnd(lineStart);
    final current = formatForLine(lineStart);
    final target = current.kind == kind
        ? const RichLineFormat(RichBlockKind.paragraph)
        : RichLineFormat(kind, ordinal: current.ordinal);

    var nextText = text;
    var delta = 0;
    final removePrefix = current.prefix;
    if (removePrefix.isNotEmpty &&
        nextText.substring(lineStart, lineStart + removePrefix.length) == removePrefix) {
      nextText = nextText.replaceRange(lineStart, lineStart + removePrefix.length, '');
      delta -= removePrefix.length;
    }
    final insertPrefix = target.prefix;
    if (insertPrefix.isNotEmpty) {
      nextText = nextText.replaceRange(lineStart, lineStart, insertPrefix);
      delta += insertPrefix.length;
    }
    final shifted = syncText(nextText);
    final extendedEnd = lineEnd + delta;
    final formats = <int, RichLineFormat>{};
    shifted.lineFormats.forEach((start, value) {
      if (start < lineStart || start > extendedEnd) {
        formats[start] = value;
      }
    });
    formats[lineStart] = target;
    return shifted.copyWith(lineFormats: formats).reconcilePrefixes();
  }

  /// 在光标处插入一张内联图片，返回新文档与图片后的光标偏移。
  RichImageInsert insertImage(int at, String ref, [String alt = '图片']) {
    final insertAt = at.clamp(0, text.length);
    final nextText = text.substring(0, insertAt) +
        richImagePlaceholder +
        text.substring(insertAt);
    final shifted = syncText(nextText);
    final images = [...shifted.images, RichInlineImage(insertAt, ref, alt)];
    images.sort((a, b) => a.offset.compareTo(b.offset));
    return RichImageInsert(
      shifted.copyWith(images: images),
      insertAt + 1,
    );
  }

  /// 删除指定偏移处的图片占位符。
  RichDocument removeImageAt(int offset) {
    final index = images.indexWhere((image) => image.offset == offset);
    if (index < 0) return this;
    final nextText = text.substring(0, offset) + text.substring(offset + 1);
    return syncText(nextText);
  }

  /// 对选区应用行内样式（支持清除颜色与恢复默认字号）。
  RichDocument applyStyle(int start, int end, RichSpanStyle delta) {
    final from = start.clamp(0, text.length);
    final toEnd = end.clamp(0, text.length);
    if (toEnd <= from) return this;

    final next = <RichStyleRange>[];
    for (final range in styles) {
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
      next.add(RichStyleRange(from, toEnd, _applyDelta(range.style, delta)));
    }
    if (!next.any((range) => range.start == from && range.end == toEnd)) {
      next.add(RichStyleRange(from, toEnd, delta));
    }
    return copyWith(styles: _mergeStyleRanges(next));
  }

  RichSpanStyle _applyDelta(RichSpanStyle base, RichSpanStyle delta) {
    return RichSpanStyle(
      color: delta.color == '' ? null : (delta.color ?? base.color),
      fontSize: delta.fontSize == 0 ? null : (delta.fontSize ?? base.fontSize),
      bold: delta.bold ? true : base.bold,
      italic: delta.italic ? true : base.italic,
      underline: delta.underline ? true : base.underline,
      strike: delta.strike ? true : base.strike,
      code: delta.code ? true : base.code,
      link: delta.link ?? base.link,
    );
  }

  List<RichStyleRange> _mergeStyleRanges(List<RichStyleRange> input) {
    final sorted = [...input]..sort((a, b) => a.start.compareTo(b.start));
    final merged = <RichStyleRange>[];
    for (final range in sorted) {
      if (range.end <= range.start) continue;
      if (merged.isNotEmpty &&
          merged.last.end == range.start &&
          merged.last.style == range.style) {
        final last = merged.removeLast();
        merged.add(RichStyleRange(last.start, range.end, last.style));
      } else {
        merged.add(range);
      }
    }
    return merged;
  }
}

String _escapeHtml(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
