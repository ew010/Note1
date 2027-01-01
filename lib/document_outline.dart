/// 文档目录中的一个标题条目。
///
/// [offset] 是标题行在原始正文中的 UTF-16 字符偏移，
/// 可直接用于 TextEditingController / TextPainter 定位。
class DocumentHeading {
  const DocumentHeading({
    required this.level,
    required this.title,
    required this.offset,
    required this.line,
  });

  final int level;
  final String title;
  final int offset;
  final int line;

  @override
  String toString() => 'H$level $title @$offset';
}

final RegExp _headingPattern = RegExp(r'^(#{1,6})[ \t]+(.+?)[ \t]*#*[ \t]*$');
final RegExp _fencePattern = RegExp(r'^\s*(```+|~~~+)');

/// 从 Markdown 正文中提取一级到六级标题，忽略代码块内的 # 行。
List<DocumentHeading> extractDocumentHeadings(String text) {
  final headings = <DocumentHeading>[];
  var offset = 0;
  var inFence = false;
  var fenceMarker = '';
  var lineNumber = 0;

  for (final rawLine in text.split('\n')) {
    final line = rawLine.endsWith('\r') ? rawLine.substring(0, rawLine.length - 1) : rawLine;
    final fence = _fencePattern.firstMatch(line);
    if (fence != null) {
      final marker = fence.group(1) ?? '';
      final markerChar = marker.isNotEmpty ? marker[0] : '';
      if (!inFence) {
        inFence = true;
        fenceMarker = markerChar;
      } else if (markerChar == fenceMarker) {
        inFence = false;
        fenceMarker = '';
      }
    } else if (!inFence) {
      final match = _headingPattern.firstMatch(line);
      if (match != null) {
        final title = (match.group(2) ?? '').trim();
        if (title.isNotEmpty) {
          headings.add(
            DocumentHeading(
              level: (match.group(1) ?? '#').length,
              title: title,
              offset: offset,
              line: lineNumber,
            ),
          );
        }
      }
    }

    offset += rawLine.length + 1;
    lineNumber++;
  }

  return headings;
}
