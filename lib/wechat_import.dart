import 'dart:async';
import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

class WechatImportException implements Exception {
  const WechatImportException(this.message);

  final String message;

  @override
  String toString() => message;
}

class WechatArticle {
  const WechatArticle({
    required this.title,
    required this.account,
    required this.publishTime,
    required this.sourceUrl,
    required this.markdown,
  });

  final String title;
  final String account;
  final String publishTime;
  final String sourceUrl;
  final String markdown;

  /// 生成存进笔记的正文：顶部附带来源信息，正文保持 Markdown。
  String toNoteContent() {
    final meta = <String>[];
    if (account.isNotEmpty) meta.add('公众号：$account');
    if (publishTime.isNotEmpty) meta.add('发布时间：$publishTime');
    meta.add('原文链接：$sourceUrl');
    final header = meta.map((line) => '> $line').join('\n');
    return '$header\n\n$markdown';
  }
}

/// 从用户输入中提取微信公众号文章链接，支持整段分享文案。
Uri? extractWechatUrl(String input) {
  final text = input.trim();
  if (text.isEmpty) return null;

  final candidates = <String>[];
  final withScheme = RegExp(r'https?://[^\s<>"' "'" r']+').allMatches(text);
  for (final match in withScheme) {
    candidates.add(match.group(0)!);
  }
  if (candidates.isEmpty) {
    final bare = RegExp(
      r'(?:mp\.weixin\.qq\.com|weixin\.qq\.com)/[^\s<>"' "'" r']+',
    ).firstMatch(text);
    if (bare != null) candidates.add('https://${bare.group(0)!}');
  }

  for (final raw in candidates) {
    final cleaned = raw.replaceAll(RegExp(r'[),.;，。；）】\]]+$'), '');
    final uri = Uri.tryParse(cleaned);
    if (uri == null) continue;
    if (uri.host.toLowerCase() == 'mp.weixin.qq.com') return uri;
  }
  return null;
}

/// 抓取并解析一篇微信公众号文章。
Future<WechatArticle> fetchWechatArticle(
  String input, {
  http.Client? client,
}) async {
  final uri = extractWechatUrl(input);
  if (uri == null) {
    throw const WechatImportException(
      '未识别到公众号文章链接，请粘贴 mp.weixin.qq.com 的文章地址',
    );
  }

  final httpClient = client ?? http.Client();
  try {
    final response = await httpClient.get(
      uri,
      headers: const {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6',
      },
    ).timeout(const Duration(seconds: 25));

    if (response.statusCode != 200) {
      throw WechatImportException('抓取失败：服务器返回 ${response.statusCode}');
    }
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    return parseWechatArticle(body, url: uri.toString());
  } on TimeoutException {
    throw const WechatImportException('抓取超时，请检查网络后重试');
  } on WechatImportException {
    rethrow;
  } catch (error) {
    throw WechatImportException('网络请求失败：$error');
  } finally {
    if (client == null) httpClient.close();
  }
}

/// 解析公众号文章 HTML，提取标题、公众号、发布时间和正文 Markdown。
WechatArticle parseWechatArticle(String htmlText, {required String url}) {
  final document = html_parser.parse(htmlText);
  final contentElement = document.getElementById('js_content') ??
      document.querySelector('.rich_media_content');

  if (contentElement == null) {
    if (htmlText.contains('该内容已被发布者删除') ||
        htmlText.contains('内容已被删除') ||
        htmlText.contains('此内容因违规无法查看')) {
      throw const WechatImportException('该文章已被删除或无法查看，无法导入');
    }
    if (htmlText.contains('环境异常') ||
        htmlText.contains('完成验证') ||
        htmlText.contains('去验证')) {
      throw const WechatImportException(
        '微信要求完成验证，暂时无法抓取，请稍后重试或更换网络',
      );
    }
    throw const WechatImportException(
      '未找到文章正文，链接可能不是公众号文章或页面已失效',
    );
  }

  final markdown = _WechatMarkdownBuilder().convert(contentElement).trim();
  if (markdown.isEmpty) {
    throw const WechatImportException('文章正文为空，无法导入');
  }

  final title = _extractTitle(document, htmlText);
  final account = _extractAccount(document, htmlText);
  final publishTime = _extractPublishTime(document, htmlText);

  return WechatArticle(
    title: title,
    account: account,
    publishTime: publishTime,
    sourceUrl: url,
    markdown: markdown,
  );
}

String _extractTitle(dom.Document document, String htmlText) {
  var title = document.getElementById('activity-name')?.text.trim() ?? '';
  if (title.isEmpty) {
    title = document
            .querySelector('meta[property="og:title"]')
            ?.attributes['content']
            ?.trim() ??
        '';
  }
  if (title.isEmpty) {
    final match =
        RegExp(r'''var\s+msg_title\s*=\s*['"](.+?)['"]''').firstMatch(htmlText);
    title = _decodeJsText(match?.group(1) ?? '');
  }
  title = _collapseSpaces(title);
  return title.isEmpty ? '公众号文章' : title;
}

String _extractAccount(dom.Document document, String htmlText) {
  var account = document.getElementById('js_name')?.text.trim() ?? '';
  if (account.isEmpty) {
    account = document
            .querySelector('meta[property="og:site_name"]')
            ?.attributes['content']
            ?.trim() ??
        '';
  }
  if (account.isEmpty) {
    final match = RegExp(
      r'''var\s+nickname\s*=\s*(?:htmlDecode\()?\s*["'](.+?)["']''',
    ).firstMatch(htmlText);
    account = _decodeJsText(match?.group(1) ?? '');
  }
  return _collapseSpaces(account);
}

String _extractPublishTime(dom.Document document, String htmlText) {
  var publishTime = document.getElementById('publish_time')?.text.trim() ?? '';
  if (publishTime.isNotEmpty) return _collapseSpaces(publishTime);

  final timestampMatch =
      RegExp(r'''var\s+ct\s*=\s*["'](\d{9,13})["']''').firstMatch(htmlText);
  if (timestampMatch != null) {
    var value = int.parse(timestampMatch.group(1)!);
    if (value < 1000000000000) value *= 1000;
    return _formatDateTime(
      DateTime.fromMillisecondsSinceEpoch(value),
    );
  }

  final dateMatch = RegExp(
    r'''var\s+publish_time\s*=\s*["'](.+?)["']''',
  ).firstMatch(htmlText);
  return _decodeJsText(dateMatch?.group(1) ?? '').trim();
}

String _formatDateTime(DateTime value) {
  String two(int number) => number.toString().padLeft(2, '0');
  return '${value.year}-${two(value.month)}-${two(value.day)} '
      '${two(value.hour)}:${two(value.minute)}';
}

String _collapseSpaces(String value) {
  return value.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _decodeJsText(String value) {
  return value
      .replaceAll(r'\x26', '&')
      .replaceAll(r'\"', '"')
      .replaceAll(r"\'", "'")
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ');
}

class _WechatMarkdownBuilder {
  static const _blockTags = <String>{
    'address',
    'article',
    'aside',
    'blockquote',
    'div',
    'dl',
    'figcaption',
    'figure',
    'footer',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'header',
    'hr',
    'li',
    'main',
    'nav',
    'ol',
    'p',
    'pre',
    'section',
    'table',
    'tbody',
    'td',
    'tfoot',
    'th',
    'thead',
    'tr',
    'ul',
  };

  static const _skipTags = <String>{
    'script',
    'style',
    'noscript',
    'iframe',
    'svg',
    'canvas',
    'input',
    'button',
    'select',
    'textarea',
    'mpvoice',
    'mp-common-profile',
    'mp-common-videosnap',
    'mp-common-mpaudio',
    'mp-common-qrcode',
  };

  String convert(dom.Element root) {
    return _tidy(_renderBlocks(root.nodes));
  }

  /// 公众号常用“- 01 -”加一个样式标题来表示章节。把它们合并成标准
  /// Markdown 标题，既避免嵌套 span/em/strong 产生异常星号，也能进入目录。
  List<String> _mergeSectionHeadings(List<String> blocks) {
    final result = <String>[];
    String? sectionNumber;
    for (final block in blocks) {
      final number = _sectionNumber(block);
      if (number != null) {
        if (sectionNumber != null) result.add('- $sectionNumber -');
        sectionNumber = number;
        continue;
      }
      if (sectionNumber != null) {
        if (block.startsWith('## ')) {
          result.add('## $sectionNumber · ${block.substring(3)}');
          sectionNumber = null;
          continue;
        }
        result.add('- $sectionNumber -');
        sectionNumber = null;
      }
      result.add(block);
    }
    if (sectionNumber != null) result.add('- $sectionNumber -');
    return result;
  }

  String? _sectionNumber(String block) {
    final match = RegExp(r'^-\s*(\d{1,3})\s*-$').firstMatch(block.trim());
    return match?.group(1);
  }

  String _renderBlocks(List<dom.Node> nodes) {
    final blocks = <String>[];
    final inline = StringBuffer();

    void flushInline() {
      final text = inline.toString().trim();
      if (text.isNotEmpty) blocks.add(text);
      inline.clear();
    }

    for (final node in nodes) {
      if (node is dom.Text) {
        inline.write(_inlineText(node.text));
      } else if (node is dom.Element) {
        final tag = node.localName?.toLowerCase() ?? '';
        if (_skipTags.contains(tag)) continue;
        if (_blockTags.contains(tag)) {
          flushInline();
          final block = _renderBlock(node, tag);
          if (block.trim().isNotEmpty) blocks.add(block.trim());
        } else {
          inline.write(_renderInline(node, tag));
        }
      }
    }
    flushInline();
    return _mergeSectionHeadings(blocks).join('\n\n');
  }

  String _renderBlock(dom.Element element, String tag) {
    if (tag.length == 2 && tag.startsWith('h')) {
      final level = int.tryParse(tag.substring(1));
      if (level != null && level >= 1 && level <= 6) {
        final text = _renderBlocks(element.nodes).replaceAll('\n+', ' ').trim();
        if (text.isEmpty) return '';
        return '${'#' * level} $text';
      }
    }
    if (tag == 'p' || tag == 'section') {
      final plain = _collapseSpaces(element.text);
      if (_sectionNumber(plain) != null) return plain;
      if (_isEndMarker(plain)) return '---';
      if (_isDecorativeDivider(element)) return '---';
      if (_isStyledHeading(element)) {
        return plain.isEmpty ? '' : '## $plain';
      }
    }
    if (tag == 'blockquote') {
      final inner = _renderBlocks(element.nodes).trim();
      if (inner.isEmpty) return '';
      return inner
          .split('\n')
          .map((line) => line.isEmpty ? '>' : '> $line')
          .join('\n');
    }
    if (tag == 'ul' || tag == 'ol') {
      return _renderList(element, ordered: tag == 'ol');
    }
    if (tag == 'pre') {
      final code = element.text.replaceAll('\r\n', '\n').trimRight();
      if (code.trim().isEmpty) return '';
      return '```\n$code\n```';
    }
    if (tag == 'hr') return '---';
    if (tag == 'table') return _renderTable(element);
    return _renderBlocks(element.nodes);
  }

  bool _isEndMarker(String text) {
    return RegExp(
      r'^-{3,}\s*The\s+end\s*-{3,}$',
      caseSensitive: false,
    ).hasMatch(text.trim());
  }

  /// 公众号编辑器中常用 data-ratio 极小的图片画分隔线。它们不是正文
  /// 图片，转成 Markdown 分隔线可避免出现细长空白或加载失败占位。
  bool _isDecorativeDivider(dom.Element element) {
    if (element.text.trim().isNotEmpty) return false;
    final images = element.querySelectorAll('img');
    if (images.length != 1) return false;
    final ratio = _imageRatio(images.single);
    return ratio != null && ratio <= 0.01;
  }

  double? _imageRatio(dom.Element image) {
    return double.tryParse(image.attributes['data-ratio'] ?? '');
  }

  /// 识别“整个段落被同一个大字号/粗体 span 包裹”的公众号章节标题。
  /// 不把仅局部加粗的普通段落误判为标题。
  bool _isStyledHeading(dom.Element element) {
    final plain = _collapseSpaces(element.text);
    if (plain.isEmpty || plain.length > 50) return false;
    for (final styled in element.querySelectorAll('[style]')) {
      if (_collapseSpaces(styled.text) != plain) continue;
      final style = styled.attributes['style']?.toLowerCase() ?? '';
      final size = RegExp(r'font-size:\s*(\d+)px').firstMatch(style);
      final fontSize = size == null ? 0 : int.tryParse(size.group(1)!) ?? 0;
      final bold = style.contains('font-weight: bold') ||
          style.contains('font-weight:bold');
      if (fontSize >= 20) return true;
      if (bold && fontSize >= 18 && plain.length <= 30) return true;
    }
    return false;
  }

  String _renderList(dom.Element element, {required bool ordered}) {
    final items = <String>[];
    var index = 1;
    for (final child in element.nodes) {
      if (child is! dom.Element) continue;
      if (child.localName?.toLowerCase() != 'li') continue;
      final content = _renderBlocks(child.nodes).trim();
      if (content.isEmpty) continue;
      final prefix = ordered ? '$index. ' : '- ';
      final lines = content.split('\n');
      final buffer = StringBuffer('$prefix${lines.first}');
      for (final line in lines.skip(1)) {
        buffer.write(line.isEmpty ? '\n' : '\n  $line');
      }
      items.add(buffer.toString());
      index++;
    }
    return items.join('\n');
  }

  String _renderTable(dom.Element table) {
    final rows = <String>[];
    for (final row in table.querySelectorAll('tr')) {
      final cells = <String>[];
      for (final cell in row.children) {
        final tag = cell.localName?.toLowerCase();
        if (tag != 'td' && tag != 'th') continue;
        final text = _renderBlocks(cell.nodes)
            .replaceAll('\n+', ' ')
            .replaceAll('|', r'\|')
            .trim();
        cells.add(text);
      }
      if (cells.isNotEmpty) rows.add('| ${cells.join(' | ')} |');
    }
    return rows.join('\n');
  }

  String _renderInline(dom.Element element, String tag) {
    if (tag == 'img') {
      final ratio = _imageRatio(element);
      if (ratio != null && ratio <= 0.01) return '';
      var src =
          (element.attributes['data-src'] ?? element.attributes['src'] ?? '')
              .trim();
      if (src.isEmpty || src.startsWith('data:')) return '';
      final uri = Uri.tryParse(src);
      if (uri != null) src = uri.removeFragment().toString();
      src = src.replaceAll(' ', '%20');
      final alt = (element.attributes['alt'] ?? '').trim();
      final safeAlt = alt.isEmpty ? '图片' : alt.replaceAll(']', r'\]');
      return '![$safeAlt]($src)';
    }
    if (tag == 'br') return '\n';

    final inner = _renderInlineChildren(element.nodes).trim();
    if (inner.isEmpty) return '';
    if (tag == 'strong' || tag == 'b') return _emphasize(inner, '**');
    if (tag == 'em' || tag == 'i') return _emphasize(inner, '*');
    if (tag == 'code') return '`$inner`';
    if (tag == 'a') {
      final href = (element.attributes['href'] ?? '').trim();
      if (href.isEmpty || href.startsWith('javascript:')) return inner;
      return '[$inner]($href)';
    }
    return inner;
  }

  String _emphasize(String inner, String marker) {
    final trimmed = inner.trim();
    if (trimmed.isEmpty) return inner;
    final content = trimmed.replaceAll(
      RegExp(
        r'''[\s\-_=~!@#$%^&*()+{}\[\]|\\:;"'<>,.?/，。！？；：、（）【】《》“”‘’—–…]+''',
      ),
      '',
    );
    if (content.isEmpty) return inner;
    if (trimmed.startsWith(marker) && trimmed.endsWith(marker)) return inner;
    return '$marker$inner$marker';
  }

  String _renderInlineChildren(List<dom.Node> nodes) {
    final buffer = StringBuffer();
    for (final node in nodes) {
      if (node is dom.Text) {
        buffer.write(_inlineText(node.text));
      } else if (node is dom.Element) {
        final tag = node.localName?.toLowerCase() ?? '';
        if (_skipTags.contains(tag)) continue;
        if (_blockTags.contains(tag)) {
          buffer.write(' ${_renderBlocks(node.nodes).trim()} ');
        } else {
          buffer.write(_renderInline(node, tag));
        }
      }
    }
    return buffer.toString();
  }

  String _inlineText(String text) {
    return text.replaceAll(RegExp(r'[\s\u00a0]+'), ' ');
  }

  String _tidy(String raw) {
    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final output = <String>[];
    for (final rawLine in normalized.split('\n')) {
      var line = rawLine.replaceAll(RegExp(r'[ \t]+'), ' ').trim();
      line = _fixCjkSpacing(line);
      if (line.isEmpty) {
        if (output.isNotEmpty && output.last.isNotEmpty) output.add('');
      } else {
        if (line == '---') {
          var last = output.length - 1;
          while (last >= 0 && output[last].isEmpty) {
            last--;
          }
          if (last >= 0 && output[last] == '---') continue;
        }
        output.add(line);
      }
    }
    while (output.isNotEmpty && output.last.isEmpty) {
      output.removeLast();
    }
    return output.join('\n');
  }

  String _fixCjkSpacing(String line) {
    var text = line;
    var previous = '';
    while (previous != text) {
      previous = text;
      text = text.replaceAllMapped(
        RegExp(r'([\u4e00-\u9fff])\s+([\u4e00-\u9fff])'),
        (match) => '${match[1]}${match[2]}',
      );
    }
    text = text.replaceAllMapped(
      RegExp(r'\s+([，。！？；：、）》】」』])'),
      (match) => match[1]!,
    );
    text = text.replaceAllMapped(
      RegExp(r'([（《【「『])\s+'),
      (match) => match[1]!,
    );
    return text;
  }
}
