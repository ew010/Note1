/// 笔记的内容编辑格式。
///
/// - [markdown]：Markdown 源码编辑 + 所见即所得预览，不支持插入图片。
/// - [rich]：富文本块级所见即所得编辑，支持插入图片并直接预览。
enum NoteFormat {
  markdown,
  rich,
}

extension NoteFormatX on NoteFormat {
  String get storageValue => this == NoteFormat.rich ? 'rich' : 'markdown';

  String get label => this == NoteFormat.rich ? '富文本' : 'Markdown';

  bool get supportsImages => this == NoteFormat.rich;

  static NoteFormat fromStorage(String? value) {
    return value == 'rich' ? NoteFormat.rich : NoteFormat.markdown;
  }
}
