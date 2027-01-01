import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'markdown_import.dart';
import 'models.dart';
import 'note_images.dart';

class NoteStore extends ChangeNotifier {
  NoteStore._(this._preferences, this.database);

  final SharedPreferences _preferences;
  NoteDatabase database;
  Timer? _saveTimer;
  bool _disposed = false;

  static const storageKey = 'simple_note_database_v1';

  static Future<NoteStore> load() async {
    final preferences = await SharedPreferences.getInstance();
    final raw = preferences.getString(storageKey);
    NoteDatabase database;
    if (raw == null || raw.isEmpty) {
      database = NoteDatabase.seed();
    } else {
      try {
        database = NoteDatabase.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
      } catch (_) {
        database = NoteDatabase.seed();
      }
    }
    final store = NoteStore._(preferences, database);
    await store.flush();
    return store;
  }

  void _changed() {
    if (_disposed) return;
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 450), () {
      flush();
    });
  }

  Future<void> flush() async {
    _saveTimer?.cancel();
    await _preferences.setString(storageKey, jsonEncode(database.toJson()));
  }

  NoteFolder addFolder(String name) {
    final folder = NoteFolder(name: name.trim());
    database.folders.add(folder);
    _changed();
    return folder;
  }

  void renameFolder(String id, String name) {
    final index = database.folders.indexWhere((item) => item.id == id);
    if (index < 0 || name.trim().isEmpty) return;
    database.folders[index] =
        database.folders[index].copyWith(name: name.trim());
    _changed();
  }

  void deleteFolder(String id) {
    database.folders.removeWhere((item) => item.id == id);
    for (final note in database.notes) {
      if (note.folderId == id) note.folderId = null;
    }
    _changed();
  }

  Note createNote({String? folderId}) {
    final note = Note(title: '未命名笔记', folderId: folderId);
    database.notes.insert(0, note);
    _changed();
    return note;
  }

  void updateNote(Note note, {String? title, String? content}) {
    final index = database.notes.indexWhere((item) => item.id == note.id);
    if (index < 0) return;
    database.notes[index] = note.copyWith(
      title: title,
      content: content,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _changed();
  }

  void setReadOnly(String noteId, bool value) {
    final index = database.notes.indexWhere((item) => item.id == noteId);
    if (index < 0) return;
    final current = database.notes[index];
    database.notes[index] = current.copyWith(
      isReadOnly: value,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _changed();
  }

  void setLocked(String noteId, bool value) {
    final index = database.notes.indexWhere((item) => item.id == noteId);
    if (index < 0) return;
    final current = database.notes[index];
    database.notes[index] = current.copyWith(
      isLocked: value,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _changed();
  }

  void moveNote(String noteId, String? folderId) {
    final index = database.notes.indexWhere((item) => item.id == noteId);
    if (index < 0) return;
    final current = database.notes[index];
    database.notes[index] = current.copyWith(
      folderId: folderId,
      clearFolder: folderId == null,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _changed();
  }

  void deleteNote(String noteId) {
    database.notes.removeWhere((item) => item.id == noteId);
    _changed();
    // 清理不再被任何笔记引用的图片，避免本地残留。
    unawaited(
      NoteImageStore.pruneUnusedImages(
        database.notes.map((note) => note.content),
      ),
    );
  }

  List<Note> importMarkdown(
    List<MarkdownDraft> drafts, {
    String? folderId,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final imported = <Note>[];
    for (var index = 0; index < drafts.length; index++) {
      final draft = drafts[index];
      final note = Note(
        title: draft.title,
        content: draft.content,
        folderId: folderId,
        createdAt: now + index,
        updatedAt: now + index,
      );
      database.notes.insert(0, note);
      imported.add(note);
    }
    if (imported.isNotEmpty) _changed();
    return imported;
  }

  String exportJson({bool pretty = true}) {
    return const JsonEncoder.withIndent('  ').convert(database.toJson());
  }

  Future<void> importJson(String raw, {required bool replace}) async {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('文件内容不是有效的备份对象');
    }
    final imported = NoteDatabase.fromJson(decoded);
    if (!replace) {
      final folderIdMap = <String, String>{};
      for (final folder in imported.folders) {
        final copy = NoteFolder(name: folder.name, createdAt: folder.createdAt);
        folderIdMap[folder.id] = copy.id;
        database.folders.add(copy);
      }
      for (final note in imported.notes) {
        database.notes.add(Note(
          title: note.title,
          content: note.content,
          folderId: folderIdMap[note.folderId],
          isReadOnly: note.isReadOnly,
          isLocked: note.isLocked,
          createdAt: note.createdAt,
          updatedAt: note.updatedAt,
        ));
      }
    } else {
      database = imported;
    }
    await flush();
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _saveTimer?.cancel();
    super.dispose();
  }
}
