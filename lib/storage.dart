import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'markdown_import.dart';
import 'models.dart';
import 'note_format.dart';
import 'note_images.dart';
import 'rich_html.dart';

/// 列表与文件夹统计使用的轻量笔记元信息，不包含正文全文。
///
/// 上万篇笔记时，内存中只保留这些短字段（含 200 字预览），
/// 正文按 id 从 SQLite 按需读取，避免把整库正文装进内存。
class NoteMeta {
  const NoteMeta({
    required this.id,
    required this.title,
    required this.folderId,
    required this.isReadOnly,
    required this.isLocked,
    required this.format,
    required this.createdAt,
    required this.updatedAt,
    required this.preview,
  });

  final String id;
  final String title;
  final String? folderId;
  final bool isReadOnly;
  final bool isLocked;
  final NoteFormat format;
  final int createdAt;
  final int updatedAt;
  final String preview;
}

class NoteStore extends ChangeNotifier {
  NoteStore._(this._preferences, this._db);

  /// 旧版本保存在 SharedPreferences 中的完整数据键，仅用于首次迁移。
  static const storageKey = 'simple_note_database_v1';

  /// SQLite 数据库文件名。
  static const databaseFileName = 'simple_note.sqlite';

  /// 列表预览从 SQLite 读取的字符数上限。
  static const previewChars = 200;

  final SharedPreferences _preferences;
  final Database _db;
  List<NoteMeta> _metas = <NoteMeta>[];
  List<NoteFolder> _folders = <NoteFolder>[];
  bool _disposed = false;
  bool _closed = false;

  static Future<String> _resolveDatabasePath() async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      return p.join(directory.path, databaseFileName);
    } catch (_) {
      // 仅在无 path_provider 通道的测试环境中回退；正常应用始终使用文档目录。
      return p.join(Directory.systemTemp.path, databaseFileName);
    }
  }

  static Future<NoteStore> load({String? databasePath}) async {
    final path = databasePath ?? await _resolveDatabasePath();
    final db = sqlite3.open(path);
    db.execute('PRAGMA journal_mode = WAL');
    _createSchema(db);
    _ensureFormatColumn(db);
    _ensurePlainTextColumn(db);
    final store = NoteStore._(await SharedPreferences.getInstance(), db);
    store._migrateLegacy();
    store._reloadFolders();
    store._reloadMetas();
    return store;
  }

  static void _createSchema(Database db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS folders (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS notes (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        content TEXT NOT NULL,
        folder_id TEXT,
        is_read_only INTEGER NOT NULL DEFAULT 1,
        is_locked INTEGER NOT NULL DEFAULT 0,
        format TEXT NOT NULL DEFAULT 'markdown',
        plain_text TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    db.execute(
        'CREATE INDEX IF NOT EXISTS idx_notes_updated ON notes(updated_at DESC)');
    db.execute(
        'CREATE INDEX IF NOT EXISTS idx_notes_folder_updated ON notes(folder_id, updated_at DESC)');
    db.execute('CREATE INDEX IF NOT EXISTS idx_notes_title ON notes(title)');
  }

  /// 为升级前创建的数据库补齐 format 列，旧笔记一律按 Markdown 处理。
  static void _ensureFormatColumn(Database db) {
    final columns = db.select('PRAGMA table_info(notes)');
    final hasFormat = columns.any(
      (row) => row['name']?.toString() == 'format',
    );
    if (!hasFormat) {
      db.execute(
          "ALTER TABLE notes ADD COLUMN format TEXT NOT NULL DEFAULT 'markdown'");
    }
  }

  /// 为升级前创建的数据库补齐纯文本索引列，并回填已有正文。
  ///
  /// 富文本正文以 Quill Delta JSON 存储，搜索与列表预览统一读取 plain_text，
  /// 避免把 JSON 属性名当成正文命中。
  static void _ensurePlainTextColumn(Database db) {
    final columns = db.select('PRAGMA table_info(notes)');
    final hasPlainText = columns.any(
      (row) => row['name']?.toString() == 'plain_text',
    );
    if (!hasPlainText) {
      db.execute("ALTER TABLE notes ADD COLUMN plain_text TEXT NOT NULL DEFAULT ''");
    }
    final pending = db.select(
      "SELECT id, content, format FROM notes WHERE plain_text = '' AND content != ''",
    );
    if (pending.isEmpty) return;
    db.execute('BEGIN');
    try {
      for (final row in pending) {
        final content = row['content']?.toString() ?? '';
        final format = NoteFormatX.fromStorage(row['format']?.toString());
        final plain = format == NoteFormat.rich && isRichHtml(content)
            ? richHtmlToPlainText(content)
            : content;
        db.execute('UPDATE notes SET plain_text = ? WHERE id = ?', [
          plain,
          row['id'],
        ]);
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
    }
  }

  static String _plainTextOf(Note note) =>
      note.format == NoteFormat.rich && isRichHtml(note.content)
          ? richHtmlToPlainText(note.content)
          : note.content;

  /// 将旧版 SharedPreferences JSON 一次性迁移到 SQLite。
  ///
  /// 迁移成功后才删除旧键；若旧数据损坏则保留旧键并初始化示例数据，
  /// 避免用户数据被静默覆盖。
  void _migrateLegacy() {
    final migrated = _db.select(
      'SELECT value FROM meta WHERE key = ?',
      ['legacy_migrated'],
    );
    if (migrated.isNotEmpty) return;

    final legacyRaw = _preferences.getString(storageKey);
    var ok = false;
    if (legacyRaw != null && legacyRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(legacyRaw);
        if (decoded is Map<String, dynamic>) {
          final legacy = NoteDatabase.fromJson(decoded);
          _replaceDatabaseInTransaction(legacy);
          ok = true;
        }
      } catch (_) {
        ok = false;
      }
    } else {
      _replaceDatabaseInTransaction(NoteDatabase.seed());
      ok = true;
    }

    _db.execute(
      'INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)',
      ['legacy_migrated', ok ? '1' : 'seed'],
    );
    if (ok && legacyRaw != null) {
      unawaited(_preferences.remove(storageKey));
    }
  }

  void _replaceDatabaseInTransaction(NoteDatabase data) {
    _db.execute('BEGIN');
    try {
      _db.execute('DELETE FROM notes');
      _db.execute('DELETE FROM folders');
      for (final folder in data.folders) {
        _insertFolder(folder);
      }
      for (final note in data.notes) {
        _insertNote(note);
      }
      _db.execute('COMMIT');
    } catch (error) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void _insertFolder(NoteFolder folder) {
    _db.execute(
      'INSERT OR REPLACE INTO folders(id, name, created_at) VALUES (?, ?, ?)',
      [folder.id, folder.name, folder.createdAt],
    );
  }

  void _insertNote(Note note) {
    _db.execute(
      '''
      INSERT OR REPLACE INTO notes(
        id, title, content, folder_id, is_read_only, is_locked, format, plain_text, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        note.id,
        note.title,
        note.content,
        note.folderId,
        note.isReadOnly ? 1 : 0,
        note.isLocked ? 1 : 0,
        note.format.storageValue,
        _plainTextOf(note),
        note.createdAt,
        note.updatedAt,
      ],
    );
  }

  static Note _noteFromRow(Map<String, Object?> row) => Note(
        id: row['id']?.toString(),
        title: row['title']?.toString() ?? '未命名笔记',
        content: row['content']?.toString() ?? '',
        folderId: row['folder_id']?.toString(),
        isReadOnly: (row['is_read_only'] as int?) != 0,
        isLocked: (row['is_locked'] as int?) == 1,
        format: NoteFormatX.fromStorage(row['format']?.toString()),
        createdAt: (row['created_at'] as int?) ?? 0,
        updatedAt: (row['updated_at'] as int?) ?? 0,
      );

  static NoteMeta _metaFromRow(Map<String, Object?> row) => NoteMeta(
        id: row['id'].toString(),
        title: row['title']?.toString() ?? '未命名笔记',
        folderId: row['folder_id']?.toString(),
        isReadOnly: (row['is_read_only'] as int?) != 0,
        isLocked: (row['is_locked'] as int?) == 1,
        format: NoteFormatX.fromStorage(row['format']?.toString()),
        createdAt: (row['created_at'] as int?) ?? 0,
        updatedAt: (row['updated_at'] as int?) ?? 0,
        preview: row['preview']?.toString() ?? '',
      );

  void _reloadFolders() {
    final rows = _db.select('SELECT * FROM folders ORDER BY created_at ASC');
    _folders = rows
        .map((row) => NoteFolder(
              id: row['id']?.toString(),
              name: row['name']?.toString() ?? '未命名文件夹',
              createdAt: (row['created_at'] as int?) ?? 0,
            ))
        .toList();
  }

  void _reloadMetas() {
    final rows = _db.select('''
      SELECT id, title, folder_id, is_read_only, is_locked, format, created_at, updated_at,
             substr(ltrim(plain_text), 1, $previewChars) AS preview
      FROM notes
      ORDER BY updated_at DESC
    ''');
    _metas = rows.map(_metaFromRow).toList();
  }

  void _refreshMeta(String id) {
    final rows = _db.select('''
      SELECT id, title, folder_id, is_read_only, is_locked, format, created_at, updated_at,
             substr(ltrim(plain_text), 1, $previewChars) AS preview
      FROM notes WHERE id = ?
    ''', [id]);
    if (rows.isEmpty) {
      _metas.removeWhere((item) => item.id == id);
      return;
    }
    final meta = _metaFromRow(rows.first);
    final index = _metas.indexWhere((item) => item.id == id);
    if (index < 0) {
      _metas.add(meta);
    } else {
      _metas[index] = meta;
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// 兼容旧调用：每次写入都已即时落盘，无需额外刷新。
  Future<void> flush() async {}

  /// 所有文件夹（按创建时间排序）。
  List<NoteFolder> get folders => List.unmodifiable(_folders);

  /// 所有笔记元信息（按更新时间倒序，不含正文全文）。
  List<NoteMeta> noteMetas() => List.unmodifiable(_metas);

  /// 按 id 读取单篇完整笔记；不存在时返回 null。
  Note? noteById(String id) {
    final rows = _db.select('SELECT * FROM notes WHERE id = ?', [id]);
    return rows.isEmpty ? null : _noteFromRow(rows.first);
  }

  /// 读取全部完整笔记。仅供备份、图片清理与测试使用，避免高频调用。
  List<Note> allNotes() {
    final rows = _db.select('SELECT * FROM notes ORDER BY updated_at DESC');
    return rows.map(_noteFromRow).toList();
  }

  /// 完整数据库快照，供备份与测试使用（按创建顺序，保持旧版内存快照语义）。
  NoteDatabase get database => NoteDatabase(
        folders: folders,
        notes: _db
            .select('SELECT * FROM notes ORDER BY created_at ASC, rowid ASC')
            .map(_noteFromRow)
            .toList(),
      );

  /// 在 SQLite 侧按标题或正文搜索，返回命中的笔记 id 集合。
  ///
  /// 上锁笔记只匹配标题，与原有行为一致；扫描在 C 层完成，
  /// 不把正文复制到 Dart 内存。
  Set<String> searchNoteIds(String query) {
    final term = query.trim().toLowerCase();
    if (term.isEmpty) return _metas.map((item) => item.id).toSet();
    final escaped = term
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    final pattern = '%$escaped%';
    final rows = _db.select('''
      SELECT id FROM notes
      WHERE title LIKE ? ESCAPE '\\'
         OR (is_locked = 0 AND plain_text LIKE ? ESCAPE '\\')
    ''', [pattern, pattern]);
    return rows.map((row) => row['id'].toString()).toSet();
  }

  NoteFolder addFolder(String name) {
    final folder = NoteFolder(name: name.trim());
    _insertFolder(folder);
    _reloadFolders();
    _changed();
    return folder;
  }

  void renameFolder(String id, String name) {
    final index = _folders.indexWhere((item) => item.id == id);
    if (index < 0 || name.trim().isEmpty) return;
    _db.execute('UPDATE folders SET name = ? WHERE id = ?', [name.trim(), id]);
    _reloadFolders();
    _changed();
  }

  void deleteFolder(String id) {
    _db.execute('BEGIN');
    try {
      _db.execute(
          'UPDATE notes SET folder_id = NULL WHERE folder_id = ?', [id]);
      _db.execute('DELETE FROM folders WHERE id = ?', [id]);
      _db.execute('COMMIT');
    } catch (error) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    _reloadFolders();
    _reloadMetas();
    _changed();
  }

  Note createNote({String? folderId, NoteFormat format = NoteFormat.markdown}) {
    final note = Note(
      title: '未命名笔记',
      content: format == NoteFormat.rich ? '' : '',
      folderId: folderId,
      format: format,
    );
    _insertNote(note);
    _refreshMeta(note.id);
    _metas.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    _changed();
    return note;
  }

  void updateNote(Note note, {String? title, String? content}) {
    if (_closed) return;
    final updatedAt = DateTime.now().millisecondsSinceEpoch;
    final nextContent = content ?? note.content;
    final plain = note.format == NoteFormat.rich && isRichHtml(nextContent)
        ? richHtmlToPlainText(nextContent)
        : nextContent;
    _db.execute(
      '''
      UPDATE notes SET title = ?, content = ?, plain_text = ?, updated_at = ?
      WHERE id = ?
      ''',
      [
        title ?? note.title,
        nextContent,
        plain,
        updatedAt,
        note.id,
      ],
    );
    _refreshMeta(note.id);
    _metas.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    _changed();
  }

  void setReadOnly(String noteId, bool value) {
    if (_closed) return;
    _db.execute(
      'UPDATE notes SET is_read_only = ? WHERE id = ?',
      [value ? 1 : 0, noteId],
    );
    _refreshMeta(noteId);
    _changed();
  }

  void setLocked(String noteId, bool value) {
    if (_closed) return;
    _db.execute(
      'UPDATE notes SET is_locked = ? WHERE id = ?',
      [value ? 1 : 0, noteId],
    );
    _refreshMeta(noteId);
    _changed();
  }

  void setFormat(String noteId, NoteFormat format) {
    if (_closed) return;
    final current = noteById(noteId);
    final plain = current == null
        ? ''
        : (current.format == NoteFormat.rich && isRichHtml(current.content)
            ? richHtmlToPlainText(current.content)
            : current.content);
    _db.execute(
      'UPDATE notes SET format = ?, plain_text = ? WHERE id = ?',
      [format.storageValue, plain, noteId],
    );
    _refreshMeta(noteId);
    _changed();
  }

  void moveNote(String noteId, String? folderId) {
    if (_closed) return;
    _db.execute(
      'UPDATE notes SET folder_id = ? WHERE id = ?',
      [folderId, noteId],
    );
    _refreshMeta(noteId);
    _changed();
  }

  void deleteNote(String noteId) {
    _db.execute('DELETE FROM notes WHERE id = ?', [noteId]);
    _refreshMeta(noteId);
    _changed();
    // 清理不再被任何笔记引用的图片，避免本地残留。
    unawaited(
      NoteImageStore.pruneUnusedImages(
        allNotes().map((note) => note.content),
      ),
    );
  }

  List<Note> importMarkdown(
    List<MarkdownDraft> drafts, {
    String? folderId,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final imported = <Note>[];
    _db.execute('BEGIN');
    try {
      for (var index = 0; index < drafts.length; index++) {
        final draft = drafts[index];
        final note = Note(
          title: draft.title,
          content: draft.content,
          folderId: folderId,
          createdAt: now + index,
          updatedAt: now + index,
        );
        _insertNote(note);
        imported.add(note);
      }
      _db.execute('COMMIT');
    } catch (error) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    if (imported.isNotEmpty) {
      _reloadMetas();
      _changed();
    }
    return imported;
  }

  String exportJson({bool pretty = false}) {
    final data = database;
    return pretty
        ? const JsonEncoder.withIndent('  ').convert(data.toJson())
        : jsonEncode(data.toJson());
  }

  Future<void> importJson(String raw, {required bool replace}) async {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('文件内容不是有效的备份对象');
    }
    final imported = NoteDatabase.fromJson(decoded);
    if (!replace) {
      final folderIdMap = <String, String>{};
      _db.execute('BEGIN');
      try {
        for (final folder in imported.folders) {
          final copy =
              NoteFolder(name: folder.name, createdAt: folder.createdAt);
          folderIdMap[folder.id] = copy.id;
          _insertFolder(copy);
        }
        for (final note in imported.notes) {
          _insertNote(Note(
            title: note.title,
            content: note.content,
            folderId: folderIdMap[note.folderId],
            isReadOnly: note.isReadOnly,
            isLocked: note.isLocked,
            format: note.format,
            createdAt: note.createdAt,
            updatedAt: note.updatedAt,
          ));
        }
        _db.execute('COMMIT');
      } catch (error) {
        _db.execute('ROLLBACK');
        rethrow;
      }
    } else {
      _replaceDatabaseInTransaction(imported);
    }
    _reloadFolders();
    _reloadMetas();
    _changed();
  }

  /// 关闭数据库；应用退出或测试结束时调用。
  void close() {
    if (_closed) return;
    _closed = true;
    _db.dispose();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
    close();
  }
}
