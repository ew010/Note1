import 'package:uuid/uuid.dart';

import 'note_format.dart';

const _uuid = Uuid();

String newId() => _uuid.v4();

class NoteFolder {
  NoteFolder({
    String? id,
    required this.name,
    int? createdAt,
  })  : id = id ?? newId(),
        createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch;

  final String id;
  String name;
  final int createdAt;

  NoteFolder copyWith({String? name}) {
    return NoteFolder(
      id: id,
      name: name ?? this.name,
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'createdAt': createdAt,
      };

  factory NoteFolder.fromJson(Map<String, dynamic> json) {
    return NoteFolder(
      id: json['id']?.toString(),
      name: json['name']?.toString() ?? '未命名文件夹',
      createdAt: (json['createdAt'] as num?)?.toInt(),
    );
  }
}

class Note {
  Note({
    String? id,
    required this.title,
    this.content = '',
    this.folderId,
    this.isReadOnly = true,
    this.isLocked = false,
    this.format = NoteFormat.markdown,
    int? createdAt,
    int? updatedAt,
  })  : id = id ?? newId(),
        createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch,
        updatedAt = updatedAt ?? DateTime.now().millisecondsSinceEpoch;

  final String id;
  String title;
  String content;
  String? folderId;
  bool isReadOnly;
  bool isLocked;
  NoteFormat format;
  final int createdAt;
  int updatedAt;

  Note copyWith({
    String? title,
    String? content,
    String? folderId,
    bool clearFolder = false,
    bool? isReadOnly,
    bool? isLocked,
    NoteFormat? format,
    int? updatedAt,
  }) {
    return Note(
      id: id,
      title: title ?? this.title,
      content: content ?? this.content,
      folderId: clearFolder ? null : (folderId ?? this.folderId),
      isReadOnly: isReadOnly ?? this.isReadOnly,
      isLocked: isLocked ?? this.isLocked,
      format: format ?? this.format,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'content': content,
        'folderId': folderId,
        'isReadOnly': isReadOnly,
        'isLocked': isLocked,
        'format': format.storageValue,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  factory Note.fromJson(Map<String, dynamic> json) {
    return Note(
      id: json['id']?.toString(),
      title: json['title']?.toString() ?? '未命名笔记',
      content: json['content']?.toString() ?? '',
      folderId: json['folderId']?.toString(),
      isReadOnly:
          json['isReadOnly'] == null ? true : json['isReadOnly'] == true,
      isLocked: json['isLocked'] == true,
      format: NoteFormatX.fromStorage(json['format']?.toString()),
      createdAt: (json['createdAt'] as num?)?.toInt(),
      updatedAt: (json['updatedAt'] as num?)?.toInt(),
    );
  }
}

class NoteDatabase {
  NoteDatabase({List<NoteFolder>? folders, List<Note>? notes})
      : folders = folders ?? [],
        notes = notes ?? [];

  List<NoteFolder> folders;
  List<Note> notes;

  Map<String, dynamic> toJson() => {
        'schemaVersion': 3,
        'exportedAt': DateTime.now().toIso8601String(),
        'folders': folders.map((item) => item.toJson()).toList(),
        'notes': notes.map((item) => item.toJson()).toList(),
      };

  factory NoteDatabase.fromJson(Map<String, dynamic> json) {
    final rawFolders = json['folders'];
    final rawNotes = json['notes'];
    if (rawFolders is! List || rawNotes is! List) {
      throw const FormatException('备份文件缺少 folders 或 notes 列表');
    }
    return NoteDatabase(
      folders: rawFolders
          .whereType<Map>()
          .map((item) => NoteFolder.fromJson(Map<String, dynamic>.from(item)))
          .toList(),
      notes: rawNotes
          .whereType<Map>()
          .map((item) => Note.fromJson(Map<String, dynamic>.from(item)))
          .toList(),
    );
  }

  factory NoteDatabase.seed() {
    final welcomeFolder = NoteFolder(name: '欢迎使用');
    final ideasFolder = NoteFolder(name: '灵感收集');
    final now = DateTime.now().millisecondsSinceEpoch;
    return NoteDatabase(
      folders: [welcomeFolder, ideasFolder],
      notes: [
        Note(
          title: '欢迎使用简记',
          folderId: welcomeFolder.id,
          content:
              '简记是一款完全离线的双端笔记应用。\n\n你可以：\n• 在左侧创建文件夹并整理笔记\n• 笔记默认只读，点击“编辑”后才会进入编辑模式\n• 点击“上锁”图标并设置密码，打开笔记前需验证\n• 使用搜索快速查找标题或正文\n• 在更多菜单中导入、导出完整备份\n• 将单篇笔记导出为 Markdown\n\n所有数据默认保存在本机，不会上传到服务器。',
          createdAt: now,
          updatedAt: now,
        ),
        Note(
          title: '记录一个新想法',
          folderId: ideasFolder.id,
          content: '好想法值得被立刻记下来。\n\n从这里开始写下你的第一条灵感吧。',
          createdAt: now + 1,
          updatedAt: now + 1,
        ),
      ],
    );
  }
}
