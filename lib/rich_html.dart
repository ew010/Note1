import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'document_outline.dart';

/// 连续画布中代表一张内联图片的对象替换字符。
const String richImagePlaceholder = '\uFFFC';

/// 富文本笔记的块类型。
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

/// 行内文字样式，直接映射为 Flutter TextStyle。
class RichSpanStyle {
  const RichSpanStyle({
    this.color,
    this.fontSize,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
    this.code = false,
    this.link,
  });

  final String? color;
  final double? fontSize;
  final bool bold;
  final bool italic;
  final bool underline;
  final bool strike;
  final bool code;
  final String? link;

  RichSpanStyle copyWith({
    String? color,
    double? fontSize,
    bool? bold,
    bool? italic,
    bool? underline,
    bool? strike,
    bool? code,
    String? link,
  }) {
    return RichSpanStyle(
      color: color ?? this.color,
      fontSize: fontSize ?? this.fontSize,
      bold: bold ?? this.bold,
      italic: italic ?? this.italic,
      underline: underline ?? this.underline,
      strike: strike ?? this.strike,
      code: code ?? this.code,
      link: link ?? this.link,
    );
  }

  RichSpanStyle merge(RichSpanStyle other) => RichSpanStyle(
        color: other.color ?? color,
        fontSize: other.fontSize ?? fontSize,
        bold: bold || other.bold,
        italic: italic || other.italic,
        underline: underline || other.underline,
        strike: strike || other.strike,
        code: code || other.code,
        link: other.link ?? link,
      );

  bool get isEmpty =>
      color == null &&
      fontSize == null &&
      !bold &&
      !italic &&
      !underline &&
      !strike &&
      !code &&
      link == null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RichSpanStyle &&
          other.color == color &&
          other.fontSize == fontSize &&
          other.bold == bold &&
          other.italic == italic &&
          other.underline == underline &&
          other.strike == strike &&
          other.code == code &&
          other.link == link;

  @override
  int get hashCode => Object.hash(
        color,
        fontSize,
        bold,
        italic,
        underline,
        strike,
        code,
        link,
      );
}

/// 一段带样式的文字；当 [imageRef] 非空时表示正文流中的内联图片，
/// 此时 [text] 为 [richImagePlaceholder]。
class RichSpan {
  const RichSpan(
    this.text, [
    this.style = const RichSpanStyle(),
    this.imageRef,
    this.imageAlt = '图片',
  ]);

  final String text;
  final RichSpanStyle style;
  final String? imageRef;
  final String imageAlt;

  RichSpan copyWith({
    String? text,
    RichSpanStyle? style,
    String? imageRef,
    String? imageAlt,
  }) =>
      RichSpan(
        text ?? this.text,
        style ?? this.style,
        imageRef ?? this.imageRef,
        imageAlt ?? this.imageAlt,
      );
}

/// 富文本块：标题/段落/列表/引用/代码/分隔线/图片。
class RichBlock {
  RichBlock({
    required this.kind,
    List<RichSpan>? spans,
    this.imageRef,
    this.imageAlt = '图片',
    this.ordinal = 1,
  }) : spans = spans ?? <RichSpan>[];

  final RichBlockKind kind;
  final List<RichSpan> spans;
  final String? imageRef;
  final String imageAlt;
  final int ordinal;

  String get text => spans.map((span) => span.text).join();

  bool get isTextEditable =>
      kind != RichBlockKind.image && kind != RichBlockKind.divider;

  bool get isHeading =>
      kind == RichBlockKind.heading1 ||
      kind == RichBlockKind.heading2 ||
      kind == RichBlockKind.heading3;

  RichBlock copyWith({
    RichBlockKind? kind,
    List<RichSpan>? spans,
    String? imageRef,
    String? imageAlt,
    int? ordinal,
  }) {
    return RichBlock(
      kind: kind ?? this.kind,
      spans: spans ?? this.spans,
      imageRef: imageRef ?? this.imageRef,
      imageAlt: imageAlt ?? this.imageAlt,
      ordinal: ordinal ?? this.ordinal,
    );
  }
}

final RegExp _styleColorPattern =
    RegExp(r'color\s*:\s*(#[0-9a-fA-F]{3,8}|[a-zA-Z]+)');
final RegExp _styleSizePattern =
    RegExp(r'font-size\s*:\s*(\d+(?:\.\d+)?)\s*px', caseSensitive: false);

/// 判断正文是否为富文本 HTML（兼容旧版 Markdown 正文）。
bool isRichHtml(String content) {
  final trimmed = content.trimLeft();
  if (!trimmed.startsWith('<')) return false;
  return RegExp(
          r'^<(p|div|h[1-6]|ul|ol|li|blockquote|pre|hr|img|span|font)\b',
          caseSensitive: false)
      .hasMatch(trimmed);
}

/// 把 HTML 富文本解析为块列表。
List<RichBlock> parseRichHtml(String html) {
  if (html.trim().isEmpty) return <RichBlock>[];
  final fragment = html_parser.parseFragment(html);
  final blocks = <RichBlock>[];

  void appendInlineNodes(List<dom.Node> nodes, RichBlockKind kind,
      {int ordinal = 1}) {
    final spans = <RichSpan>[];
    for (final node in nodes) {
      _collectInline(node, const RichSpanStyle(), spans);
    }
    blocks.add(RichBlock(kind: kind, spans: _mergeSpans(spans), ordinal: ordinal));
  }

  void walk(List<dom.Node> nodes, {RichBlockKind? blockKind, int ordinal = 1}) {
    for (final node in nodes) {
      if (node is dom.Text) {
        if (blockKind != null) {
          appendInlineNodes([node], blockKind, ordinal: ordinal);
        } else if (node.text.trim().isNotEmpty) {
          appendInlineNodes([node], RichBlockKind.paragraph);
        }
        continue;
      }
      if (node is! dom.Element) continue;
      final tag = node.localName?.toLowerCase() ?? '';
      final children = node.nodes;
      switch (tag) {
        case 'h1':
        case 'h2':
        case 'h3':
        case 'h4':
        case 'h5':
        case 'h6':
          final level = int.tryParse(tag.substring(1)) ?? 1;
          appendInlineNodes(
            children,
            level == 1
                ? RichBlockKind.heading1
                : (level == 2 ? RichBlockKind.heading2 : RichBlockKind.heading3),
          );
          break;
        case 'p':
        case 'div':
          final onlyImage = _soleImage(children);
          if (onlyImage != null) {
            blocks.add(RichBlock(
              kind: RichBlockKind.image,
              imageRef: onlyImage,
              imageAlt: _imageAlt(children),
            ));
          } else if (blockKind != null) {
            appendInlineNodes(children, blockKind, ordinal: ordinal);
          } else {
            appendInlineNodes(children, RichBlockKind.paragraph);
          }
          break;
        case 'ul':
          var index = 0;
          for (final child in children) {
            if (child is dom.Element && child.localName == 'li') {
              index++;
              walk(child.nodes, blockKind: RichBlockKind.bullet, ordinal: index);
            }
          }
          break;
        case 'ol':
          var index = 0;
          for (final child in children) {
            if (child is dom.Element && child.localName == 'li') {
              index++;
              walk(child.nodes,
                  blockKind: RichBlockKind.numbered, ordinal: index);
            }
          }
          break;
        case 'blockquote':
          walk(children, blockKind: RichBlockKind.quote);
          break;
        case 'pre':
          blocks.add(RichBlock(
            kind: RichBlockKind.code,
            spans: [RichSpan(node.text)],
          ));
          break;
        case 'hr':
          blocks.add(RichBlock(kind: RichBlockKind.divider));
          break;
        case 'img':
          final src = node.attributes['src'] ?? '';
          if (src.isNotEmpty) {
            blocks.add(RichBlock(
              kind: RichBlockKind.image,
              imageRef: src,
              imageAlt: node.attributes['alt'] ?? '图片',
            ));
          }
          break;
        case 'br':
          if (blockKind != null) {
            appendInlineNodes([dom.Text('\n')], blockKind, ordinal: ordinal);
          }
          break;
        default:
          if (blockKind != null) {
            appendInlineNodes(children, blockKind, ordinal: ordinal);
          } else {
            walk(children);
          }
      }
    }
  }

  walk(fragment.nodes);

  // 连续有序列表按自然序号展示。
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

String? _soleImage(List<dom.Node> nodes) {
  for (final node in nodes) {
    if (node is dom.Element && node.localName == 'img') {
      final src = node.attributes['src'];
      if (src != null && src.isNotEmpty) return src;
    }
    if (node is dom.Text && node.text.trim().isNotEmpty) return null;
    if (node is dom.Element && node.localName != 'br') return null;
  }
  return null;
}

String _imageAlt(List<dom.Node> nodes) {
  for (final node in nodes) {
    if (node is dom.Element && node.localName == 'img') {
      return node.attributes['alt'] ?? '图片';
    }
  }
  return '图片';
}

void _collectInline(
    dom.Node node, RichSpanStyle inherited, List<RichSpan> spans) {
  if (node is dom.Text) {
    final text = node.text;
    if (text.isNotEmpty) spans.add(RichSpan(text, inherited));
    return;
  }
  if (node is! dom.Element) return;
  final tag = node.localName?.toLowerCase() ?? '';
  var style = inherited;
  switch (tag) {
    case 'strong':
    case 'b':
      style = style.copyWith(bold: true);
      break;
    case 'em':
    case 'i':
      style = style.copyWith(italic: true);
      break;
    case 'u':
      style = style.copyWith(underline: true);
      break;
    case 's':
    case 'strike':
    case 'del':
      style = style.copyWith(strike: true);
      break;
    case 'code':
      style = style.copyWith(code: true);
      break;
    case 'a':
      style = style.copyWith(link: node.attributes['href']);
      break;
    case 'br':
      spans.add(RichSpan('\n', style));
      return;
    case 'img':
      final src = node.attributes['src'] ?? '';
      if (src.isNotEmpty) {
        spans.add(RichSpan(
          richImagePlaceholder,
          const RichSpanStyle(),
          src,
          node.attributes['alt'] ?? '图片',
        ));
      }
      return;
    case 'span':
    case 'font':
      final inlineStyle = node.attributes['style'] ?? '';
      final colorMatch = _styleColorPattern.firstMatch(inlineStyle);
      final sizeMatch = _styleSizePattern.firstMatch(inlineStyle);
      final fontColor = colorMatch?.group(1) ?? node.attributes['color'];
      final fontSize = sizeMatch != null
          ? double.tryParse(sizeMatch.group(1) ?? '')
          : null;
      style = style.copyWith(
        color: fontColor ?? inherited.color,
        fontSize: fontSize ?? inherited.fontSize,
      );
      break;
  }
  for (final child in node.nodes) {
    _collectInline(child, style, spans);
  }
}

List<RichSpan> _mergeSpans(List<RichSpan> spans) {
  if (spans.isEmpty) return spans;
  final merged = <RichSpan>[];
  for (final span in spans) {
    if (span.imageRef != null ||
        (merged.isNotEmpty && merged.last.imageRef != null)) {
      merged.add(span);
      continue;
    }
    if (merged.isNotEmpty &&
        merged.last.style.color == span.style.color &&
        merged.last.style.fontSize == span.style.fontSize &&
        merged.last.style.bold == span.style.bold &&
        merged.last.style.italic == span.style.italic &&
        merged.last.style.underline == span.style.underline &&
        merged.last.style.strike == span.style.strike &&
        merged.last.style.code == span.style.code &&
        merged.last.style.link == span.style.link) {
      merged[merged.length - 1] =
          merged.last.copyWith(text: merged.last.text + span.text);
    } else {
      merged.add(span);
    }
  }
  return merged;
}

/// 将富文本块序列化为 HTML，供持久化与只读渲染。
String serializeRichHtml(List<RichBlock> blocks) {
  final buffer = StringBuffer();
  for (final block in blocks) {
    switch (block.kind) {
      case RichBlockKind.heading1:
        buffer.write('<h1>${spansToHtml(block.spans)}</h1>');
        break;
      case RichBlockKind.heading2:
        buffer.write('<h2>${spansToHtml(block.spans)}</h2>');
        break;
      case RichBlockKind.heading3:
        buffer.write('<h3>${spansToHtml(block.spans)}</h3>');
        break;
      case RichBlockKind.bullet:
        buffer.write('<ul><li>${spansToHtml(block.spans)}</li></ul>');
        break;
      case RichBlockKind.numbered:
        buffer.write('<ol><li>${spansToHtml(block.spans)}</li></ol>');
        break;
      case RichBlockKind.quote:
        buffer.write('<blockquote>${spansToHtml(block.spans)}</blockquote>');
        break;
      case RichBlockKind.code:
        buffer.write('<pre>${_escapeHtml(block.text)}</pre>');
        break;
      case RichBlockKind.divider:
        buffer.write('<hr>');
        break;
      case RichBlockKind.image:
        buffer.write(
          '<p><img src="${_escapeHtml(block.imageRef ?? '')}" alt="${_escapeHtml(block.imageAlt)}"></p>',
        );
        break;
      case RichBlockKind.paragraph:
        buffer.write('<p>${spansToHtml(block.spans)}</p>');
        break;
    }
  }
  return buffer.toString();
}

String _formatFontSize(double size) =>
    size == size.roundToDouble() ? size.toStringAsFixed(0) : size.toString();

String spansToHtml(List<RichSpan> spans) {
  final buffer = StringBuffer();
  for (final span in spans) {
    if (span.imageRef != null) {
      buffer.write(
        '<img src="${_escapeHtml(span.imageRef!)}" alt="${_escapeHtml(span.imageAlt)}">',
      );
      continue;
    }
    var out = _escapeHtml(span.text).replaceAll('\n', '<br>');
    if (span.style.code) out = '<code>$out</code>';
    if (span.style.bold) out = '<strong>$out</strong>';
    if (span.style.italic) out = '<em>$out</em>';
    if (span.style.underline) out = '<u>$out</u>';
    if (span.style.strike) out = '<s>$out</s>';
    final css = <String>[];
    if (span.style.color != null && span.style.color!.isNotEmpty) {
      css.add('color:${span.style.color}');
    }
    if (span.style.fontSize != null) {
      css.add('font-size:${_formatFontSize(span.style.fontSize!)}px');
    }
    if (css.isNotEmpty) out = '<span style="${css.join(';')}">$out</span>';
    final link = span.style.link;
    if (link != null && link.isNotEmpty) {
      out = '<a href="${_escapeHtml(link)}">$out</a>';
    }
    buffer.write(out);
  }
  return buffer.toString();
}

String _escapeHtml(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// 提取富文本正文的纯文本，用于搜索、预览摘要、字数统计与翻译。
String richHtmlToPlainText(String html) {
  if (!isRichHtml(html)) return html;
  final fragment = html_parser.parseFragment(html);
  final buffer = StringBuffer();
  var first = true;

  void walk(dom.Node node, {bool blockEnd = false}) {
    if (node is dom.Text) {
      buffer.write(node.text);
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName?.toLowerCase() ?? '';
    if (tag == 'img') {
      buffer.write('图片');
      return;
    }
    if (tag == 'br') {
      buffer.write('\n');
      return;
    }
    final isBlock = const {
      'p',
      'div',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'li',
      'blockquote',
      'pre',
      'hr',
      'ul',
      'ol'
    }.contains(tag);
    if (isBlock && !first) buffer.write('\n');
    if (isBlock) first = false;
    for (final child in node.nodes) {
      walk(child);
    }
    if (blockEnd) buffer.write('\n');
  }

  for (final node in fragment.nodes) {
    walk(node, blockEnd: true);
  }
  return buffer
      .toString()
      .replaceAll(richImagePlaceholder, '图片')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trimRight();
}

/// 提取富文本中的图片引用（含网络与本地路径，由调用方按需过滤）。
List<String> richHtmlImageReferences(String html) {
  if (!isRichHtml(html)) return const <String>[];
  final document = html_parser.parseFragment(html);
  final result = <String>[];
  for (final node in document.querySelectorAll('img')) {
    final src = node.attributes['src']?.trim() ?? '';
    if (src.isNotEmpty && !result.contains(src)) result.add(src);
  }
  return result;
}

/// 从富文本 HTML 中提取文档目录标题。
List<DocumentHeading> richHtmlHeadings(String html) {
  final blocks = parseRichHtml(html);
  final headings = <DocumentHeading>[];
  var offset = 0;
  var line = 0;
  for (final block in blocks) {
    final title = block.text.trim();
    if (block.isHeading && title.isNotEmpty) {
      headings.add(
        DocumentHeading(
          level: block.kind == RichBlockKind.heading1
              ? 1
              : (block.kind == RichBlockKind.heading2 ? 2 : 3),
          title: title,
          offset: offset,
          line: line,
        ),
      );
    }
    offset += block.text.length + 1;
    line++;
  }
  return headings;
}

/// 将富文本 HTML 转为 Markdown，用于导出与兼容旧式预览。
String richHtmlToMarkdown(String html, {bool preserveInlineStyles = true}) {
  if (!isRichHtml(html)) return html;
  final blocks = parseRichHtml(html);
  final out = <String>[];
  var ordered = 1;
  var inCode = false;
  for (final block in blocks) {
    switch (block.kind) {
      case RichBlockKind.heading1:
        out.add('# ${_spansToMarkdown(block.spans,
            preserveInlineStyles: preserveInlineStyles)}');
        ordered = 1;
        break;
      case RichBlockKind.heading2:
        out.add('## ${_spansToMarkdown(block.spans,
            preserveInlineStyles: preserveInlineStyles)}');
        ordered = 1;
        break;
      case RichBlockKind.heading3:
        out.add('### ${_spansToMarkdown(block.spans,
            preserveInlineStyles: preserveInlineStyles)}');
        ordered = 1;
        break;
      case RichBlockKind.bullet:
        out.add('- ${_spansToMarkdown(block.spans,
            preserveInlineStyles: preserveInlineStyles)}');
        ordered = 1;
        break;
      case RichBlockKind.numbered:
        out.add('${ordered++}. ${_spansToMarkdown(block.spans,
            preserveInlineStyles: preserveInlineStyles)}');
        break;
      case RichBlockKind.quote:
        out.add('> ${_spansToMarkdown(block.spans,
            preserveInlineStyles: preserveInlineStyles)}');
        ordered = 1;
        break;
      case RichBlockKind.code:
        if (!inCode) out.add('```');
        out.add(block.text);
        inCode = true;
        ordered = 1;
        break;
      case RichBlockKind.divider:
        if (inCode) {
          out.add('```');
          inCode = false;
        }
        out.add('---');
        ordered = 1;
        break;
      case RichBlockKind.image:
        if (inCode) {
          out.add('```');
          inCode = false;
        }
        out.add('![${block.imageAlt}](${block.imageRef ?? ''})');
        ordered = 1;
        break;
      case RichBlockKind.paragraph:
        if (inCode) {
          out.add('```');
          inCode = false;
        }
        out.add(_spansToMarkdown(block.spans,
            preserveInlineStyles: preserveInlineStyles));
        ordered = 1;
        break;
    }
  }
  if (inCode) out.add('```');
  return out.join('\n\n');
}

String _spansToMarkdown(List<RichSpan> spans,
    {bool preserveInlineStyles = true}) {
  final buffer = StringBuffer();
  for (final span in spans) {
    if (span.imageRef != null) {
      buffer.write('![${span.imageAlt}](${span.imageRef})');
      continue;
    }
    var text = span.text;
    if (span.style.code) text = '`$text`';
    if (span.style.bold) text = '**$text**';
    if (span.style.italic) text = '*$text*';
    if (span.style.strike) text = '~~$text~~';
    if (span.style.underline) text = '<u>$text</u>';
    if (preserveInlineStyles) {
      final color = span.style.color;
      if (color != null && color.isNotEmpty && color != 'black') {
        text = '<span style="color:$color">$text</span>';
      }
      final size = span.style.fontSize;
      if (size != null) {
        text = '<span style="font-size:${_formatFontSize(size)}px">$text</span>';
      }
    }
    final link = span.style.link;
    if (link != null && link.isNotEmpty) text = '[$text]($link)';
    buffer.write(text);
  }
  return buffer.toString();
}
