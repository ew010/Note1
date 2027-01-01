import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

export 'markdown_format.dart' show MarkdownFormatIntent, shortcutLabel;

import 'document_outline.dart';
import 'export_service.dart';
import 'font_scale.dart';
import 'font_scale_dialog.dart';
import 'markdown_format.dart';
import 'markdown_import.dart';
import 'markdown_preview.dart';
import 'models.dart';
import 'note_format.dart';
import 'note_images.dart';
import 'rich_html.dart';
import 'rich_text_editor.dart';
import 'security.dart';
import 'storage.dart';
import 'theme.dart';
import 'translation_dialog.dart';
import 'wechat_import.dart';
import 'wechat_import_dialog.dart';

const allNotesKey = '__all_notes__';
const unfiledNotesKey = '__unfiled_notes__';

class _MarkdownFormatAction extends Action<MarkdownFormatIntent> {
  _MarkdownFormatAction(this.onFormat);

  final void Function(MarkdownFormat format) onFormat;

  @override
  void invoke(MarkdownFormatIntent intent) => onFormat(intent.format);
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await NoteImageStore.init();
  final store = await NoteStore.load();
  final passwordService = await PasswordService.load();
  runApp(
    SimpleNoteApp(store: store, passwordService: passwordService),
  );
}

class SimpleNoteApp extends StatefulWidget {
  const SimpleNoteApp({
    Key? key,
    required this.store,
    required this.passwordService,
    this.initialThemeMode,
    this.initialFontScale,
  }) : super(key: key);

  final NoteStore store;
  final PasswordService passwordService;
  final AppThemeMode? initialThemeMode;
  final double? initialFontScale;

  @override
  State<SimpleNoteApp> createState() => _SimpleNoteAppState();
}

class _SimpleNoteAppState extends State<SimpleNoteApp> {
  late AppThemeMode themeMode;
  late double fontScale;

  @override
  void initState() {
    super.initState();
    themeMode = widget.initialThemeMode ?? AppThemeMode.system;
    if (widget.initialThemeMode == null) {
      AppTheme.loadMode().then((saved) {
        if (mounted) setState(() => themeMode = saved);
      });
    }
    fontScale = normalizeFontScale(widget.initialFontScale ?? defaultFontScale);
    if (widget.initialFontScale == null) {
      FontScalePreference.load().then((saved) {
        if (mounted) setState(() => fontScale = saved);
      });
    }
  }

  Future<void> changeThemeMode(AppThemeMode mode) async {
    setState(() => themeMode = mode);
    await AppTheme.saveMode(mode);
  }

  Future<void> changeFontScale(double scale) async {
    final next = normalizeFontScale(scale);
    setState(() => fontScale = next);
    await FontScalePreference.save(next);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '简记',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme:
          themeMode == AppThemeMode.black ? AppTheme.black() : AppTheme.dark(),
      themeMode: AppTheme.materialThemeMode(themeMode),
      home: Builder(
        builder: (context) {
          final brightness = AppTheme.effectiveBrightness(
            themeMode,
            MediaQuery.of(context).platformBrightness,
          );
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: AppTheme.overlayStyle(brightness, mode: themeMode),
            child: HomePage(
              store: widget.store,
              passwordService: widget.passwordService,
              themeMode: themeMode,
              effectiveBrightness: brightness,
              onThemeModeChanged: changeThemeMode,
              fontScale: fontScale,
              onFontScaleChanged: changeFontScale,
            ),
          );
        },
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({
    Key? key,
    required this.store,
    required this.passwordService,
    this.themeMode = AppThemeMode.system,
    this.effectiveBrightness = Brightness.light,
    required this.onThemeModeChanged,
    this.fontScale = defaultFontScale,
    required this.onFontScaleChanged,
  }) : super(key: key);

  final NoteStore store;
  final PasswordService passwordService;
  final AppThemeMode themeMode;
  final Brightness effectiveBrightness;
  final ValueChanged<AppThemeMode> onThemeModeChanged;
  final double fontScale;
  final ValueChanged<double> onFontScaleChanged;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String selectedFolderKey = allNotesKey;
  String? selectedNoteId;

  /// 顶部多标签页中打开的笔记，按打开顺序排列；selectedNoteId 为当前标签。
  final List<String> openNoteIds = <String>[];
  String searchQuery = '';
  final searchController = TextEditingController();
  final Set<String> unlockedNoteIds = <String>{};

  static const maxOpenTabs = 12;

  NoteStore get store => widget.store;
  PasswordService get passwordService => widget.passwordService;

  @override
  void initState() {
    super.initState();
    store.addListener(_onStoreChanged);
  }

  void _onStoreChanged() {
    if (mounted) setState(() => _pruneTabs());
  }

  Note? _noteById(String id) {
    return store.noteById(id);
  }

  /// 笔记被删除或数据被替换后，清理失效标签并保持当前标签有效。
  void _pruneTabs() {
    final valid = store.noteMetas().map((note) => note.id).toSet();
    openNoteIds.removeWhere((id) => !valid.contains(id));
    unlockedNoteIds.removeWhere((id) => !valid.contains(id));
    if (openNoteIds.isEmpty) {
      selectedNoteId = null;
    } else if (selectedNoteId == null ||
        !openNoteIds.contains(selectedNoteId)) {
      selectedNoteId = openNoteIds.last;
    }
  }

  /// 在顶部标签栏中打开或切换到指定笔记。
  void _activateTab(String noteId) {
    if (_noteById(noteId) == null) return;
    if (!openNoteIds.contains(noteId)) {
      openNoteIds.add(noteId);
      while (openNoteIds.length > maxOpenTabs) {
        final removed = openNoteIds.removeAt(0);
        unlockedNoteIds.remove(removed);
      }
    }
    selectedNoteId = noteId;
  }

  void closeTab(String noteId) {
    final index = openNoteIds.indexOf(noteId);
    if (index < 0) return;
    setState(() {
      openNoteIds.removeAt(index);
      unlockedNoteIds.remove(noteId);
      if (selectedNoteId == noteId) {
        if (openNoteIds.isEmpty) {
          selectedNoteId = null;
        } else {
          final next = index < openNoteIds.length ? index : index - 1;
          selectedNoteId = openNoteIds[next.clamp(0, openNoteIds.length - 1)];
        }
      }
    });
  }

  @override
  void dispose() {
    store.removeListener(_onStoreChanged);
    searchController.dispose();
    super.dispose();
  }

  String get currentTitle {
    if (selectedFolderKey == allNotesKey) return '全部笔记';
    if (selectedFolderKey == unfiledNotesKey) return '未归档';
    return store.folders
        .firstWhere(
          (folder) => folder.id == selectedFolderKey,
          orElse: () => NoteFolder(name: '文件夹'),
        )
        .name;
  }

  String? get currentFolderId =>
      selectedFolderKey.startsWith('__') ? null : selectedFolderKey;

  void selectFolder(String key) {
    setState(() {
      selectedFolderKey = key;
      selectedNoteId = null;
      unlockedNoteIds.clear();
      searchController.clear();
      searchQuery = '';
    });
  }

  /// 返回笔记列表，保留已打开的标签以便快速切回。
  void closeNote() {
    setState(() {
      selectedNoteId = null;
      unlockedNoteIds.clear();
    });
  }

  /// 新建笔记时先选定格式，创建后该笔记格式固定不可更改。
  Future<void> createNote() async {
    final format = await showDialog<NoteFormat>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('新建笔记'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '选择笔记格式，创建后不可更改：',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                leading: const Icon(Icons.code_outlined),
                title: const Text('Markdown 格式'),
                subtitle: const Text('源码编辑与所见即所得预览，不支持插入图片'),
                onTap: () =>
                    Navigator.pop(dialogContext, NoteFormat.markdown),
              ),
            ),
            const SizedBox(height: 8),
            Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                leading: const Icon(Icons.article_outlined),
                title: const Text('富文本格式'),
                subtitle: const Text('所见即所得编辑，支持字体颜色、插入与粘贴图片'),
                onTap: () => Navigator.pop(dialogContext, NoteFormat.rich),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (format == null || !mounted) return;
    final note = store.createNote(folderId: currentFolderId, format: format);
    setState(() {
      unlockedNoteIds.clear();
      _activateTab(note.id);
    });
  }

  Future<void> createFolder() async {
    final name = await showFolderDialog(context);
    if (name == null) return;
    store.addFolder(name);
    setState(() => selectedFolderKey = allNotesKey);
  }

  Future<void> editFolder(NoteFolder folder) async {
    final name = await showFolderDialog(context, initialName: folder.name);
    if (name == null) return;
    store.renameFolder(folder.id, name);
    setState(() {});
  }

  Future<void> deleteFolder(NoteFolder folder) async {
    final count =
        store.noteMetas().where((note) => note.folderId == folder.id).length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除文件夹？'),
        content: Text(
          count == 0
              ? '“${folder.name}”将被删除。'
              : '“${folder.name}”将被删除，其中 $count 篇笔记会移动到“未归档”，不会丢失。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除文件夹'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    store.deleteFolder(folder.id);
    if (selectedFolderKey == folder.id) {
      setState(() {
        selectedFolderKey = unfiledNotesKey;
        selectedNoteId = null;
      });
    }
  }

  Future<NoteExportFormat?> _pickExportFormat() {
    return showDialog<NoteExportFormat>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('选择导出格式'),
        content: SizedBox(
          width: 320,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final format in NoteExportFormat.values)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(format.label),
                    subtitle: Text(format.description),
                    onTap: () => Navigator.pop(dialogContext, format),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  Future<void> exportBackup() async {
    if (store.noteMetas().any((note) => note.isLocked)) {
      if (passwordService.hasPassword) {
        final verified = await showUnlockPasswordDialog(
          context,
          passwordService,
          title: '验证解锁密码',
          message: '备份中包含已上锁的笔记，请输入解锁密码后导出。',
          confirmLabel: '验证并导出',
        );
        if (!verified || !mounted) return;
      } else if (!await _setNewPassword(showSuccess: false)) {
        return;
      }
    }
    if (!mounted) return;
    try {
      final json = store.exportJson();
      final imageDirectory = NoteImageStore.baseDirectory;
      final hasImages = imageDirectory != null &&
          store.allNotes().any(
                (note) => NoteImageStore.existingImageNames(
                  note.content,
                  directory: imageDirectory,
                ).isNotEmpty,
              );
      if (hasImages) {
        final result = await exportBinaryFile(
          fileName: backupArchiveFileName(),
          bytes: buildBackupZip(
            json,
            markdownContents: store.allNotes().map((note) => note.content),
            imageDirectory: imageDirectory,
          ),
          mimeType: 'application/zip',
          shareTitle: '简记完整备份（含图片）',
        );
        _showMessage('${result.message}（已包含笔记图片）');
        return;
      }
      final result = await exportTextFile(
        fileName: backupFileName(),
        content: json,
        mimeType: 'application/json',
        shareTitle: '简记完整备份',
      );
      _showMessage(result.message);
    } catch (error) {
      _showMessage('导出失败：$error', isError: true);
    }
  }

  Future<void> exportNote(
    String noteId, {
    bool skipLockCheck = false,
    NoteExportFormat? format,
  }) async {
    final note = store.noteById(noteId);
    if (note == null) return;
    if (!skipLockCheck && !await _confirmLockedAccess(note, action: '导出')) {
      return;
    }
    if (!mounted) return;
    format ??= await _pickExportFormat();
    if (format == null || !mounted) return;
    try {
      final imageDirectory = NoteImageStore.baseDirectory;
      final imageNames = imageDirectory == null
          ? const <String>[]
          : NoteImageStore.existingImageNames(
              note.content,
              directory: imageDirectory,
            );
      if (imageNames.isNotEmpty) {
        // 含图片时导出的是 ZIP 压缩包，必须使用 .zip 后缀，
        // 否则保存成 .html/.md 后用文本编辑器打开会显示二进制乱码。
        final result = await exportBinaryFile(
          fileName: '${safeFileName(note.title)}_含图片.zip',
          bytes: buildNoteMarkdownZip(
            note,
            imageDirectory: imageDirectory,
            format: format,
          ),
          mimeType: 'application/zip',
          shareTitle: '${note.title}（含 ${imageNames.length} 张图片）',
        );
        _showMessage('${result.message}（已连同 ${imageNames.length} 张图片打包，解压后打开其中的 ${format.extension} 文件）');
        return;
      }
      final result = await exportTextFile(
        fileName: '${safeFileName(note.title)}${format.extension}',
        content: noteToExport(note, format),
        mimeType: format.mimeType,
        shareTitle: note.title,
      );
      _showMessage(result.message);
    } catch (error) {
      _showMessage('导出失败：$error', isError: true);
    }
  }

  Future<void> exportFolder(
    NoteFolder folder, {
    NoteExportFormat? format,
  }) async {
    final notes =
        store.allNotes().where((note) => note.folderId == folder.id).toList();
    if (notes.isEmpty) {
      _showMessage('“${folder.name}”中没有可导出的笔记');
      return;
    }

    final lockedNote = notes.where((note) => note.isLocked).firstOrNull;
    if (lockedNote != null &&
        !await _confirmLockedAccess(lockedNote, action: '导出文件夹')) {
      return;
    }
    if (!mounted) return;
    format ??= await _pickExportFormat();
    if (format == null || !mounted) return;

    try {
      final result = await exportBinaryFile(
        fileName: folderExportFileName(folder.name, format),
        bytes: buildFolderMarkdownZip(
          notes,
          imageDirectory: NoteImageStore.baseDirectory,
          format: format,
        ),
        mimeType: 'application/zip',
        shareTitle: '${folder.name} · ${format.label}',
      );
      _showMessage(result.message);
    } catch (error) {
      _showMessage('导出失败：$error', isError: true);
    }
  }

  Future<bool> _setNewPassword({bool showSuccess = true}) async {
    final password = await showSetPasswordDialog(context);
    if (password == null) return false;
    await passwordService.setPassword(password);
    if (showSuccess) _showMessage('解锁密码已设置');
    return true;
  }

  Future<bool> _confirmLockedAccess(Note note, {required String action}) async {
    if (!note.isLocked) return true;
    if (!passwordService.hasPassword) {
      return _setNewPassword();
    }
    if (!mounted) return false;
    return showUnlockPasswordDialog(
      context,
      passwordService,
      message: '这篇笔记已上锁，请输入解锁密码后$action。',
      confirmLabel: '验证',
    );
  }

  Future<void> openNote(String noteId) async {
    final note = store.noteById(noteId);
    if (note == null) return;
    if (note.isLocked && !await _confirmLockedAccess(note, action: '打开')) {
      return;
    }
    if (!mounted) return;
    // 每次打开笔记都先进只读预览，旧版本中可编辑的笔记也会自动收紧。
    if (!note.isReadOnly) store.setReadOnly(note.id, true);
    setState(() {
      unlockedNoteIds.clear();
      if (note.isLocked) unlockedNoteIds.add(note.id);
      _activateTab(note.id);
    });
  }

  Future<void> toggleNoteLock(String noteId) async {
    final note = store.noteById(noteId);
    if (note == null) return;
    if (note.isLocked) {
      if (passwordService.hasPassword) {
        final verified = await showUnlockPasswordDialog(
          context,
          passwordService,
          title: '取消上锁',
          message: '请输入解锁密码以取消这篇笔记的上锁。',
          confirmLabel: '确认取消',
        );
        if (!verified || !mounted) return;
      }
      store.setLocked(note.id, false);
      setState(() => unlockedNoteIds.remove(note.id));
      _showMessage('已取消上锁');
      return;
    }

    if (!passwordService.hasPassword &&
        !await _setNewPassword(showSuccess: false)) {
      return;
    }
    if (!mounted) return;
    store.setLocked(note.id, true);
    setState(() {
      if (selectedNoteId == note.id) {
        unlockedNoteIds.add(note.id);
      } else {
        unlockedNoteIds.remove(note.id);
      }
    });
    _showMessage('笔记已上锁，离开后需密码才能再次打开');
  }

  Future<void> managePassword() async {
    if (!passwordService.hasPassword) {
      if (await _setNewPassword(showSuccess: false)) {
        _showMessage('解锁密码已设置');
      }
      return;
    }
    final verified = await showUnlockPasswordDialog(
      context,
      passwordService,
      title: '验证当前密码',
      message: '修改解锁密码前，请输入当前密码。',
      confirmLabel: '验证',
    );
    if (!verified || !mounted) return;
    final password = await showSetPasswordDialog(context, isChange: true);
    if (password == null) return;
    await passwordService.setPassword(password);
    if (!mounted) return;
    setState(() {
      selectedNoteId = null;
      unlockedNoteIds.clear();
    });
    _showMessage('解锁密码已修改，请重新打开已上锁的笔记');
  }

  Future<void> importBackup() async {
    try {
      final source = await pickBackupSource();
      if (source == null) return;
      final replace = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('选择导入方式'),
          content: Text(
            '${source.hasImages ? '备份中包含 ${source.images.length} 张图片，将一并恢复。\n\n' : ''}'
            '合并导入会保留现有内容，并把备份中的笔记作为新副本添加。替换导入会清空当前数据，请谨慎选择。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('合并导入'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(primary: Colors.red),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('替换导入'),
            ),
          ],
        ),
      );
      if (replace == null) return;
      if (source.hasImages) {
        await NoteImageStore.restoreImages(source.images);
      }
      await store.importJson(source.json, replace: replace);
      if (!mounted) return;
      setState(() {
        selectedFolderKey = allNotesKey;
        selectedNoteId = null;
        unlockedNoteIds.clear();
      });
      _showMessage(replace ? '备份已替换导入' : '备份已合并导入');
    } catch (error) {
      _showMessage('导入失败：$error', isError: true);
    }
  }

  Future<void> importMarkdownFiles() async {
    try {
      final drafts = await pickMarkdownFiles();
      if (drafts.isEmpty) return;
      final imported = store.importMarkdown(drafts, folderId: currentFolderId);
      if (!mounted || imported.isEmpty) return;
      setState(() {
        unlockedNoteIds.clear();
        selectedNoteId = imported.first.id;
      });
      _showMessage('已导入 ${imported.length} 篇 Markdown 笔记');
    } catch (error) {
      _showMessage('导入 Markdown 失败：$error', isError: true);
    }
  }

  Future<void> importWechatArticle() async {
    final article = await showDialog<WechatArticle>(
      context: context,
      builder: (context) => const WechatImportDialog(),
    );
    if (article == null || !mounted) return;
    final imported = store.importMarkdown(
      [
        MarkdownDraft(
          sourceName: article.sourceUrl,
          title: article.title,
          content: article.toNoteContent(),
        ),
      ],
      folderId: currentFolderId,
    );
    if (imported.isEmpty || !mounted) return;
    setState(() {
      unlockedNoteIds.clear();
      selectedNoteId = imported.first.id;
    });
    _showMessage('已保存公众号文章：${article.title}');
  }

  Future<void> showThemeModeDialog() async {
    final mode = await showDialog<AppThemeMode>(
      context: context,
      builder: (context) {
        final palette = AppPalette.of(context);
        return SimpleDialog(
          title: const Text('夜间模式'),
          children: [
            for (final option in AppThemeMode.values)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, option),
                child: Row(
                  children: [
                    Radio<AppThemeMode>(
                      value: option,
                      groupValue: widget.themeMode,
                      onChanged: (_) => Navigator.pop(context, option),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        themeModeLabel(option),
                        style: TextStyle(color: palette.textTitle),
                      ),
                    ),
                    if (widget.themeMode == option)
                      Icon(Icons.check, color: palette.primary, size: 20),
                  ],
                ),
              ),
          ],
        );
      },
    );
    if (mode != null) widget.onThemeModeChanged(mode);
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red.shade600 : null,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    if (width >= 1000) {
      return Scaffold(
        body: SafeArea(
          child: Row(
            children: [
              SizedBox(width: 264, child: _buildSidebar()),
              const VerticalDivider(width: 1),
              SizedBox(width: 366, child: _buildNoteList()),
              const VerticalDivider(width: 1),
              Expanded(
                child: Column(
                  children: [
                    _buildNoteTabs(),
                    Expanded(child: _buildEditor(showBack: false)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (width >= 720) {
      return Scaffold(
        body: SafeArea(
          child: Row(
            children: [
              SizedBox(width: 252, child: _buildSidebar()),
              const VerticalDivider(width: 1),
              Expanded(
                child: selectedNoteId == null
                    ? _buildNoteList()
                    : Column(
                        children: [
                          _buildNoteTabs(),
                          Expanded(child: _buildEditor(showBack: true)),
                        ],
                      ),
              ),
            ],
          ),
        ),
      );
    }
    // 手机上软键盘弹出时收起外层 AppBar：笔记页已有自己的操作栏，
    // 两层顶部导航叠加会白白吃掉 56px，把小屏正文压到只剩一两行。
    final keyboardOpen = MediaQuery.of(context).viewInsets.bottom > 0;
    return Scaffold(
      appBar: keyboardOpen
          ? null
          : AppBar(
        title: Text(selectedNoteId == null ? currentTitle : '编辑笔记'),
        leading: selectedNoteId == null
            ? null
            : IconButton(
                tooltip: '返回笔记列表',
                icon: const Icon(Icons.arrow_back),
                onPressed: closeNote,
              ),
        actions: [
          if (selectedNoteId == null) ...[
            IconButton(
              key: const Key('theme-mode-toggle'),
              tooltip: '夜间模式',
              onPressed: showThemeModeDialog,
              icon: Icon(
                widget.effectiveBrightness == Brightness.dark
                    ? Icons.dark_mode_outlined
                    : Icons.light_mode_outlined,
              ),
            ),
            IconButton(
              tooltip: '解锁密码',
              onPressed: managePassword,
              icon: Icon(
                passwordService.hasPassword
                    ? Icons.password
                    : Icons.password_outlined,
              ),
            ),
            PopupMenuButton<String>(
              tooltip: '更多操作',
              icon: const Icon(Icons.more_vert),
              onSelected: (value) {
                if (value == 'markdown') importMarkdownFiles();
                if (value == 'wechat') importWechatArticle();
                if (value == 'import') importBackup();
                if (value == 'export') exportBackup();
                if (value == 'export_folder' && currentFolderId != null) {
                  final folder = store.folders
                      .where((item) => item.id == currentFolderId)
                      .firstOrNull;
                  if (folder != null) exportFolder(folder);
                }
              },
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: 'markdown',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.article_outlined),
                    title: Text('导入 Markdown'),
                  ),
                ),
                const PopupMenuItem(
                  value: 'wechat',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.public),
                    title: Text('导入公众号文章'),
                  ),
                ),
                const PopupMenuItem(
                  value: 'import',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.file_upload_outlined),
                    title: Text('导入备份'),
                  ),
                ),
                const PopupMenuItem(
                  value: 'export',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.file_download_outlined),
                    title: Text('导出备份'),
                  ),
                ),
                PopupMenuItem(
                  value: 'export_folder',
                  enabled: currentFolderId != null,
                  child: const ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.archive_outlined),
                    title: Text('导出当前文件夹 Markdown'),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 4),
          ],
        ],
      ),
      drawer: _buildSidebar(),
      // 软键盘弹出时由 Scaffold 统一扣除键盘高度，只扣一次；
      // SafeArea 只负责状态栏与刘海，不再重复避让底部，避免手机正文区被压没。
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        bottom: false,
        child: selectedNoteId == null
            ? _buildNoteList()
            : Column(
                children: [
                  Offstage(
                    offstage: MediaQuery.of(context).viewInsets.bottom > 0,
                    child: _buildNoteTabs(),
                  ),
                  Expanded(child: _buildEditor(showBack: false)),
                ],
              ),
      ),
      floatingActionButton: selectedNoteId == null
          ? FloatingActionButton.extended(
              onPressed: createNote,
              icon: const Icon(Icons.add),
              label: const Text('新建笔记'),
            )
          : null,
    );
  }

  Widget _buildSidebar() {
    final palette = AppPalette.of(context);
    final notes = store.noteMetas();
    final folders = store.folders;
    return Drawer(
      elevation: 0,
      child: ColoredBox(
        color: palette.sidebar,
        child: Column(
          children: [
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 18),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: palette.primary,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.edit_note, color: Colors.white),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '简记',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: palette.textTitle,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const Key('sidebar-theme-toggle'),
                    tooltip: '夜间模式',
                    onPressed: showThemeModeDialog,
                    icon: Icon(
                      widget.effectiveBrightness == Brightness.dark
                          ? Icons.dark_mode_outlined
                          : Icons.light_mode_outlined,
                    ),
                  ),
                  IconButton(
                    tooltip: '新建文件夹',
                    onPressed: createFolder,
                    icon: const Icon(Icons.create_new_folder_outlined),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                children: [
                  _sidebarTile(
                    key: allNotesKey,
                    icon: Icons.notes,
                    label: '全部笔记',
                    count: notes.length,
                  ),
                  _sidebarTile(
                    key: unfiledNotesKey,
                    icon: Icons.inbox_outlined,
                    label: '未归档',
                    count: notes.where((note) => note.folderId == null).length,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 18, 14, 6),
                    child: Text(
                      '文件夹',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                  for (final folder in folders)
                    _sidebarTile(
                      key: folder.id,
                      icon: Icons.folder_outlined,
                      label: folder.name,
                      count: notes
                          .where((note) => note.folderId == folder.id)
                          .length,
                      folder: folder,
                    ),
                  if (folders.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        '还没有文件夹，点击右上角创建一个。',
                        style: TextStyle(color: palette.textSecondary),
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                child: Column(
                  children: [
                    ListTile(
                      dense: true,
                      leading: Icon(
                        passwordService.hasPassword
                            ? Icons.password
                            : Icons.password_outlined,
                      ),
                      title: Text(
                        passwordService.hasPassword ? '修改解锁密码' : '设置解锁密码',
                      ),
                      onTap: managePassword,
                    ),
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.article_outlined),
                      title: const Text('导入 Markdown'),
                      onTap: importMarkdownFiles,
                    ),
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.public),
                      title: const Text('导入公众号文章'),
                      onTap: importWechatArticle,
                    ),
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.file_upload_outlined),
                      title: const Text('导入备份'),
                      onTap: importBackup,
                    ),
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.file_download_outlined),
                      title: const Text('导出备份'),
                      onTap: exportBackup,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sidebarTile({
    required String key,
    required IconData icon,
    required String label,
    required int count,
    NoteFolder? folder,
  }) {
    final selected = selectedFolderKey == key;
    final palette = AppPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected ? palette.sidebarSelected : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: ListTile(
          dense: true,
          selected: selected,
          selectedTileColor: palette.sidebarSelected,
          leading: Icon(
            icon,
            size: 21,
            color: selected ? palette.primaryText : palette.textSecondary,
          ),
          title: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected ? palette.selectedTitle : palette.textBody,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
          subtitle: Text('$count 篇'),
          trailing: folder == null
              ? null
              : PopupMenuButton<String>(
                  tooltip: '文件夹操作',
                  icon: const Icon(Icons.more_horiz, size: 20),
                  onSelected: (value) {
                    if (value == 'rename') editFolder(folder);
                    if (value == 'export') exportFolder(folder);
                    if (value == 'delete') deleteFolder(folder);
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: 'rename', child: Text('重命名')),
                    PopupMenuItem(
                      value: 'export',
                      child: Text('导出为 Markdown'),
                    ),
                    PopupMenuItem(value: 'delete', child: Text('删除文件夹')),
                  ],
                ),
          onTap: () {
            selectFolder(key);
            Navigator.of(context).maybePop();
          },
        ),
      ),
    );
  }

  /// 列表摘要只截取正文开头，避免每次列表刷新都处理整篇大文档。
  String _listPreview(String content) {
    const maxPreviewChars = 140;
    var start = 0;
    while (start < content.length) {
      final code = content.codeUnitAt(start);
      if (code == 0x20 || code == 0x0A || code == 0x0D || code == 0x09) {
        start++;
      } else {
        break;
      }
    }
    if (start >= content.length) return '暂无正文';
    final end = start + maxPreviewChars < content.length
        ? start + maxPreviewChars
        : content.length;
    var snippet = content.substring(start, end);
    final lastCode = snippet.codeUnitAt(snippet.length - 1);
    if (lastCode >= 0xD800 && lastCode <= 0xDBFF) {
      snippet = snippet.substring(0, snippet.length - 1);
    }
    final normalized =
        snippet.replaceAll('\n', ' ').replaceAll('\r', '').trim();
    return normalized.isEmpty ? '暂无正文' : normalized;
  }

  Widget _buildNoteList() {
    final palette = AppPalette.of(context);
    final query = searchQuery.trim().toLowerCase();
    final matches = query.isEmpty ? null : store.searchNoteIds(query);
    final notes = store.noteMetas().where((note) {
      final inFolder = selectedFolderKey == allNotesKey
          ? true
          : selectedFolderKey == unfiledNotesKey
              ? note.folderId == null
              : note.folderId == selectedFolderKey;
      final matchesSearch = matches == null || matches.contains(note.id);
      return inFolder && matchesSearch;
    }).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
          child: TextField(
            controller: searchController,
            onChanged: (value) => setState(() => searchQuery = value),
            decoration: InputDecoration(
              hintText: '搜索标题或正文',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: searchQuery.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清除搜索',
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () {
                        searchController.clear();
                        setState(() => searchQuery = '');
                      },
                    ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
          child: Row(
            children: [
              Text(
                currentTitle,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: palette.textTitle,
                ),
              ),
              const Spacer(),
              Text(
                '${notes.length} 篇',
                style: TextStyle(color: palette.textSecondary),
              ),
              IconButton(
                key: const Key('export-folder-markdown'),
                tooltip: '导出文件夹 Markdown',
                onPressed: currentFolderId == null
                    ? null
                    : () {
                        final folder = store.folders
                            .where((item) => item.id == currentFolderId)
                            .firstOrNull;
                        if (folder != null) exportFolder(folder);
                      },
                icon: const Icon(Icons.archive_outlined, size: 20),
              ),
              IconButton(
                tooltip: '新建笔记',
                onPressed: createNote,
                icon: const Icon(Icons.add, size: 20),
              ),
            ],
          ),
        ),
        Expanded(
          child: notes.isEmpty
              ? _emptyState(
                  icon: searchQuery.isNotEmpty
                      ? Icons.search_off
                      : Icons.note_alt_outlined,
                  title: searchQuery.isNotEmpty ? '没有匹配的笔记' : '这里还没有笔记',
                  message:
                      searchQuery.isNotEmpty ? '试试其他关键词。' : '点击“新建笔记”开始记录。',
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 96),
                  itemCount: notes.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 4),
                  itemBuilder: (context, index) {
                    final note = notes[index];
                    final selected = note.id == selectedNoteId;
                    final previewText = note.isLocked
                        ? '已上锁 · 输入密码后查看'
                        : _listPreview(note.preview);
                    return Card(
                      margin: EdgeInsets.zero,
                      color: selected ? palette.cardSelected : palette.card,
                      child: ListTile(
                        selected: selected,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 8),
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                note.title.isEmpty ? '未命名笔记' : note.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: selected
                                      ? palette.selectedTitle
                                      : palette.textTitle,
                                ),
                              ),
                            ),
                            if (note.isLocked)
                              Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: Icon(
                                  Icons.lock,
                                  size: 15,
                                  color: palette.primary,
                                ),
                              ),
                            if (note.isReadOnly)
                              Padding(
                                padding: const EdgeInsets.only(left: 5),
                                child: Icon(
                                  Icons.edit_off_outlined,
                                  size: 15,
                                  color: palette.textSecondary,
                                ),
                              ),
                          ],
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 4),
                            Text(
                              previewText,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: note.isLocked
                                    ? palette.primary
                                    : palette.textSecondary,
                                height: 1.35,
                                fontWeight: note.isLocked
                                    ? FontWeight.w500
                                    : FontWeight.normal,
                              ),
                            ),
                            const SizedBox(height: 7),
                            Text(
                              formatDate(note.updatedAt),
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.textMuted,
                              ),
                            ),
                          ],
                        ),
                        trailing: PopupMenuButton<String>(
                          tooltip: '笔记操作',
                          icon: const Icon(Icons.more_horiz, size: 20),
                          onSelected: (value) async {
                            if (value == 'lock') {
                              await toggleNoteLock(note.id);
                            } else if (value == 'readonly') {
                              store.setReadOnly(note.id, !note.isReadOnly);
                            } else if (value == 'export') {
                              await exportNote(note.id);
                            } else if (value == 'delete') {
                              await confirmDeleteNote(note.id);
                            }
                          },
                          itemBuilder: (context) => [
                            PopupMenuItem(
                              value: 'lock',
                              child: Text(note.isLocked ? '取消上锁' : '上锁'),
                            ),
                            PopupMenuItem(
                              value: 'readonly',
                              child: Text(note.isReadOnly ? '取消只读' : '设为只读'),
                            ),
                            const PopupMenuItem(
                              value: 'export',
                              child: Text('导出 Markdown'),
                            ),
                            const PopupMenuItem(
                              value: 'delete',
                              child: Text('删除笔记'),
                            ),
                          ],
                        ),
                        onTap: () => openNote(note.id),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildNoteTabs() {
    final palette = AppPalette.of(context);
    final tabs = openNoteIds.map(_noteById).whereType<Note>().toList();
    if (selectedNoteId == null || tabs.isEmpty) {
      return const SizedBox.shrink();
    }
    return Container(
      key: const Key('note-tab-bar'),
      height: 44,
      decoration: BoxDecoration(
        color: palette.sidebar,
        border: Border(bottom: BorderSide(color: palette.divider)),
      ),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        itemCount: tabs.length,
        separatorBuilder: (_, __) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final note = tabs[index];
          return _buildNoteTab(
            note,
            active: note.id == selectedNoteId,
            palette: palette,
          );
        },
      ),
    );
  }

  Widget _buildNoteTab(
    Note note, {
    required bool active,
    required AppPalette palette,
  }) {
    return Container(
      key: Key('note-tab-${note.id}'),
      decoration: BoxDecoration(
        color: active ? palette.cardSelected : palette.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: active ? palette.primarySoftBorder : palette.border,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () {
          if (selectedNoteId != note.id) {
            setState(() => selectedNoteId = note.id);
          }
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 4, 0),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                note.isLocked ? Icons.lock_outline : Icons.description_outlined,
                size: 14,
                color: active ? palette.primary : palette.textMuted,
              ),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 150),
                child: Text(
                  note.title.trim().isEmpty ? '未命名笔记' : note.title,
                  key: Key('note-tab-title-${note.id}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    color:
                        active ? palette.selectedTitle : palette.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              IconButton(
                key: Key('close-tab-${note.id}'),
                tooltip: '关闭标签',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints.tightFor(width: 24, height: 24),
                icon: Icon(Icons.close, size: 14, color: palette.textMuted),
                onPressed: () => closeTab(note.id),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEditor({required bool showBack}) {
    final note =
        selectedNoteId == null ? null : store.noteById(selectedNoteId!);
    if (note == null) {
      return _emptyState(
        icon: Icons.edit_note_outlined,
        title: '选择一篇笔记',
        message: '从左侧选择笔记，或新建一篇开始记录。',
      );
    }
    if (note.isLocked && !unlockedNoteIds.contains(note.id)) {
      return _emptyState(
        icon: Icons.lock_outline,
        title: '这篇笔记已上锁',
        message: '请从列表点击笔记并输入解锁密码。',
      );
    }
    return NoteEditor(
      key: ValueKey(note.id),
      note: note,
      store: store,
      fontScale: widget.fontScale,
      onFontScaleChanged: widget.onFontScaleChanged,
      onShowThemeMode: showThemeModeDialog,
      onManagePassword: managePassword,
      showBack: showBack,
      onBack: closeNote,
      onToggleLock: () => toggleNoteLock(note.id),
      onDeleted: () {
        setState(() {
          unlockedNoteIds.remove(note.id);
          _pruneTabs();
        });
        _showMessage('笔记已删除');
      },
      onExport: () => exportNote(note.id, skipLockCheck: true),
      onOpenNote: (noteId) {
        setState(() {
          unlockedNoteIds.clear();
          _activateTab(noteId);
        });
      },
      keyboardOpen: MediaQuery.of(context).viewInsets.bottom > 0,
    );
  }

  Future<void> confirmDeleteNote(String noteId) async {
    final note = store.noteById(noteId);
    if (note == null) return;
    if (note.isLocked && !await _confirmLockedAccess(note, action: '删除')) {
      return;
    }
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这篇笔记？'),
        content: Text('“${note.title}”将被永久删除，此操作无法撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(primary: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    store.deleteNote(note.id);
    setState(() {
      unlockedNoteIds.remove(note.id);
      _pruneTabs();
    });
  }

  Widget _emptyState({
    required IconData icon,
    required String title,
    required String message,
  }) {
    final palette = AppPalette.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                color: palette.primarySoft,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Icon(icon, size: 36, color: palette.primaryIcon),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: palette.textBody,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: palette.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

class NoteEditor extends StatefulWidget {
  const NoteEditor({
    Key? key,
    required this.note,
    required this.store,
    this.fontScale = defaultFontScale,
    required this.onFontScaleChanged,
    required this.onShowThemeMode,
    required this.onManagePassword,
    required this.showBack,
    required this.onBack,
    required this.onToggleLock,
    required this.onDeleted,
    required this.onExport,
    required this.onOpenNote,
    this.keyboardOpen = false,
  }) : super(key: key);

  final Note note;
  final NoteStore store;
  final double fontScale;
  final ValueChanged<double> onFontScaleChanged;
  final VoidCallback onShowThemeMode;
  final VoidCallback onManagePassword;
  final bool showBack;
  final VoidCallback onBack;
  final VoidCallback onToggleLock;
  final VoidCallback onDeleted;
  final VoidCallback onExport;
  final ValueChanged<String> onOpenNote;
  final bool keyboardOpen;

  @override
  State<NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<NoteEditor> {
  late final TextEditingController titleController;
  late final TextEditingController contentController;
  late final FocusNode contentFocusNode;
  late final ScrollController _scrollController;
  late final ScrollController _previewScrollController;
  final GlobalKey _scrollViewportKey = GlobalKey();
  final GlobalKey _previewViewportKey = GlobalKey();
  final GlobalKey _contentFieldKey = GlobalKey();
  final GlobalKey<MarkdownPreviewState> _previewKey =
      GlobalKey<MarkdownPreviewState>();
  final GlobalKey<RichTextEditorState> _richEditorKey =
      GlobalKey<RichTextEditorState>();
  final List<GlobalKey> _previewHeadingKeys = <GlobalKey>[];
  bool _isEditing = false;
  bool _showOutline = false;
  int _activeHeadingIndex = -1;
  List<DocumentHeading> _headings = const [];
  Timer? _saveDebounce;
  Timer? _contentDebounce;
  bool _savePending = false;
  int _charCount = 0;

  /// 超过该字数时提示源码编辑可能变慢。
  static const int largeDocumentCharThreshold = 30000;

  @override
  void initState() {
    super.initState();
    titleController = TextEditingController(text: widget.note.title);
    contentController = TextEditingController(text: widget.note.content);
    contentFocusNode = FocusNode();
    _scrollController = ScrollController();
    _previewScrollController = ScrollController();
    _headings = _extractHeadings(contentController.text);
    _charCount = _plainContent(contentController.text).characters.length;
    _syncPreviewHeadingKeys();
    contentController.addListener(_onContentChanged);
  }

  /// 输入时防抖保存，避免每次按键都重写整个数据库。
  void _scheduleSave() {
    if (!_isEditing) return;
    _savePending = true;
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 350), _flushSave);
  }

  void _flushSave() {
    _saveDebounce?.cancel();
    if (!_savePending) return;
    _savePending = false;
    widget.store.updateNote(
      widget.note,
      title: titleController.text,
      content: contentController.text,
    );
  }

  @override
  void dispose() {
    contentController.removeListener(_onContentChanged);
    _saveDebounce?.cancel();
    _contentDebounce?.cancel();
    if (_savePending) {
      // 离开笔记时仍有未写入的修改：避开当前 build 阶段异步写回。
      final store = widget.store;
      final note = widget.note;
      final title = titleController.text;
      final content = contentController.text;
      _savePending = false;
      scheduleMicrotask(() {
        store.updateNote(note, title: title, content: content);
      });
    }
    _scrollController.dispose();
    _previewScrollController.dispose();
    titleController.dispose();
    contentController.dispose();
    contentFocusNode.dispose();
    super.dispose();
  }

  void _onContentChanged() {
    _scheduleSave();
    _contentDebounce?.cancel();
    _contentDebounce =
        Timer(const Duration(milliseconds: 220), _refreshDerived);
  }

  /// 重新提取标题并统计字数：输入过程中防抖执行，避免每次按键扫描全文。
  void _refreshDerived() {
    _contentDebounce?.cancel();
    final text = contentController.text;
    final next = _extractHeadings(text);
    final structureChanged = next.length != _headings.length ||
        next.asMap().entries.any((entry) {
          final old = _headings[entry.key];
          return old.level != entry.value.level ||
              old.title != entry.value.title;
        });
    if (structureChanged) {
      _headings = next;
      if (_activeHeadingIndex >= next.length) {
        _activeHeadingIndex = next.length - 1;
      }
      _syncPreviewHeadingKeys();
    }
    final nextCharCount = _plainContent(text).characters.length;
    final countChanged = nextCharCount != _charCount;
    _charCount = nextCharCount;
    if (mounted && (structureChanged || countChanged)) {
      setState(() {});
    }
  }

  void _syncPreviewHeadingKeys() {
    while (_previewHeadingKeys.length < _headings.length) {
      _previewHeadingKeys.add(GlobalKey());
    }
    if (_previewHeadingKeys.length > _headings.length) {
      _previewHeadingKeys.removeRange(
        _headings.length,
        _previewHeadingKeys.length,
      );
    }
  }

  NoteFormat get _noteFormat =>
      (widget.store.noteById(widget.note.id) ?? widget.note).format;

  List<DocumentHeading> _extractHeadings(String text) =>
      _noteFormat == NoteFormat.rich && isRichHtml(text)
          ? richHtmlHeadings(text)
          : extractDocumentHeadings(text);

  String _plainContent(String text) =>
      _noteFormat == NoteFormat.rich && isRichHtml(text)
          ? richHtmlToPlainText(text)
          : text;

  void _applyFormat(MarkdownFormat format) {
    if (!_isEditing || _noteFormat == NoteFormat.rich) return;
    applyMarkdownFormat(contentController, format);
  }

  void _onRichTextChanged(String value) {
    if (contentController.text == value) return;
    contentController.text = value;
    _scheduleSave();
  }

  void _showEditorMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red.shade600 : null,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _insertImage() async {
    if (!_isEditing) return;
    if (!_noteFormat.supportsImages) {
      _showEditorMessage('仅富文本格式支持插入图片', isError: true);
      return;
    }
    try {
      final picked = await NoteImageStore.pickImages();
      if (!mounted) return;
      if (picked.references.isEmpty) {
        if (picked.skipped.isNotEmpty) {
          _showEditorMessage(
            '未插入图片：${picked.skipped.length} 张图片超过 20 MB 或无法读取',
            isError: true,
          );
        }
        return;
      }
      final richState = _richEditorKey.currentState;
      if (richState != null) {
        if (richState.insertImages(picked.references) == 0) return;
        _flushSave();
      } else {
        final snippet = insertNoteImages(contentController, picked.references);
        if (snippet.isEmpty) return;
        final latest = widget.store.noteById(widget.note.id) ?? widget.note;
        widget.store.updateNote(
          latest,
          title: titleController.text,
          content: contentController.text,
        );
        if (_isEditing) {
          contentFocusNode.requestFocus();
        }
      }
      final skipped = picked.skipped.isEmpty
          ? ''
          : '，${picked.skipped.length} 张因过大或无法读取已跳过';
      _showEditorMessage(
        '已插入 ${picked.references.length} 张图片$skipped',
        isError: picked.skipped.isNotEmpty,
      );
    } catch (error) {
      if (!mounted) return;
      _showEditorMessage('插入图片失败：$error', isError: true);
    }
  }

  Map<LogicalKeySet, Intent> get _formatShortcuts => {
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyB):
            const MarkdownFormatIntent(MarkdownFormat.bold),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyB):
            const MarkdownFormatIntent(MarkdownFormat.bold),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyI):
            const MarkdownFormatIntent(MarkdownFormat.italic),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyI):
            const MarkdownFormatIntent(MarkdownFormat.italic),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyX):
            const MarkdownFormatIntent(MarkdownFormat.strikethrough),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyX):
            const MarkdownFormatIntent(MarkdownFormat.strikethrough),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyE):
            const MarkdownFormatIntent(MarkdownFormat.inlineCode),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyE):
            const MarkdownFormatIntent(MarkdownFormat.inlineCode),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyK):
            const MarkdownFormatIntent(MarkdownFormat.link),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyK):
            const MarkdownFormatIntent(MarkdownFormat.link),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyH):
            const MarkdownFormatIntent(MarkdownFormat.heading1),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyH):
            const MarkdownFormatIntent(MarkdownFormat.heading1),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.alt,
                LogicalKeyboardKey.digit2):
            const MarkdownFormatIntent(MarkdownFormat.heading2),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.alt,
                LogicalKeyboardKey.digit2):
            const MarkdownFormatIntent(MarkdownFormat.heading2),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.alt,
                LogicalKeyboardKey.digit3):
            const MarkdownFormatIntent(MarkdownFormat.heading3),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.alt,
                LogicalKeyboardKey.digit3):
            const MarkdownFormatIntent(MarkdownFormat.heading3),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyL):
            const MarkdownFormatIntent(MarkdownFormat.bulletList),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyL):
            const MarkdownFormatIntent(MarkdownFormat.bulletList),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyO):
            const MarkdownFormatIntent(MarkdownFormat.numberedList),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyO):
            const MarkdownFormatIntent(MarkdownFormat.numberedList),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyQ):
            const MarkdownFormatIntent(MarkdownFormat.quote),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyQ):
            const MarkdownFormatIntent(MarkdownFormat.quote),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyC):
            const MarkdownFormatIntent(MarkdownFormat.codeBlock),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.shift,
                LogicalKeyboardKey.keyC):
            const MarkdownFormatIntent(MarkdownFormat.codeBlock),
      };

  TextStyle _contentTextStyle(AppPalette palette) => TextStyle(
        fontSize: 16 * widget.fontScale,
        height: 1.75,
        color: palette.textBody,
      );

  void _openOutline() {
    if (_contentDebounce?.isActive ?? false) {
      _refreshDerived();
    }
    if (MediaQuery.of(context).size.width >= 1000) {
      setState(() => _showOutline = !_showOutline);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => SizedBox(
        height: 380,
        child: _buildOutlinePanel(showClose: true),
      ),
    );
  }

  Future<void> _jumpToHeading(int index) async {
    if (_contentDebounce?.isActive ?? false) {
      _refreshDerived();
    }
    if (index < 0 || index >= _headings.length) return;
    final heading = _headings[index];
    setState(() => _activeHeadingIndex = index);
    if (MediaQuery.of(context).size.width < 1000 && Navigator.canPop(context)) {
      Navigator.pop(context);
    }
    if (!mounted) return;

    // 富文本格式（只读或编辑）：按标题序号定位到对应行。
    if (_noteFormat == NoteFormat.rich) {
      _richEditorKey.currentState?.scrollToHeading(index);
      return;
    }

    // Markdown 只读模式：交给分段预览，必要时先加载该标题所在分段再滚动。
    if (!_isEditing) {
      final previewState = _previewKey.currentState;
      if (previewState != null) {
        await previewState.ensureHeadingVisible(index);
      }
      return;
    }

    // Markdown 源码编辑模式：按源码文本的字符位置滚动到对应标题。
    final scrollContext = _scrollViewportKey.currentContext;
    final contentContext = _contentFieldKey.currentContext;
    final scrollBox = scrollContext?.findRenderObject() as RenderBox?;
    final contentBox = contentContext?.findRenderObject() as RenderBox?;
    if (scrollBox == null ||
        contentBox == null ||
        !_scrollController.hasClients) {
      return;
    }

    if (!mounted) return;
    final currentContext = context;
    final painter = TextPainter(
      text: TextSpan(
        text: contentController.text,
        style: _contentTextStyle(AppPalette.of(currentContext)),
      ),
      textScaleFactor: MediaQuery.textScaleFactorOf(currentContext),
      maxLines: null,
      textDirection: Directionality.of(currentContext),
    )..layout(maxWidth: contentBox.size.width);

    final caret = painter.getOffsetForCaret(
      TextPosition(offset: heading.offset, affinity: TextAffinity.downstream),
      Rect.zero,
    );
    final contentTop = contentBox.localToGlobal(Offset.zero).dy;
    final viewportTop = scrollBox.localToGlobal(Offset.zero).dy;
    final target =
        (_scrollController.offset + contentTop - viewportTop + caret.dy - 16)
            .clamp(0.0, _scrollController.position.maxScrollExtent);

    await _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _jumpToTop() async {
    setState(() => _activeHeadingIndex = -1);
    if (MediaQuery.of(context).size.width < 1000 && Navigator.canPop(context)) {
      Navigator.pop(context);
    }
    if (!mounted) return;
    if (_previewScrollController.hasClients) {
      await _previewScrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
    if (_scrollController.hasClients) {
      await _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Widget _buildOutlinePanel({bool showClose = false}) {
    final palette = AppPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          decoration: BoxDecoration(
            color: palette.surface,
            border: Border(bottom: BorderSide(color: palette.divider)),
          ),
          child: Row(
            children: [
              Icon(Icons.list_alt, size: 18, color: palette.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '文档目录（${_headings.length}）',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: palette.textStrong,
                  ),
                ),
              ),
              TextButton(
                onPressed: _jumpToTop,
                child: const Text('回到顶部'),
              ),
              if (showClose)
                IconButton(
                  tooltip: '关闭目录',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                )
              else
                IconButton(
                  tooltip: '收起目录',
                  onPressed: () => setState(() => _showOutline = false),
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
        ),
        Expanded(
          child: _headings.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    '暂无标题目录\n在正文中使用 #、##、### 创建标题后，这里会自动生成可跳转的目录。',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.6,
                      color: palette.textSecondary,
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: _headings.length,
                  itemBuilder: (context, index) {
                    final heading = _headings[index];
                    final active = index == _activeHeadingIndex;
                    final indent = (heading.level - 1) * 12.0;
                    return Tooltip(
                      message: '跳转到 ${heading.title}',
                      child: InkWell(
                        onTap: () => _jumpToHeading(index),
                        child: Container(
                          padding: EdgeInsets.fromLTRB(
                            12 + indent,
                            9,
                            12,
                            9,
                          ),
                          color: active
                              ? palette.primary.withOpacity(0.12)
                              : Colors.transparent,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.subdirectory_arrow_right,
                                size: 14,
                                color: active
                                    ? palette.primary
                                    : palette.textMuted,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  heading.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: heading.level <= 2 ? 15 : 14,
                                    fontWeight: heading.level == 1 || active
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: active
                                        ? palette.primary
                                        : palette.textBody,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  void _toggleEditing() {
    final note = widget.store.noteById(widget.note.id) ?? widget.note;
    final next = !_isEditing;
    if (!next) {
      // 退出编辑前把挂起的修改和派生数据立即落定。
      _flushSave();
      if (_contentDebounce?.isActive ?? false) {
        _refreshDerived();
      }
    }
    setState(() => _isEditing = next);
    widget.store.setReadOnly(note.id, !next);
  }

  /// 把译文包装为富文本 HTML，避免覆盖原文后丢失富文本格式标记。
  static String _wrapTranslationAsRich(String text) {
    final escaped = text
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    return escaped
        .split('\n')
        .map((line) => '<p>${line.trim().isEmpty ? '' : line}</p>')
        .join();
  }

  Future<void> _translate() async {
    final note = widget.store.noteById(widget.note.id) ?? widget.note;
    final source = _plainContent(contentController.text);
    if (source.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前笔记没有可翻译的正文')),
      );
      return;
    }

    final outcome = await showDialog<TranslationOutcome>(
      context: context,
      builder: (context) => TranslationDialog(
        sourceText: source,
        canReplace: _isEditing && !note.isReadOnly,
        noteId: note.id,
      ),
    );
    if (outcome == null || !mounted) return;
    final translated = _noteFormat == NoteFormat.rich
        ? _wrapTranslationAsRich(outcome.text)
        : outcome.text;

    if (outcome.replaceOriginal) {
      final nextContent = translated;
      contentController.text = nextContent;
      widget.store.updateNote(
        note,
        title: titleController.text,
        content: nextContent,
      );
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已用译文替换当前正文')),
      );
      return;
    }

    final baseTitle = titleController.text.trim();
    final created = widget.store.createNote(
      folderId: note.folderId,
      format: _noteFormat,
    );
    widget.store.updateNote(
      created,
      title: '${baseTitle.isEmpty ? '未命名笔记' : baseTitle}（译文）',
      content: translated,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('译文已另存为新笔记')),
    );
    widget.onOpenNote(created.id);
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这篇笔记？'),
        content: const Text('删除后无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(primary: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    widget.store.deleteNote(widget.note.id);
    widget.onDeleted();
  }

  Widget _formatButton(
    String label,
    IconData icon,
    MarkdownFormat format,
    AppPalette palette,
  ) {
    return Tooltip(
      message: label,
      child: IconButton(
        onPressed: () => _applyFormat(format),
        icon: Icon(icon, size: 19, color: palette.textSecondary),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Widget _buildFormatToolbar(AppPalette palette) {
    return Container(
      height: 44,
      color: palette.sidebar,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          _formatButton(shortcutLabel('粗体 Ctrl+B'), Icons.format_bold,
              MarkdownFormat.bold, palette),
          _formatButton(shortcutLabel('斜体 Ctrl+I'), Icons.format_italic,
              MarkdownFormat.italic, palette),
          _formatButton(
              shortcutLabel('删除线 Ctrl+Shift+X'),
              Icons.format_strikethrough,
              MarkdownFormat.strikethrough,
              palette),
          _formatButton(shortcutLabel('行内代码 Ctrl+E'), Icons.code,
              MarkdownFormat.inlineCode, palette),
          _formatButton(shortcutLabel('链接 Ctrl+K'), Icons.link,
              MarkdownFormat.link, palette),
          _formatButton(shortcutLabel('一级标题 Ctrl+Shift+H'), Icons.title,
              MarkdownFormat.heading1, palette),
          _formatButton(shortcutLabel('二级标题 Ctrl+Alt+2'), Icons.format_size,
              MarkdownFormat.heading2, palette),
          _formatButton(shortcutLabel('三级标题 Ctrl+Alt+3'), Icons.format_size,
              MarkdownFormat.heading3, palette),
          _formatButton(shortcutLabel('无序列表 Ctrl+Shift+L'),
              Icons.format_list_bulleted, MarkdownFormat.bulletList, palette),
          _formatButton(shortcutLabel('有序列表 Ctrl+Shift+O'),
              Icons.format_list_numbered, MarkdownFormat.numberedList, palette),
          _formatButton(shortcutLabel('引用 Ctrl+Shift+Q'), Icons.format_quote,
              MarkdownFormat.quote, palette),
          _formatButton(shortcutLabel('代码块 Ctrl+Shift+C'), Icons.data_object,
              MarkdownFormat.codeBlock, palette),
        ],
      ),
    );
  }

  Widget _wrapWithShortcuts(Widget child) {
    if (!_isEditing) return child;
    return Shortcuts(
      shortcuts: _formatShortcuts,
      child: Actions(
        actions: {
          MarkdownFormatIntent: _MarkdownFormatAction(_applyFormat),
        },
        child: child,
      ),
    );
  }

  Widget _buildTitleHeader(
    AppPalette palette,
    String folderName,
    int updatedAt, {
    bool compact = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: titleController,
          readOnly: !_isEditing,
          onChanged: (_) => _scheduleSave(),
          style: TextStyle(
            fontSize: (compact ? 20 : 28) * widget.fontScale,
            fontWeight: FontWeight.w700,
            color: palette.textStrong,
          ),
          decoration: const InputDecoration(
            hintText: '笔记标题',
            border: InputBorder.none,
            filled: false,
            contentPadding: EdgeInsets.zero,
          ),
        ),
        if (!compact) ...[
          const SizedBox(height: 8),
          Text(
            '$folderName · 更新于 ${formatDate(updatedAt, includeTime: true)}',
            style: TextStyle(
              fontSize: 12,
              color: palette.textMuted,
            ),
          ),
          const SizedBox(height: 20),
        ],
      ],
    );
  }

  Widget _buildRichEditorPane(
    AppPalette palette,
    String folderName,
    int updatedAt, {
    required bool readOnly,
    bool compact = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding:
              EdgeInsets.fromLTRB(24, compact ? 6 : 20, 24, 0),
          child: _buildTitleHeader(
            palette,
            folderName,
            updatedAt,
            compact: compact,
          ),
        ),
        Expanded(
          child: RichTextEditor(
            key: _richEditorKey,
            value: contentController.text,
            onChanged: readOnly ? (_) {} : _onRichTextChanged,
            readOnly: readOnly,
            scale: widget.fontScale,
            palette: palette,
            imageDirectory: NoteImageStore.baseDirectory,
            onInsertImage: _insertImage,
            onImageError: (message) =>
                _showEditorMessage(message, isError: true),
            keyboardOpen: widget.keyboardOpen,
          ),
        ),
      ],
    );
  }

  Widget _buildEditorPane(
    AppPalette palette,
    String folderName,
    int updatedAt, {
    bool compact = false,
  }) {
    if (_noteFormat == NoteFormat.rich) {
      return _buildRichEditorPane(
        palette,
        folderName,
        updatedAt,
        readOnly: false,
        compact: compact,
      );
    }
    return _wrapWithShortcuts(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_isEditing)
            Container(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: palette.divider)),
              ),
              child: _buildFormatToolbar(palette),
            ),
          Expanded(
            child: SingleChildScrollView(
              key: _scrollViewportKey,
              controller: _scrollController,
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildTitleHeader(
                    palette,
                    folderName,
                    updatedAt,
                    compact: compact,
                  ),
                  TextField(
                    key: _contentFieldKey,
                    controller: contentController,
                    focusNode: contentFocusNode,
                    readOnly: !_isEditing,
                    minLines: 12,
                    maxLines: null,
                    keyboardType: TextInputType.multiline,
                    style: _contentTextStyle(palette),
                    decoration: const InputDecoration(
                      hintText: '开始输入正文…',
                      border: InputBorder.none,
                      filled: false,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreviewPane(
    AppPalette palette,
    String title,
    String folderName,
    int updatedAt, {
    bool showHeader = false,
  }) {
    final text = contentController.text;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        // 滚动接近底部时自动加载下一批 Markdown 分段。
        if (notification.metrics.extentAfter < 600) {
          _previewKey.currentState?.loadMore();
        }
        return false;
      },
      child: SingleChildScrollView(
        key: _previewViewportKey,
        controller: _previewScrollController,
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showHeader) ...[
              Text(
                title,
                style: TextStyle(
                  fontSize: 28 * widget.fontScale,
                  fontWeight: FontWeight.w700,
                  color: palette.textStrong,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '$folderName · 更新于 ${formatDate(updatedAt, includeTime: true)}',
                style: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
              const SizedBox(height: 16),
              Divider(color: palette.divider, height: 1),
              const SizedBox(height: 16),
            ],
            if (text.trim().isEmpty)
              Text(
                '开始输入正文，这里会实时显示 Markdown 排版效果…',
                style: TextStyle(
                  fontSize: 14 * widget.fontScale,
                  color: palette.textMuted,
                ),
              )
            else
              MarkdownPreview(
                key: _previewKey,
                data: text,
                palette: palette,
                headings: _headings,
                headingKeys: _previewHeadingKeys,
                scale: widget.fontScale,
                imageDirectory: NoteImageStore.baseDirectory,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildNoteContent(
    AppPalette palette,
    String noteTitle,
    String folderName,
    int updatedAt, {
    bool compact = false,
  }) {
    // 富文本格式使用 HTML 富文本编辑器渲染真实行内样式；Markdown 格式只读即所见即所得。
    if (_noteFormat == NoteFormat.rich) {
      return _buildRichEditorPane(
        palette,
        folderName,
        updatedAt,
        readOnly: !_isEditing,
        compact: compact,
      );
    }
    if (!_isEditing) {
      return _buildPreviewPane(
        palette,
        noteTitle,
        folderName,
        updatedAt,
        showHeader: true,
      );
    }
    return _buildEditorPane(palette, folderName, updatedAt, compact: compact);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final note = widget.store.noteById(widget.note.id) ?? widget.note;
    final folders = widget.store.folders;
    final folderName = folders
            .where((folder) => folder.id == note.folderId)
            .map((folder) => folder.name)
            .firstOrNull ??
        '未归档';
    // 键盘弹出或屏幕较矮时，按手机真实可用高度收紧装饰区。
    // 只改变间距与 Offstage，绝不卸载输入控件，避免焦点丢失导致键盘收起。
    final keyboardOpen = widget.keyboardOpen;
    final compact = keyboardOpen || MediaQuery.of(context).size.height < 520;
    final density = compact ? VisualDensity.compact : VisualDensity.standard;

    return Column(
      children: [
        Container(
          padding: compact
              ? const EdgeInsets.fromLTRB(8, 2, 6, 2)
              : const EdgeInsets.fromLTRB(16, 10, 12, 10),
          decoration: BoxDecoration(
            color: palette.surface,
            border: Border(bottom: BorderSide(color: palette.divider)),
          ),
          child: Row(
            children: [
              if (widget.showBack)
                IconButton(
                  tooltip: '返回列表',
                  onPressed: widget.onBack,
                  visualDensity: density,
                  icon: const Icon(Icons.arrow_back),
                ),
              DropdownButtonHideUnderline(
                child: DropdownButton<String?>(
                  value: folders.any((folder) => folder.id == note.folderId)
                      ? note.folderId
                      : null,
                  borderRadius: BorderRadius.circular(12),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('未归档'),
                    ),
                    for (final folder in folders)
                      DropdownMenuItem<String?>(
                        value: folder.id,
                        child: Text(folder.name),
                      ),
                  ],
                  onChanged: _isEditing
                      ? (value) => widget.store.moveNote(note.id, value)
                      : null,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: _isEditing ? '完成编辑' : '编辑',
                onPressed: _toggleEditing,
                visualDensity: density,
                icon: Icon(
                  _isEditing ? Icons.check : Icons.edit_outlined,
                  color: _isEditing ? palette.primary : null,
                ),
              ),
              IconButton(
                tooltip: '文档目录',
                onPressed: _openOutline,
                visualDensity: density,
                icon: Icon(
                  _showOutline ? Icons.list_alt : Icons.list_alt_outlined,
                  color: _showOutline ? palette.primary : null,
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '更多操作',
                onSelected: (value) {
                  if (value == 'lock') widget.onToggleLock();
                  if (value == 'font') {
                    showFontScaleDialog(
                      context,
                      initialScale: widget.fontScale,
                      onChanged: widget.onFontScaleChanged,
                    );
                  }
                  if (value == 'export') widget.onExport();
                  if (value == 'translate') _translate();
                  if (value == 'delete') _delete();
                  if (value == 'theme') widget.onShowThemeMode();
                  if (value == 'password') widget.onManagePassword();
                },
                itemBuilder: (context) => [
                  PopupMenuItem<String>(
                    value: 'lock',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        note.isLocked ? Icons.lock_open : Icons.lock_outline,
                      ),
                      title: Text(note.isLocked ? '取消上锁' : '上锁'),
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'font',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.format_size),
                      title: Text('字体大小'),
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'export',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.ios_share),
                      title: Text('导出 Markdown'),
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'translate',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.translate),
                      title: Text('翻译'),
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'delete',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.delete_outline),
                      title: Text('删除笔记'),
                    ),
                  ),
                  const PopupMenuDivider(),
                  const PopupMenuItem<String>(
                    value: 'theme',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.dark_mode_outlined),
                      title: Text('夜间模式'),
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'password',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.password_outlined),
                      title: Text('解锁密码'),
                    ),
                  ),
                ],
                child: const Icon(Icons.more_vert),
              ),
            ],
          ),
        ),
        if (note.isLocked)
          Container(
            width: double.infinity,
            color: palette.successBanner,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
            child: Row(
              children: [
                Icon(Icons.lock_open, size: 17, color: palette.successText),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '已解锁查看，离开笔记后将自动重新上锁',
                    style: TextStyle(color: palette.successText, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        Offstage(
          offstage: keyboardOpen,
          child: Container(
          width: double.infinity,
          color: _isEditing ? palette.successBanner : palette.infoBanner,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
          child: Row(
            children: [
              Icon(
                _isEditing ? Icons.edit_outlined : Icons.edit_off_outlined,
                size: 17,
                color: _isEditing ? palette.successText : palette.infoText,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _isEditing
                      ? (_noteFormat == NoteFormat.rich
                          ? '富文本格式（新建时选定）：支持字体颜色、字号、插入与粘贴图片，点击“完成编辑”返回只读预览'
                          : 'Markdown 源码编辑模式（新建时选定）：不支持插入图片，点击“完成编辑”返回预览')
                      : '只读 · ${_noteFormat.label}格式（新建时选定）：点击“编辑”进入${_noteFormat == NoteFormat.rich ? '富文本' : 'Markdown 源码'}模式',
                  style: TextStyle(
                    color: _isEditing ? palette.successText : palette.infoText,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          ),
        ),
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: _buildNoteContent(
                  palette,
                  note.title,
                  folderName,
                  note.updatedAt,
                  compact: compact,
                ),
              ),
              if (MediaQuery.of(context).size.width >= 1000 && _showOutline)
                Container(
                  width: 260,
                  decoration: BoxDecoration(
                    color: palette.sidebar,
                    border: Border(left: BorderSide(color: palette.divider)),
                  ),
                  child: _buildOutlinePanel(),
                ),
            ],
          ),
        ),
        Offstage(
          offstage: keyboardOpen,
          child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
          decoration: BoxDecoration(
            color: palette.surface,
            border: Border(top: BorderSide(color: palette.divider)),
          ),
          child: Row(
            children: [
              Icon(Icons.check_circle_outline,
                  size: 15, color: palette.saveIcon),
              const SizedBox(width: 6),
              Text(
                '自动保存到本机',
                style: TextStyle(fontSize: 12, color: palette.textSecondary),
              ),
              const Spacer(),
              if (_isEditing &&
                  _noteFormat == NoteFormat.markdown &&
                  _charCount > largeDocumentCharThreshold) ...[
                Icon(Icons.info_outline, size: 13, color: palette.textMuted),
                const SizedBox(width: 4),
                Text(
                  '大文档源码编辑可能较慢 · ',
                  style: TextStyle(fontSize: 12, color: palette.textMuted),
                ),
              ],
              Text(
                '$_charCount 字',
                style: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
            ],
          ),
          ),
        ),
      ],
    );
  }
}

Future<String?> showFolderDialog(
  BuildContext context, {
  String initialName = '',
}) async {
  final controller = TextEditingController(text: initialName);
  final formKey = GlobalKey<FormState>();
  final name = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(initialName.isEmpty ? '新建文件夹' : '重命名文件夹'),
      content: Form(
        key: formKey,
        child: TextFormField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(labelText: '文件夹名称'),
          validator: (value) {
            if (value == null || value.trim().isEmpty) return '请输入名称';
            return null;
          },
          onFieldSubmitted: (value) {
            if (formKey.currentState?.validate() ?? false) {
              Navigator.pop(context, value.trim());
            }
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        ElevatedButton(
          onPressed: () {
            if (formKey.currentState?.validate() ?? false) {
              Navigator.pop(context, controller.text.trim());
            }
          },
          child: const Text('保存'),
        ),
      ],
    ),
  );
  controller.dispose();
  return name;
}

String formatDate(int timestamp, {bool includeTime = false}) {
  final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
  String two(int value) => value.toString().padLeft(2, '0');
  final datePart = '${date.year}-${two(date.month)}-${two(date.day)}';
  if (!includeTime) return datePart;
  return '$datePart ${two(date.hour)}:${two(date.minute)}';
}

extension FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
