import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:archive/archive.dart' as archive;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:simple_note/document_outline.dart';
import 'package:simple_note/export_service.dart';
import 'package:simple_note/font_scale.dart';
import 'package:simple_note/main.dart';
import 'package:simple_note/markdown_format.dart';
import 'package:simple_note/markdown_import.dart';
import 'package:simple_note/markdown_preview.dart';
import 'package:simple_note/models.dart';
import 'package:simple_note/note_format.dart';
import 'package:simple_note/note_images.dart';
import 'package:simple_note/rich_html.dart';
import 'package:simple_note/rich_text_editor.dart';
import 'package:simple_note/security.dart';
import 'package:simple_note/storage.dart';
import 'package:simple_note/theme.dart';
import 'package:simple_note/translation_checkpoint.dart';
import 'package:simple_note/translation_dialog.dart';
import 'package:simple_note/translation_proxy.dart';
import 'package:simple_note/translation_service.dart';
import 'package:simple_note/wechat_import.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  var dbCounter = 0;
  String? testDbPath;

  setUp(() {
    testDbPath =
        '${Directory.systemTemp.path}/simple_note_test_${DateTime.now().microsecondsSinceEpoch}_${dbCounter++}.sqlite';
  });

  tearDown(() {
    if (testDbPath == null) return;
    for (final suffix in ['', '-wal', '-shm']) {
      try {
        File('$testDbPath$suffix').deleteSync();
      } catch (_) {}
    }
  });

  Future<NoteStore> loadTestStore() => NoteStore.load(databasePath: testDbPath);

  TranslationTask simpleTask(
    Future<TranslationResult> Function(
      String text, {
      required String targetLanguage,
    })
        fn,
  ) {
    return (
      String text, {
      required String targetLanguage,
      int startChunk = 0,
      String initialText = '',
      String initialDetectedLanguage = '',
      void Function(
        int completed,
        int total,
        String translatedSoFar,
        String detectedLanguage,
      )?
          onChunkDone,
      bool Function()? shouldStop,
    }) =>
        fn(text, targetLanguage: targetLanguage);
  }

  test('备份数据可以完整序列化和恢复', () {
    final database = NoteDatabase.seed();
    final restored = NoteDatabase.fromJson(
      Map<String, dynamic>.from(jsonDecode(jsonEncode(database.toJson()))),
    );

    expect(restored.folders.length, database.folders.length);
    expect(restored.notes.length, database.notes.length);
    expect(restored.notes.first.title, database.notes.first.title);
    expect(restored.notes.first.content, database.notes.first.content);
    expect(restored.notes.first.folderId, database.notes.first.folderId);
  });

  test('文件夹、只读与备份导入导出工作正常', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final folder = store.addFolder('测试文件夹');
    final note = store.createNote(folderId: folder.id);
    expect(note.isReadOnly, isTrue);
    store.updateNote(note, title: '测试标题', content: '测试正文');
    store.setReadOnly(note.id, true);
    store.setLocked(note.id, true);

    final exported = store.exportJson();
    final imported = await loadTestStore();
    await imported.importJson(exported, replace: true);

    final restoredNote =
        imported.database.notes.where((item) => item.title == '测试标题').first;
    expect(restoredNote.content, '测试正文');
    expect(restoredNote.isReadOnly, isTrue);
    expect(restoredNote.isLocked, isTrue);
    expect(restoredNote.folderId, isNotNull);

    store.dispose();
    imported.dispose();
  });

  test('Markdown 解析支持 front matter、一级标题和文件名回退', () {
    final frontMatter = parseMarkdown(
      '---\ntitle: "工作周报"\ntags: [work]\n---\n\n# 正文标题\n\n- 完成 A\n',
      fileName: 'weekly.md',
    );
    expect(frontMatter.title, '工作周报');
    expect(frontMatter.content, '- 完成 A');

    final heading = parseMarkdown(
      '\uFEFF# **导入标题**\r\n\r\n第一段\r\n第二段',
      fileName: 'note.md',
    );
    expect(heading.title, '导入标题');
    expect(heading.content, '第一段\n第二段');

    final fallback = parseMarkdown(
      '## 小标题\n\n正文保持不变',
      fileName: '我的-笔记.md',
    );
    expect(fallback.title, '我的-笔记');
    expect(fallback.content, '## 小标题\n\n正文保持不变');
  });

  test('Markdown 批量导入到指定文件夹', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final folder = store.addFolder('Markdown');

    final imported = store.importMarkdown(
      const [
        MarkdownDraft(sourceName: 'a.md', title: '文档 A', content: '正文 A'),
        MarkdownDraft(sourceName: 'b.md', title: '文档 B', content: '正文 B'),
      ],
      folderId: folder.id,
    );

    expect(imported.length, 2);
    expect(imported.every((note) => note.folderId == folder.id), isTrue);
    expect(imported.every((note) => note.isReadOnly), isTrue);
    expect(store.database.notes.any((note) => note.title == '文档 A'), isTrue);
    expect(store.database.notes.any((note) => note.title == '文档 B'), isTrue);

    store.dispose();
  });

  test('文件夹 Markdown 导出生成 ZIP 并处理同名文件', () {
    final notes = [
      Note(title: '同名笔记', content: '第一篇'),
      Note(title: '同名笔记', content: '第二篇'),
      Note(title: '含/非法:字符', content: '第三篇'),
    ];

    final bytes = buildFolderMarkdownZip(notes);
    final decoded = archive.ZipDecoder().decodeBytes(bytes);
    final files = decoded.files.map((file) => file.name).toList();

    expect(files, ['同名笔记.md', '同名笔记_2.md', '含_非法_字符.md']);
    expect(
      utf8.decode(decoded.files[0].content as List<int>),
      '# 同名笔记\n\n第一篇',
    );
  });

  test('解锁密码使用加盐哈希保存并支持重新加载校验', () async {
    SharedPreferences.setMockInitialValues({});
    final service = await PasswordService.load();
    expect(service.hasPassword, isFalse);

    await service.setPassword('pass1234');
    expect(service.hasPassword, isTrue);
    expect(service.verify('pass1234'), isTrue);
    expect(service.verify('wrong'), isFalse);

    final preferences = await SharedPreferences.getInstance();
    final stored = preferences.getString(PasswordService.storageKey);
    expect(stored, isNotNull);
    expect(stored, isNot(contains('pass1234')));

    final reloaded = await PasswordService.load();
    expect(reloaded.verify('pass1234'), isTrue);
    expect(reloaded.verify('pass12345'), isFalse);
  });

  testWidgets('笔记默认只读，手动切换编辑完成后恢复只读', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    // 模拟旧版本中处于可编辑状态的笔记，打开时也应自动进入只读预览。
    store.setReadOnly(store.database.notes.first.id, false);
    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();

    expect(find.text('简记'), findsOneWidget);
    expect(find.text('欢迎使用简记'), findsOneWidget);
    expect(find.text('灵感收集'), findsOneWidget);
    expect(find.text('导入 Markdown'), findsOneWidget);

    await tester.tap(find.text('欢迎使用简记'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('编辑'), findsOneWidget);
    expect(find.textContaining('只读 · Markdown格式'), findsOneWidget);
    expect(find.byTooltip('切换 Markdown 源码'), findsNothing);
    expect(find.byTooltip('切换所见即所得'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(store.database.notes.first.isReadOnly, isTrue);

    await tester.tap(find.byTooltip('编辑'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('完成编辑'), findsOneWidget);
    expect(find.textContaining('源码编辑模式'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField).first).readOnly,
        isFalse);
    expect(store.database.notes.first.isReadOnly, isFalse);

    await tester.enterText(find.byType(TextField).first, '已手动编辑的标题');
    await tester.pumpAndSettle();
    expect(store.database.notes.first.title, '已手动编辑的标题');

    await tester.tap(find.byTooltip('完成编辑'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('编辑'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(NoteEditor),
        matching: find.text('已手动编辑的标题', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(find.byType(TextField), findsNothing);
    expect(store.database.notes.first.isReadOnly, isTrue);

    store.dispose();
  });

  testWidgets('选中文件夹后可导出该文件夹 Markdown', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();

    final exportButton = find.byKey(const Key('export-folder-markdown'));
    expect(exportButton, findsOneWidget);
    expect(tester.widget<IconButton>(exportButton).onPressed, isNull);

    await tester.tap(find.text('欢迎使用'));
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(exportButton).onPressed, isNotNull);

    store.dispose();
  });

  testWidgets('上锁笔记隐藏摘要并需要密码才能打开', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('欢迎使用简记'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('上锁'), findsNothing);
    expect(find.byTooltip('字体大小'), findsNothing);
    expect(find.byTooltip('导出 Markdown'), findsNothing);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('上锁'));
    await tester.pumpAndSettle();

    expect(find.text('设置解锁密码'), findsWidgets);
    await tester.enterText(find.byKey(const Key('new-password')), '123456');
    await tester.enterText(
      find.byKey(const Key('confirm-password')),
      '123456',
    );
    await tester.tap(find.byKey(const Key('save-password')));
    await tester.pumpAndSettle();

    expect(find.textContaining('已解锁查看'), findsOneWidget);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('取消上锁'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('返回列表'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已上锁 · 输入密码后查看'), findsOneWidget);
    expect(find.textContaining('简记是一款完全离线'), findsNothing);

    await tester.tap(find.text('欢迎使用简记'));
    await tester.pumpAndSettle();
    expect(find.text('输入解锁密码'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('unlock-password')), '0000');
    await tester.tap(find.byKey(const Key('unlock-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('密码错误，请重试'), findsOneWidget);
    expect(find.textContaining('已解锁查看'), findsNothing);

    await tester.enterText(find.byKey(const Key('unlock-password')), '123456');
    await tester.tap(find.byKey(const Key('unlock-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('已解锁查看'), findsOneWidget);

    store.dispose();
  });

  test('公众号文章解析提取标题、公众号、时间与正文', () {
    final article = parseWechatArticle(
      _sampleWechatHtml,
      url: 'https://mp.weixin.qq.com/s/AbC123',
    );

    expect(article.title, '如何高效做笔记');
    expect(article.account, '效率研究所');
    expect(article.publishTime, '2024-05-01 08:30');
    expect(article.markdown, contains('这是**第一段**内容。'));
    expect(
      article.markdown,
      contains('![示意图](https://mmbiz.qpic.cn/example.jpg)'),
    );
    expect(article.markdown, contains('## 三个原则'));
    expect(article.markdown, contains('- 先记录，再整理'));
    expect(article.markdown, contains('- 定期回顾'));
    expect(article.markdown, contains('> 好记性不如烂笔头。'));
    expect(article.markdown, contains('[资料](https://example.com/ref)'));
    expect(article.markdown, isNot(contains('被删除')));

    final content = article.toNoteContent();
    expect(content, contains('> 公众号：效率研究所'));
    expect(content, contains('> 发布时间：2024-05-01 08:30'));
    expect(content, contains('> 原文链接：https://mp.weixin.qq.com/s/AbC123'));
  });

  test('公众号嵌套样式章节、装饰图片与图片地址可正确转换', () {
    final article = parseWechatArticle(
      _sampleWechatStyledHtml,
      url: 'https://mp.weixin.qq.com/s/Styled',
    );

    expect(article.markdown, contains('## 01 · 第一章'));
    expect(article.markdown, contains('## 02 · 第二章'));
    expect(article.markdown, isNot(contains('***-')));
    expect(article.markdown, isNot(contains('## 这是加粗正文')));
    expect(article.markdown, contains('这是加粗正文，不是标题。'));
    expect(
      article.markdown,
      contains('![配图](https://mmbiz.qpic.cn/photo.png?wx_fmt=png)'),
    );
    expect(article.markdown, isNot(contains('#imgIndex')));
    expect(
      RegExp(r'^---$', multiLine: true).allMatches(article.markdown).length,
      2,
    );
  });

  test('公众号文章识别分享文案中的链接并给出错误提示', () {
    final uri = extractWechatUrl(
      '好文推荐\nhttps://mp.weixin.qq.com/s/AbC123?x=1\n复制链接',
    );
    expect(uri?.host, 'mp.weixin.qq.com');
    expect(uri.toString(), 'https://mp.weixin.qq.com/s/AbC123?x=1');

    final bare = extractWechatUrl('mp.weixin.qq.com/s/xyz');
    expect(bare?.toString(), 'https://mp.weixin.qq.com/s/xyz');
    expect(extractWechatUrl('https://example.com/a'), isNull);

    expect(
      () => parseWechatArticle(
        '<html><body>该内容已被发布者删除</body></html>',
        url: 'https://mp.weixin.qq.com/s/deleted',
      ),
      throwsA(
        isA<WechatImportException>().having(
          (error) => error.message,
          'message',
          contains('已被删除'),
        ),
      ),
    );
  });

  testWidgets('公众号导入对话框校验链接格式', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('导入公众号文章'));
    await tester.pumpAndSettle();
    expect(find.text('文章链接'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('wechat-link-input')),
      'https://example.com/a',
    );
    await tester.tap(find.byKey(const Key('wechat-import-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('未识别到公众号文章链接'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    store.dispose();
  });

  test('谷歌翻译支持分块请求并解析译文', () async {
    final requests = <Uri>[];
    final progress = <String>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      final q = request.url.queryParameters['q'] ?? '';
      return http.Response(
        jsonEncode([
          [
            ['译:$q', q]
          ],
          null,
          'en'
        ]),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

    final result = await translateWithGoogle(
      '第一段\n第二段\n第三段',
      targetLanguage: 'zh-CN',
      client: client,
      maxCharsPerRequest: 3,
      onProgress: (current, total) => progress.add('$current/$total'),
    );

    expect(requests.length, 3);
    expect(progress, ['1/3', '2/3', '3/3']);
    expect(requests.first.host, 'translate.googleapis.com');
    expect(requests.first.queryParameters['client'], 'gtx');
    expect(requests.first.queryParameters['sl'], 'auto');
    expect(requests.first.queryParameters['tl'], 'zh-CN');
    expect(result.detectedLanguage, 'en');
    expect(result.text, '译:第一段\n译:第二段\n译:第三段');
    expect(suggestTargetLanguage('你好，世界'), 'en');
    expect(suggestTargetLanguage('Hello world'), 'zh-CN');
    expect(translationLanguageLabel('en'), '英语');
  });

  test('谷歌翻译异常时返回可读错误', () async {
    final client = MockClient((request) async => http.Response('error', 500));
    await expectLater(
      translateWithGoogle('hello', targetLanguage: 'zh-CN', client: client),
      throwsA(
        isA<TranslationException>().having(
          (error) => error.message,
          'message',
          contains('HTTP 500'),
        ),
      ),
    );
  });

  testWidgets('翻译对话框展示译文并支持另存为新笔记', (tester) async {
    TranslationOutcome? outcome;
    Future<TranslationResult> fakeTranslator(
      String text, {
      required String targetLanguage,
    }) async {
      return const TranslationResult(text: '你好世界', detectedLanguage: 'en');
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                outcome = await showDialog<TranslationOutcome>(
                  context: context,
                  builder: (context) => TranslationDialog(
                    sourceText: 'Hello world',
                    canReplace: true,
                    translator: simpleTask(fakeTranslator),
                  ),
                );
              },
              child: const Text('打开翻译'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开翻译'));
    await tester.pumpAndSettle();

    expect(find.text('翻译笔记'), findsOneWidget);
    expect(find.text('简体中文'), findsWidgets);

    await tester.tap(find.byKey(const Key('translation-run')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('translation-result')), findsOneWidget);
    expect(find.text('你好世界'), findsOneWidget);
    expect(find.textContaining('英语'), findsOneWidget);
    expect(find.byKey(const Key('translation-replace')), findsOneWidget);

    await tester.tap(find.byKey(const Key('translation-save-new')));
    await tester.pumpAndSettle();
    expect(outcome?.text, '你好世界');
    expect(outcome?.replaceOriginal, isFalse);
  });

  testWidgets('只读笔记的翻译结果只能另存为新笔记', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TranslationDialog(
            sourceText: 'Hello',
            canReplace: false,
            translator: simpleTask(
              (String text, {required String targetLanguage}) async {
                return const TranslationResult(
                  text: '你好',
                  detectedLanguage: 'en',
                );
              },
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('translation-run')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('translation-replace')), findsNothing);
    expect(find.byKey(const Key('translation-save-new')), findsOneWidget);
    expect(find.textContaining('只读'), findsOneWidget);
  });

  testWidgets('翻译过程中可以取消并关闭对话框', (tester) async {
    final completer = Completer<TranslationResult>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => TranslationDialog(
                  sourceText: 'Hello world',
                  canReplace: true,
                  translator: simpleTask(
                    (String text, {required String targetLanguage}) =>
                        completer.future,
                  ),
                ),
              ),
              child: const Text('打开翻译'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开翻译'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('translation-run')));
    await tester.pump();
    expect(find.byKey(const Key('translation-progress')), findsOneWidget);
    expect(find.text('取消翻译'), findsOneWidget);

    await tester.tap(find.byKey(const Key('translation-cancel')));
    await tester.pumpAndSettle();
    expect(find.text('翻译笔记'), findsNothing);

    if (!completer.isCompleted) {
      completer.complete(
          const TranslationResult(text: '你好', detectedLanguage: 'en'));
    }
  });

  test('谷歌翻译支持暂停并从断点继续', () async {
    final requests = <String>[];
    final client = MockClient((request) async {
      final q = request.url.queryParameters['q'] ?? '';
      requests.add(q);
      return http.Response(
        jsonEncode([
          [
            ['译:$q', q]
          ],
          null,
          'en'
        ]),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

    var shouldStop = false;
    TranslationPausedException? pausedError;
    try {
      await translateWithGoogle(
        '第一段\n第二段\n第三段',
        targetLanguage: 'zh-CN',
        client: client,
        maxCharsPerRequest: 3,
        shouldStop: () => shouldStop,
        onChunkDone: (completed, total, translatedSoFar, detected) {
          if (completed == 2) shouldStop = true;
        },
      );
      fail('应当抛出暂停异常');
    } on TranslationPausedException catch (error) {
      pausedError = error;
    }

    expect(pausedError, isNotNull);
    expect(pausedError.completedChunks, 2);
    expect(pausedError.totalChunks, 3);
    expect(pausedError.translatedText, '译:第一段\n译:第二段');
    expect(requests, ['第一段', '第二段']);

    final resumed = await translateWithGoogle(
      '第一段\n第二段\n第三段',
      targetLanguage: 'zh-CN',
      client: client,
      maxCharsPerRequest: 3,
      startChunk: pausedError.completedChunks,
      initialText: pausedError.translatedText,
      initialDetectedLanguage: pausedError.detectedLanguage,
    );
    expect(requests, ['第一段', '第二段', '第三段']);
    expect(resumed.text, '译:第一段\n译:第二段\n译:第三段');
    expect(resumed.completedChunks, 3);
    expect(resumed.totalChunks, 3);
  });

  test('翻译断点在原文变化后自动失效', () async {
    SharedPreferences.setMockInitialValues({});
    final hash = translationSourceHash('第一段\n第二段');
    await TranslationCheckpointStore.save(
      TranslationCheckpoint(
        noteId: 'note-check',
        sourceHash: hash,
        targetLanguage: 'en',
        completedChunks: 1,
        totalChunks: 3,
        translatedText: 'Part one',
        detectedLanguage: 'zh-CN',
        updatedAt: 1,
      ),
    );
    final restored = await TranslationCheckpointStore.load(
      'note-check',
      sourceHash: hash,
      targetLanguage: 'en',
    );
    expect(restored?.translatedText, 'Part one');
    expect(restored?.completedChunks, 1);

    final expired = await TranslationCheckpointStore.load(
      'note-check',
      sourceHash: translationSourceHash('已修改的正文'),
    );
    expect(expired, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.containsKey(TranslationCheckpointStore.keyFor('note-check')),
      isFalse,
    );
  });

  testWidgets('翻译暂停后显示已译内容，下次打开可从断点继续', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    const source = '第一段\n第二段\n第三段';

    Future<TranslationResult> chunkTranslator(
      String text, {
      required String targetLanguage,
      int startChunk = 0,
      String initialText = '',
      String initialDetectedLanguage = '',
      void Function(
        int completed,
        int total,
        String translatedSoFar,
        String detectedLanguage,
      )?
          onChunkDone,
      bool Function()? shouldStop,
    }) async {
      const pieces = ['译:第一段', '译:第二段', '译:第三段'];
      const total = 3;
      final buffer = StringBuffer(initialText);
      var completed = startChunk;
      for (var i = startChunk; i < total; i++) {
        if (shouldStop?.call() == true) {
          throw TranslationPausedException(
            translatedText: buffer.toString(),
            detectedLanguage: 'en',
            completedChunks: completed,
            totalChunks: total,
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
        if (shouldStop?.call() == true) {
          throw TranslationPausedException(
            translatedText: buffer.toString(),
            detectedLanguage: 'en',
            completedChunks: completed,
            totalChunks: total,
          );
        }
        if (i > 0) buffer.write('\n');
        buffer.write(pieces[i]);
        completed = i + 1;
        onChunkDone?.call(completed, total, buffer.toString(), 'en');
      }
      return TranslationResult(
        text: buffer.toString(),
        detectedLanguage: 'en',
        completedChunks: completed,
        totalChunks: total,
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<TranslationOutcome>(
                context: context,
                builder: (context) => TranslationDialog(
                  sourceText: source,
                  canReplace: true,
                  noteId: 'note-pause',
                  translator: chunkTranslator,
                ),
              ),
              child: const Text('打开翻译'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开翻译'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('translation-run')));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byKey(const Key('translation-result')), findsOneWidget);
    expect(find.textContaining('译:第一段'), findsWidgets);

    await tester.tap(find.byKey(const Key('translation-pause')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('translation-checkpoint')), findsOneWidget);
    expect(find.text('继续翻译'), findsOneWidget);
    expect(find.textContaining('译:第一段'), findsWidgets);
    expect(find.textContaining('译:第二段'), findsNothing);
    expect(
      prefs.containsKey(TranslationCheckpointStore.keyFor('note-pause')),
      isTrue,
    );

    await tester.tap(find.byKey(const Key('translation-cancel')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开翻译'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('translation-checkpoint')), findsOneWidget);
    expect(find.text('继续翻译'), findsOneWidget);
    expect(find.textContaining('译:第一段'), findsWidgets);

    await tester.tap(find.byKey(const Key('translation-run')));
    await tester.pumpAndSettle();
    expect(find.textContaining('译:第二段'), findsWidgets);
    expect(find.textContaining('译:第三段'), findsWidgets);
    expect(find.text('译文'), findsOneWidget);
    expect(
      prefs.containsKey(TranslationCheckpointStore.keyFor('note-pause')),
      isFalse,
    );
  });

  test('夜间模式偏好可以保存与恢复', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await AppTheme.loadMode(), AppThemeMode.system);

    await AppTheme.saveMode(AppThemeMode.dark);
    expect(await AppTheme.loadMode(), AppThemeMode.dark);
    expect(AppTheme.materialThemeMode(AppThemeMode.dark), ThemeMode.dark);

    await AppTheme.saveMode(AppThemeMode.black);
    expect(await AppTheme.loadMode(), AppThemeMode.black);
    expect(AppTheme.materialThemeMode(AppThemeMode.black), ThemeMode.dark);
    expect(
      AppTheme.effectiveBrightness(AppThemeMode.black, Brightness.light),
      Brightness.dark,
    );

    await AppTheme.saveMode(AppThemeMode.light);
    expect(await AppTheme.loadMode(), AppThemeMode.light);

    await AppTheme.saveMode(AppThemeMode.system);
    expect(await AppTheme.loadMode(), AppThemeMode.system);
    expect(
      AppTheme.effectiveBrightness(AppThemeMode.system, Brightness.dark),
      Brightness.dark,
    );
  });

  testWidgets('应用支持切换深色模式并持久化偏好', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('夜间模式'), findsOneWidget);
    await tester.tap(find.byTooltip('夜间模式'));
    await tester.pumpAndSettle();
    expect(find.text('跟随系统'), findsOneWidget);
    expect(find.text('深色模式'), findsOneWidget);
    expect(find.text('黑暗模式'), findsOneWidget);

    await tester.tap(find.text('深色模式'));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(Scaffold))).brightness,
      Brightness.dark,
    );
    expect(await AppTheme.loadMode(), AppThemeMode.dark);

    await tester.tap(find.byTooltip('夜间模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('黑暗模式'));
    await tester.pumpAndSettle();
    expect(await AppTheme.loadMode(), AppThemeMode.black);
    expect(
      Theme.of(tester.element(find.byType(Scaffold))).brightness,
      Brightness.dark,
    );
    expect(
      AppPalette.of(tester.element(find.byType(Scaffold))).scaffold,
      Colors.black,
    );

    await tester.tap(find.byTooltip('夜间模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('浅色模式'));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(Scaffold))).brightness,
      Brightness.light,
    );
    expect(await AppTheme.loadMode(), AppThemeMode.light);

    store.dispose();
  });

  test('文档目录能按 Markdown 标题生成准确偏移并忽略代码块', () {
    const text =
        '# 第一章\n\n正文\n\n## 1.1 小节\n\n```md\n# 不是标题\n```\n\n### 1.1.1 细节\n';
    final headings = extractDocumentHeadings(text);

    expect(headings.length, 3);
    expect(headings[0].title, '第一章');
    expect(headings[0].level, 1);
    expect(headings[0].offset, 0);
    expect(text.substring(headings[1].offset), startsWith('## 1.1 小节'));
    expect(text.substring(headings[2].offset), startsWith('### 1.1.1 细节'));
    expect(extractDocumentHeadings('没有标题的正文'), isEmpty);
  });

  testWidgets('点击文档目录中的标题可跳转到对应正文位置', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    final filler = List.filled(45, '这里是用于测试滚动定位的正文段落。').join('\n\n');
    final note = store.createNote();
    store.updateNote(
      note,
      title: '目录测试',
      content: '# 第一部分\n\n$filler\n\n## 第二部分\n\n$filler\n\n### 第三部分\n\n$filler',
    );
    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('目录测试'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('文档目录'), findsOneWidget);

    await tester.tap(find.byTooltip('文档目录'));
    await tester.pumpAndSettle();
    expect(find.text('文档目录（3）'), findsOneWidget);
    expect(find.byTooltip('跳转到 第一部分'), findsOneWidget);
    expect(find.byTooltip('跳转到 第二部分'), findsOneWidget);
    expect(find.byTooltip('跳转到 第三部分'), findsOneWidget);

    final scrollFinder = find.descendant(
      of: find.byType(NoteEditor),
      matching: find.byType(SingleChildScrollView),
    );
    final before =
        tester.widget<SingleChildScrollView>(scrollFinder).controller!.offset;
    await tester.tap(find.byTooltip('跳转到 第二部分'));
    await tester.pumpAndSettle();
    final after =
        tester.widget<SingleChildScrollView>(scrollFinder).controller!.offset;

    expect(after, greaterThan(before));

    store.dispose();
  });

  test('Markdown 快捷键格式化支持包裹、切换与行级标记', () {
    final controller = TextEditingController(text: '标题\n内容');

    controller.selection = const TextSelection(baseOffset: 3, extentOffset: 5);
    applyMarkdownFormat(controller, MarkdownFormat.bold);
    expect(controller.text, '标题\n**内容**');

    controller.selection = const TextSelection(baseOffset: 5, extentOffset: 7);
    applyMarkdownFormat(controller, MarkdownFormat.bold);
    expect(controller.text, '标题\n内容');

    controller.selection = const TextSelection.collapsed(offset: 0);
    applyMarkdownFormat(controller, MarkdownFormat.heading2);
    expect(controller.text, '## 标题\n内容');

    controller.selection = const TextSelection.collapsed(offset: 6);
    applyMarkdownFormat(controller, MarkdownFormat.bulletList);
    expect(controller.text, '## 标题\n- 内容');

    controller.dispose();
  });

  testWidgets('所见即所得实时渲染 Markdown，并支持格式化快捷键', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    final note = store.createNote();
    store.updateNote(
      note,
      title: '排版预览',
      content: '# 大标题\n\n**加粗文字** 与 *斜体文字*\n\n- 列表项',
    );
    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('排版预览'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('切换 Markdown 源码'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('大标题', findRichText: true), findsOneWidget);
    expect(find.textContaining('加粗文字', findRichText: true), findsWidgets);

    await tester.tap(find.byTooltip('编辑'));
    await tester.pumpAndSettle();
    expect(find.byTooltip(shortcutLabel('粗体 Ctrl+B')), findsOneWidget);

    final contentField = find.byType(TextField).last;
    final editor = tester.widget<TextField>(contentField);
    FocusScope.of(tester.element(contentField)).requestFocus(editor.focusNode);
    await tester.pumpAndSettle();
    editor.controller!.selection = const TextSelection.collapsed(offset: 3);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pumpAndSettle();

    expect(editor.controller!.text, contains('**'));
    expect(find.byTooltip(shortcutLabel('粗体 Ctrl+B')), findsOneWidget);

    store.dispose();
  });

  test('字号倍率保存在本机并按步进归一化', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await FontScalePreference.load(), defaultFontScale);

    await FontScalePreference.save(2.4);
    expect(await FontScalePreference.load(), maxFontScale);

    await FontScalePreference.save(1.26);
    expect(await FontScalePreference.load(), 1.25);

    await FontScalePreference.save(0.3);
    expect(await FontScalePreference.load(), minFontScale);
  });

  testWidgets('可以调节正文字号并同时作用于预览与编辑', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    final note = store.createNote();
    store.updateNote(note, title: '字号测试', content: '# 大标题\n\n正文内容');
    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('字号测试'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('字体大小'), findsNothing);
    final previewTitle = find.descendant(
      of: find.byType(NoteEditor),
      matching: find.text('字号测试'),
    );
    expect(
        tester.widget<Text>(previewTitle).style?.fontSize, closeTo(28, 0.001));

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('字体大小'), findsOneWidget);
    await tester.tap(find.text('字体大小'));
    await tester.pumpAndSettle();
    expect(find.text('当前字号：100%'), findsOneWidget);

    final presetChip = find.widgetWithText(ChoiceChip, '大 115%');
    await tester.ensureVisible(presetChip);
    await tester.pumpAndSettle();
    await tester.tap(presetChip);
    await tester.pumpAndSettle();
    expect(find.text('当前字号：115%'), findsOneWidget);

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    expect(await FontScalePreference.load(), 1.15);
    expect(
      tester
          .widget<Text>(
            find.descendant(
              of: find.byType(NoteEditor),
              matching: find.text('字号测试'),
            ),
          )
          .style
          ?.fontSize,
      closeTo(28 * 1.15, 0.001),
    );

    await tester.tap(find.byTooltip('编辑'));
    await tester.pumpAndSettle();
    final contentField = find.byType(TextField).last;
    expect(tester.widget<TextField>(contentField).style?.fontSize,
        closeTo(16 * 1.15, 0.001));

    store.dispose();
  });

  test('预览分段按标题切分，超长内容在代码块外拆分', () {
    final paragraph = List.filled(30, '这是一个用于测试分段的段落。').join('\n\n');
    final text = '# 第一章\n\n$paragraph\n\n## 第二章\n\n短内容\n';
    final headings = extractDocumentHeadings(text);
    final sections = splitPreviewSections(text, headings, softLimit: 120);

    expect(sections.length, greaterThan(2));
    expect(sections.first.headingIndex, 0);
    expect(sections.map((section) => section.text).join(), text);
    expect(sections.where((section) => section.headingIndex == 1).length, 1);

    final codeText = '```\n${List.filled(20, '代码行\n\n').join()}```\n';
    final codeSections = splitPreviewSections(
      codeText,
      const <DocumentHeading>[],
      softLimit: 50,
    );
    expect(codeSections.length, 1);
    expect(codeSections.single.text, codeText);
  });

  testWidgets('长文档预览分段渲染并可从目录跳转到未加载标题', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    final buffer = StringBuffer();
    for (var i = 1; i <= 6; i++) {
      buffer.write('# 第$i章\n\n这是第$i章的一小段正文，用于验证分段渲染。\n\n');
    }
    final note = store.createNote();
    store.updateNote(note, title: '长文档', content: buffer.toString());
    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('长文档'));
    await tester.pumpAndSettle();

    expect(find.text('第1章', findRichText: true), findsOneWidget);
    expect(find.text('第6章', findRichText: true), findsNothing);
    expect(find.textContaining('继续加载剩余内容（已显示 5 / 6 段）'), findsOneWidget);

    await tester.tap(find.byTooltip('文档目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('跳转到 第6章'));
    await tester.pumpAndSettle();

    expect(find.text('第6章', findRichText: true), findsOneWidget);
    expect(find.textContaining('继续加载剩余内容'), findsNothing);

    store.dispose();
  });

  testWidgets('手机窄屏打开笔记时只有一个更多菜单', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.binding.window.physicalSizeTestValue = const Size(420, 900);
    tester.binding.window.devicePixelRatioTestValue = 1.0;
    addTearDown(tester.binding.window.clearPhysicalSizeTestValue);
    addTearDown(tester.binding.window.clearDevicePixelRatioTestValue);

    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    final note = store.createNote();
    store.updateNote(note, title: '窄屏测试', content: '# 正文标题\n\n内容');

    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('更多操作'), findsOneWidget);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('导入 Markdown'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    await tester.tap(find.text('窄屏测试'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('更多操作'), findsOneWidget);
    expect(find.byIcon(Icons.more_vert), findsOneWidget);
    expect(find.byKey(const Key('theme-mode-toggle')), findsNothing);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('上锁'), findsOneWidget);
    expect(find.text('字体大小'), findsOneWidget);
    expect(find.text('导出 Markdown'), findsOneWidget);
    expect(find.text('翻译'), findsOneWidget);
    expect(find.text('删除笔记'), findsOneWidget);
    expect(find.text('导入 Markdown'), findsNothing);
    expect(find.text('导入公众号文章'), findsNothing);
    expect(find.text('导入备份'), findsNothing);
    expect(find.text('导出备份'), findsNothing);
    expect(find.text('导出当前文件夹 Markdown'), findsNothing);
    expect(find.text('夜间模式'), findsOneWidget);
    expect(find.text('解锁密码'), findsOneWidget);

    await tester.tap(find.text('导出 Markdown'));
    await tester.pumpAndSettle();
    expect(find.text('选择导出格式'), findsOneWidget);
    for (final format in NoteExportFormat.values) {
      expect(find.text(format.label), findsOneWidget);
    }
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    store.dispose();
  });

  test('插入图片在光标处生成 Markdown，引用解析只识别本地图片', () {
    final controller = TextEditingController(text: '第一段\n第二段');
    controller.selection = const TextSelection.collapsed(offset: 4);
    final snippet = insertNoteImages(
      controller,
      ['images/a.png', 'images/b.jpg'],
    );
    expect(snippet, '![图片](images/a.png)\n![图片](images/b.jpg)');
    expect(
      controller.text,
      '第一段\n![图片](images/a.png)\n![图片](images/b.jpg)\n第二段',
    );
    expect(controller.selection.baseOffset,
        '第一段\n![图片](images/a.png)\n![图片](images/b.jpg)\n'.length);

    final markdown = [
      '![网络](https://example.com/a.png)',
      '![本地](images/a.png)',
      '![重复](images/a.png)',
      '![绝对](/tmp/b.png)',
      '![文件](file:///tmp/c.png)',
      '![数据](data:image/png;base64,AAAA)',
      '![中文](images/%E5%9B%BE%E7%89%87.png)',
    ].join('\n');
    expect(
      NoteImageStore.referencedImages(markdown),
      ['images/a.png', 'images/图片.png'],
    );
    expect(
      NoteImageStore.resolveImagePath('images/a.png', directory: '/tmp/img'),
      '/tmp/img/a.png',
    );
    expect(
      NoteImageStore.resolveImagePath('images/%E5%9B%BE.png',
          directory: '/tmp/img'),
      '/tmp/img/图.png',
    );
    expect(
      NoteImageStore.resolveImagePath('https://example.com/a.png'),
      isNull,
    );
    controller.dispose();
  });

  test('图片保存到图片目录、可恢复并清理未引用的生成图片', () async {
    final directory = Directory.systemTemp.createTempSync('simple_note_img_');
    addTearDown(() {
      NoteImageStore.configureForTesting(null);
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    NoteImageStore.configureForTesting(directory.path);

    final ref = await NoteImageStore.saveImageBytes(
      [1, 2, 3, 4],
      originalName: '照片 1.PNG',
    );
    expect(ref, startsWith('images/img_'));
    expect(ref, endsWith('.png'));
    final name = NoteImageStore.referencedImageNames('![x]($ref)').single;
    final path = NoteImageStore.resolveImagePath(ref);
    expect(path, isNotNull);
    expect(File(path!).readAsBytesSync(), [1, 2, 3, 4]);

    expect(
      await NoteImageStore.restoreImages({
        'restored_1.png': [9, 8],
      }),
      1,
    );
    final restored = File('${directory.path}/restored_1.png');
    expect(restored.existsSync(), isTrue);

    final removed = await NoteImageStore.pruneUnusedImages(['正文没有引用图片']);
    expect(removed, 1);
    expect(File(path).existsSync(), isFalse);
    expect(restored.existsSync(), isTrue);
    expect(name, isNotEmpty);
  });

  test('导出文件夹与单篇笔记时可连同本地图片打包 ZIP', () {
    final directory =
        Directory.systemTemp.createTempSync('simple_note_export_');
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    File('${directory.path}/img_1.png').writeAsBytesSync([1, 2, 3]);
    final note = Note(
      title: '带图笔记',
      content: '文字\n\n![图片](images/img_1.png)\n\n'
          '![外链](https://example.com/x.png)',
    );

    final folderZip = archive.ZipDecoder().decodeBytes(
      buildFolderMarkdownZip([note], imageDirectory: directory.path),
    );
    expect(
      folderZip.files.map((file) => file.name).toSet(),
      {'带图笔记.md', 'images/img_1.png'},
    );

    final noteZip = archive.ZipDecoder().decodeBytes(
      buildNoteMarkdownZip(note, imageDirectory: directory.path),
    );
    expect(
      noteZip.files.map((file) => file.name).toSet(),
      {'带图笔记.md', 'images/img_1.png'},
    );
  });

  test('备份 ZIP 包含引用图片，并兼容旧版 JSON 导入', () {
    final directory =
        Directory.systemTemp.createTempSync('simple_note_backup_');
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    File('${directory.path}/img_1.png').writeAsBytesSync([7, 8, 9]);

    final bytes = buildBackupZip(
      '{"version":1}',
      markdownContents: const ['![x](images/img_1.png)'],
      imageDirectory: directory.path,
    );
    expect(isZipBytes(bytes), isTrue);
    final source = decodeBackupSource(bytes);
    expect(source.json, '{"version":1}');
    expect(source.images['img_1.png'], [7, 8, 9]);

    final legacy = decodeBackupSource(utf8.encode('{"version":1}'));
    expect(legacy.json, '{"version":1}');
    expect(legacy.hasImages, isFalse);
  });

  testWidgets('Markdown 模式不可插入图片，富文本模式可插入并预览本地图片', (tester) async {
    final directory =
        Directory.systemTemp.createTempSync('simple_note_widget_img_');
    addTearDown(() {
      NoteImageStore.configureForTesting(null);
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    NoteImageStore.configureForTesting(directory.path);
    File('${directory.path}/img_test.png').writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
        'AAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
      ),
    );

    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    final note = store.createNote();
    store.updateNote(
      note,
      title: '图片笔记',
      content: '正文\n\n![图片](images/img_test.png)\n\n![缺失](images/none.png)',
    );
    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('图片笔记'));
    await tester.pumpAndSettle();

    expect(find.byType(Image), findsOneWidget);
    expect(find.textContaining('图片不存在：缺失'), findsOneWidget);

    await tester.tap(find.byTooltip('编辑'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('insert-image-button')), findsNothing);
    expect(find.byTooltip('插入图片'), findsNothing);
    expect(find.textContaining('不支持插入图片'), findsOneWidget);

    // 格式在新建时选定，笔记页不再提供切换入口。
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('切换为富文本格式'), findsNothing);
    expect(find.text('切换为 Markdown 格式'), findsNothing);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();

    store.dispose();
  });

  testWidgets('顶部多标签可切换不同笔记并逐个关闭', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final passwordService = await PasswordService.load();
    final first = store.createNote();
    store.updateNote(
      first,
      title: '标签一',
      content: '# 内容一\n\n这是第一篇笔记',
    );
    final second = store.createNote();
    store.updateNote(
      second,
      title: '标签二',
      content: '# 内容二\n\n这是第二篇笔记',
    );

    await tester.pumpWidget(
      SimpleNoteApp(store: store, passwordService: passwordService),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('标签一'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('note-tab-bar')), findsOneWidget);
    expect(find.byKey(Key('note-tab-${first.id}')), findsOneWidget);
    expect(
      find.textContaining('这是第一篇笔记', findRichText: true),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('返回列表'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('note-tab-bar')), findsNothing);

    await tester.tap(find.text('标签二'));
    await tester.pumpAndSettle();
    expect(find.byKey(Key('note-tab-${first.id}')), findsOneWidget);
    expect(find.byKey(Key('note-tab-${second.id}')), findsOneWidget);
    expect(
      find.textContaining('这是第二篇笔记', findRichText: true),
      findsOneWidget,
    );

    await tester.tap(find.byKey(Key('note-tab-${first.id}')));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('这是第一篇笔记', findRichText: true),
      findsOneWidget,
    );

    await tester.tap(find.byKey(Key('close-tab-${second.id}')));
    await tester.pumpAndSettle();
    expect(find.byKey(Key('note-tab-${second.id}')), findsNothing);
    expect(find.byKey(Key('note-tab-${first.id}')), findsOneWidget);

    await tester.tap(find.byKey(Key('close-tab-${first.id}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('note-tab-bar')), findsNothing);
    expect(find.text('标签一'), findsOneWidget);

    store.dispose();
  });

  test('旧版 SharedPreferences 数据自动迁移到 SQLite 且不会重复覆盖', () async {
    final legacy = NoteDatabase(
      folders: [NoteFolder(id: 'legacy-folder', name: '旧文件夹')],
      notes: [
        Note(
          id: 'legacy-note',
          title: '旧笔记',
          content: '旧正文内容',
          folderId: 'legacy-folder',
          isReadOnly: false,
          isLocked: true,
        ),
      ],
    );
    SharedPreferences.setMockInitialValues({
      NoteStore.storageKey: jsonEncode(legacy.toJson()),
    });
    final store = await loadTestStore();
    expect(store.folders.map((folder) => folder.name), contains('旧文件夹'));
    final migrated = store.noteById('legacy-note');
    expect(migrated, isNotNull);
    expect(migrated!.title, '旧笔记');
    expect(migrated.content, '旧正文内容');
    expect(migrated.isReadOnly, isFalse);
    expect(migrated.isLocked, isTrue);
    expect(store.searchNoteIds('旧笔记'), contains('legacy-note'));

    store.updateNote(migrated, title: '修改后的旧笔记', content: '新正文内容');
    store.dispose();

    final reopened = await loadTestStore();
    expect(reopened.noteById('legacy-note')?.title, '修改后的旧笔记');
    expect(reopened.noteById('legacy-note')?.content, '新正文内容');
    expect(reopened.exportJson(), contains('新正文内容'));
    reopened.dispose();
  });

  test('SQLite 搜索正确处理通配符与锁定笔记正文', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final note = store.createNote();
    store.updateNote(note, title: '标题 100% 特殊', content: '包含 % 与 _ 通配符');
    final locked = store.createNote();
    store.updateNote(locked, title: '锁定的标题', content: '机密正文内容');
    store.setLocked(locked.id, true);

    expect(store.searchNoteIds('100%'), contains(note.id));
    expect(store.searchNoteIds('通配符'), contains(note.id));
    expect(store.searchNoteIds('机密正文内容'), isNot(contains(locked.id)));
    expect(store.searchNoteIds('锁定的标题'), contains(locked.id));

    store.dispose();
  });

  test('SQLite 支持数千篇笔记的批量导入、搜索与增量更新', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await loadTestStore();
    final drafts = List.generate(
      3000,
      (index) => MarkdownDraft(
        sourceName: 'batch_$index.md',
        title: '批量笔记 $index',
        content: '# 批量笔记 $index\n\n这是第 $index 篇笔记的正文内容。',
      ),
    );
    final importWatch = Stopwatch()..start();
    store.importMarkdown(drafts);
    final importMs = importWatch.elapsedMilliseconds;

    expect(store.noteMetas().length, greaterThanOrEqualTo(3000));
    expect(store.noteMetas().first.preview.length,
        lessThanOrEqualTo(NoteStore.previewChars));

    final searchWatch = Stopwatch()..start();
    final hits = store.searchNoteIds('第 2999 篇笔记');
    final searchMs = searchWatch.elapsedMilliseconds;
    expect(hits.length, 1);
    final hitNote = store.noteById(hits.first);
    expect(hitNote?.title, '批量笔记 2999');

    expect(importMs, lessThan(30000));
    expect(searchMs, lessThan(5000));
    store.dispose();
  });

  group('翻译超时与代理设置', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('代理地址规范化并持久化偏好', () async {
      expect(normalizeProxyAddress('127.0.0.1:7890'), '127.0.0.1:7890');
      expect(normalizeProxyAddress('http://127.0.0.1:7890'), '127.0.0.1:7890');
      expect(normalizeProxyAddress('  https://proxy.example.com:8080  '),
          'proxy.example.com:8080');
      expect(normalizeProxyAddress(''), isNull);
      expect(normalizeProxyAddress('http://'), isNull);
      expect(normalizeProxyAddress('not-a-proxy'), 'not-a-proxy:80');

      expect(await loadTranslationProxy(), '');
      await saveTranslationProxy('http://127.0.0.1:7890');
      expect(await loadTranslationProxy(), '127.0.0.1:7890');
      await saveTranslationProxy('');
      expect(await loadTranslationProxy(), '');
    });

    test('翻译请求超时后自动重试并成功', () async {
      var attempts = 0;
      final client = MockClient((request) async {
        attempts++;
        if (attempts == 1) throw TimeoutException('request timed out');
        return http.Response(
          jsonEncode([
            [
              ['你好', 'hello']
            ],
            null,
            'en'
          ]),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final result = await translateWithGoogle(
        'hello',
        targetLanguage: 'zh-CN',
        client: client,
        retryDelay: const Duration(milliseconds: 1),
      );
      expect(attempts, 2);
      expect(result.text, '你好');
    });

    test('谷歌翻译 302 风控跳转给出明确提示', () async {
      final client = MockClient((request) async => http.Response(
            '<HTML><TITLE>302 Moved</TITLE></HTML>',
            302,
            headers: {
              'location':
                  'https://www.google.com/sorry/index?continue=translate',
            },
          ));
      await expectLater(
        translateWithGoogle(
          'hello',
          targetLanguage: 'zh-CN',
          client: client,
          maxRetries: 0,
        ),
        throwsA(
          isA<TranslationException>().having(
            (error) => error.message,
            'message',
            contains('访问验证'),
          ),
        ),
      );
    });
  });

  group('Markdown 与富文本双模式', () {
    test('笔记格式在备份与 SQLite 中持久化且兼容旧数据', () async {
      SharedPreferences.setMockInitialValues({});
      expect(NoteFormatX.fromStorage(null), NoteFormat.markdown);
      expect(NoteFormatX.fromStorage('rich'), NoteFormat.rich);
      expect(NoteFormat.markdown.supportsImages, isFalse);
      expect(NoteFormat.rich.supportsImages, isTrue);

      final rich = Note(title: '富文本', content: '正文', format: NoteFormat.rich);
      final restored = Note.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(rich.toJson()))),
      );
      expect(restored.format, NoteFormat.rich);

      final legacyJson = Map<String, dynamic>.from(rich.toJson())
        ..remove('format');
      expect(Note.fromJson(legacyJson).format, NoteFormat.markdown);

      final store = await loadTestStore();
      addTearDown(store.dispose);
      final note = store.createNote(format: NoteFormat.rich);
      expect(store.noteById(note.id)?.format, NoteFormat.rich);
      expect(
        store.noteMetas().firstWhere((item) => item.id == note.id).format,
        NoteFormat.rich,
      );

      final importedDb = NoteDatabase.fromJson(
        Map<String, dynamic>.from(jsonDecode(store.exportJson())),
      );
      expect(
        importedDb.notes.firstWhere((item) => item.id == note.id).format,
        NoteFormat.rich,
      );

      store.setFormat(note.id, NoteFormat.markdown);
      final reopened = await loadTestStore();
      addTearDown(reopened.dispose);
      expect(reopened.noteById(note.id)?.format, NoteFormat.markdown);
    });

    test('旧版 SQLite 数据库自动补齐 format 列', () async {
      SharedPreferences.setMockInitialValues({});
      final legacyPath =
          '${Directory.systemTemp.path}/simple_note_legacy_format_${dbCounter++}.sqlite';
      addTearDown(() {
        for (final suffix in ['', '-wal', '-shm']) {
          try {
            File('$legacyPath$suffix').deleteSync();
          } catch (_) {}
        }
      });
      final db = sqlite3.open(legacyPath);
      db.execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
      db.execute(
          'CREATE TABLE folders (id TEXT PRIMARY KEY, name TEXT NOT NULL, created_at INTEGER NOT NULL)');
      db.execute('''
        CREATE TABLE notes (
          id TEXT PRIMARY KEY, title TEXT NOT NULL, content TEXT NOT NULL,
          folder_id TEXT, is_read_only INTEGER NOT NULL DEFAULT 1,
          is_locked INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
        )
      ''');
      db.execute('INSERT INTO meta(key, value) VALUES (?, ?)', [
        'legacy_migrated',
        '1',
      ]);
      db.execute(
        '''
        INSERT INTO notes(id, title, content, folder_id, is_read_only, is_locked, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ''',
        ['old-1', '旧笔记', '内容', null, 1, 0, 100, 100],
      );
      db.dispose();

      final store = await NoteStore.load(databasePath: legacyPath);
      addTearDown(store.dispose);
      expect(store.noteById('old-1')?.format, NoteFormat.markdown);
      store.setFormat('old-1', NoteFormat.rich);
      expect(store.noteById('old-1')?.format, NoteFormat.rich);
    });

    test('富文本 HTML 解析、样式序列化、纯文本与图片引用', () {
      const html =
          '<h1>标题</h1><p>第一个段落，<span style="color:#E53935">红色文字</span></p>'
          '<ul><li>项目一</li><li>项目二</li></ul>'
          '<blockquote>引用内容</blockquote><hr>'
          '<pre># 不是标题</pre><p><img src="images/img_a.png" alt="配图"></p>';
      expect(isRichHtml(html), isTrue);
      expect(isRichHtml('# Markdown 标题'), isFalse);

      final blocks = parseRichHtml(html);
      expect(
        blocks.map((block) => block.kind).toList(),
        [
          RichBlockKind.heading1,
          RichBlockKind.paragraph,
          RichBlockKind.bullet,
          RichBlockKind.bullet,
          RichBlockKind.quote,
          RichBlockKind.divider,
          RichBlockKind.code,
          RichBlockKind.image,
        ],
      );
      expect(blocks[1].spans.last.style.color, '#E53935');
      expect(serializeRichHtml(blocks), contains('color:#E53935'));
      expect(serializeRichHtml(blocks), contains('src="images/img_a.png"'));
      expect(richHtmlImageReferences(html), ['images/img_a.png']);
      expect(NoteImageStore.referencedImages(html), ['images/img_a.png']);
      expect(richHtmlToPlainText(html), contains('红色文字'));
      expect(richHtmlToPlainText(html), isNot(contains('color:')));
      expect(richHtmlHeadings(html).single.title, '标题');

      final markdown = richHtmlToMarkdown(html);
      expect(markdown, contains('# 标题'));
      expect(markdown, contains('<span style="color:#E53935">红色文字</span>'));
      expect(markdown, contains('![配图](images/img_a.png)'));
      expect(markdown, contains('# 不是标题'));
    });

    test('连续画布 HTML 往返保留标题、列表、样式与内联图片', () {
      const source =
          '<h1>第一章</h1><p>普通与<span style="color:#E53935">红色</span>文字</p>'
          '<ul><li>要点一</li><li>要点二</li></ul>'
          '<blockquote>引用内容</blockquote><p><img src="images/img_a.png" alt="配图"></p>';
      final doc = RichDocument.fromHtml(source);
      expect(doc.text, contains('第一章\n普通与红色文字\n• 要点一\n• 要点二\n│ 引用内容\n'));
      expect(doc.text, contains(richImagePlaceholder));
      expect(doc.images.length, 1);
      expect(doc.headingOffsets(), [0]);
      expect(doc.styles.any((r) => r.style.color == '#E53935'), isTrue);

      final html = doc.toHtml();
      expect(html, contains('<h1>第一章</h1>'));
      expect(html, contains('<span style="color:#E53935">红色</span>'));
      expect(html, contains('<ul><li>要点一</li></ul>'));
      expect(html, contains('<ul><li>要点二</li></ul>'));
      expect(html, contains('<blockquote>引用内容</blockquote>'));
      expect(html, contains('src="images/img_a.png"'));
      expect(richHtmlImageReferences(html), ['images/img_a.png']);

      // 在正文中间插入文字后，后续行格式与图片偏移保持正确
      final edited = doc.syncText(doc.text.replaceFirst('普通与', '普通与新增'));
      expect(edited.toHtml(), contains('<h1>第一章</h1>'));
      expect(edited.toHtml(), contains('普通与新增'));
      expect(edited.toHtml(), contains('<ul><li>要点二</li></ul>'));
      expect(richHtmlImageReferences(edited.toHtml()), ['images/img_a.png']);

      // 工具栏切换标题与列表格式
      final titled = edited.setLineFormat(0, RichBlockKind.heading2);
      expect(titled.toHtml(), contains('<h2>第一章</h2>'));
      final listed = titled.setLineFormat(0, RichBlockKind.bullet);
      expect(listed.toHtml(), contains('<ul><li>第一章</li></ul>'));

      // 删除内联图片
      final withoutImage = listed.removeImageAt(listed.images.first.offset);
      expect(withoutImage.images, isEmpty);
      expect(richHtmlImageReferences(withoutImage.toHtml()), isEmpty);
    });

    test('连续画布富文本导出 Markdown 保留标题、样式与内联图片', () {
      const html =
          '<h1>第一章</h1><p>普通与<span style="color:#E53935; font-size:20px">红色大字</span>文字'
          '<img src="images/img_a.png" alt="配图">继续</p><ul><li>要点一</li></ul>';
      final doc = RichDocument.fromHtml(html);
      final markdown = noteToMarkdown(Note(
        title: '导出测试',
        content: doc.toHtml(),
        format: NoteFormat.rich,
      ));
      expect(markdown, startsWith('# 导出测试\n\n'));
      expect(markdown, contains('# 第一章'));
      expect(markdown, contains('<span style="color:#E53935">'));
      expect(markdown, contains('font-size:20px'));
      expect(markdown, contains('![配图](images/img_a.png)'));
      expect(markdown, contains('- 要点一'));
      expect(markdown, isNot(contains('<h1>')));
    });

    test('富文本支持三种导出格式：保留样式、纯文本样式与完整 HTML', () {
      const html =
          '<h1>第一章</h1><p><span style="color:#E53935; font-size:20px">红色大字</span>'
          '<img src="images/img_a.png" alt="配图"></p><ul><li>要点一</li></ul>';
      final note = Note(
        title: '导出测试',
        content: html,
        format: NoteFormat.rich,
      );
      final rich = noteToExport(note, NoteExportFormat.markdown);
      expect(rich, contains('<span style="color:#E53935">'));
      expect(rich, contains('font-size:20px'));
      expect(rich, contains('![配图](images/img_a.png)'));

      final plain = noteToExport(note, NoteExportFormat.markdownPlain);
      expect(plain, contains('# 第一章'));
      expect(plain, contains('红色大字'));
      expect(plain, contains('![配图](images/img_a.png)'));
      expect(plain, isNot(contains('color:')));
      expect(plain, isNot(contains('font-size:')));

      final htmlExport = noteToExport(note, NoteExportFormat.html);
      expect(htmlExport, startsWith('<!DOCTYPE html>'));
      expect(htmlExport, contains('<title>导出测试</title>'));
      expect(htmlExport, contains('color:#E53935'));
      expect(htmlExport, contains('font-size:20px'));
      expect(htmlExport, contains('<img src="images/img_a.png" alt="配图">'));
      expect(htmlExport, contains('</html>'));

      final mdNote = Note(title: 'MD', content: '# 标题\n\n**粗体**');
      final mdAsHtml = noteToExport(mdNote, NoteExportFormat.html);
      expect(mdAsHtml, contains('<h1>标题</h1>'));
      expect(mdAsHtml, contains('<strong>粗体</strong>'));
    });

    test('HTML 导出带 UTF-8 BOM 与 charset，中文不乱码且不泄漏内部占位符', () {
      final note = Note(
        title: '中文标题',
        content: '<p>第一行\n第二行\uFFFC</p>',
        format: NoteFormat.rich,
      );
      final html = noteToExport(note, NoteExportFormat.html);
      expect(html, contains('<meta charset="utf-8">'));
      expect(html, contains('<title>中文标题</title>'));
      expect(html, contains('第一行<br>第二行'));
      expect(html, isNot(contains('&lt;br&gt;')));
      expect(html, isNot(contains('\uFFFC')));

      final bytes = htmlFileBytes(html);
      expect(bytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      expect(utf8.decode(bytes.sublist(3)), html);
      expect(utf8.decode(bytes), contains('中文标题'));
    });

    test('spansToHtml 正确输出换行且不双重转义', () {
      expect(spansToHtml([const RichSpan('甲\n乙')]), '甲<br>乙');
    });

    test('单篇与文件夹导出 ZIP 按所选格式命名并打包图片', () async {
      final directory = await Directory.systemTemp.createTemp('simple_note_export_');
      addTearDown(() async {
        if (directory.existsSync()) await directory.delete(recursive: true);
      });
      await File('${directory.path}${Platform.pathSeparator}img_a.png')
          .writeAsBytes(<int>[137, 80, 78, 71]);
      NoteImageStore.configureForTesting(directory.path);
      addTearDown(() => NoteImageStore.configureForTesting(null));

      final note = Note(
        title: '图文',
        content: '<p>说明<img src="images/img_a.png" alt="配图"></p>',
        format: NoteFormat.rich,
      );
      final zipBytes = buildNoteMarkdownZip(
        note,
        imageDirectory: directory.path,
        format: NoteExportFormat.html,
      );
      final decoded = archive.ZipDecoder().decodeBytes(zipBytes);
      final names = decoded.files.map((f) => f.name).toList();
      expect(names, contains('图文.html'));
      expect(names, contains('images/img_a.png'));
      final htmlFile = decoded.files.firstWhere((f) => f.name == '图文.html');
      expect(utf8.decode(htmlFile.content as List<int>),
          contains('<!DOCTYPE html>'));

      final folderBytes = buildFolderMarkdownZip(
        [note],
        imageDirectory: directory.path,
        format: NoteExportFormat.markdownPlain,
      );
      final folderDecoded = archive.ZipDecoder().decodeBytes(folderBytes);
      expect(folderDecoded.files.map((f) => f.name), contains('图文.md'));
    });

    test('导出 ZIP 的中央目录写入 UTF-8 标志位，中文文件名不乱码', () {
      final note = Note(
        title: '中文标题笔记',
        content: '<p>正文</p>',
        format: NoteFormat.rich,
      );
      final bytes = buildNoteMarkdownZip(note, format: NoteExportFormat.html);
      // 从 ZIP 末尾向前定位 EOCD 记录（0x06054b50）。
      var eocdOffset = -1;
      for (var i = bytes.length - 22; i >= 0; i--) {
        if (bytes[i] == 0x50 &&
            bytes[i + 1] == 0x4b &&
            bytes[i + 2] == 0x05 &&
            bytes[i + 3] == 0x06) {
          eocdOffset = i;
          break;
        }
      }
      expect(eocdOffset, greaterThan(0));
      final cdOffset = bytes[eocdOffset + 16] |
          (bytes[eocdOffset + 17] << 8) |
          (bytes[eocdOffset + 18] << 16) |
          (bytes[eocdOffset + 19] << 24);
      final centralFlags =
          bytes[cdOffset + 8] | (bytes[cdOffset + 9] << 8);
      expect(centralFlags & 0x0800, 0x0800);

      final decoded = archive.ZipDecoder().decodeBytes(bytes);
      expect(decoded.files.map((f) => f.name), contains('中文标题笔记.html'));
      final htmlFile =
          decoded.files.firstWhere((f) => f.name == '中文标题笔记.html');
      expect(utf8.decode(htmlFile.content as List<int>), contains('中文标题笔记'));
    });

    test('富文本行内样式控制器按选区渲染真实颜色与字号', () {
      final controller = RichTextEditingController();
      controller.value = const TextEditingValue(
        text: '红色粗体普通',
        selection: TextSelection(baseOffset: 0, extentOffset: 4),
      );
      controller.applyStyle(0, 4, const RichSpanStyle(color: '#E53935', bold: true));
      final spans = controller.toSpans();
      expect(spans.length, 2);
      expect(spans[0].style.color, '#E53935');
      expect(spans[0].style.bold, isTrue);
      expect(spans[1].style.isEmpty, isTrue);
      // 模拟真实 TextField.style：带默认文字色与字号，行内样式必须覆盖它。
      final rendered = controller.buildTextSpan(
        context: null,
        style: const TextStyle(color: Color(0xFF222222), fontSize: 16),
        withComposing: false,
      );
      expect((rendered.children![0] as TextSpan).style?.color,
          const Color(0xFFE53935));
      expect((rendered.children![0] as TextSpan).style?.fontWeight,
          FontWeight.w700);
      expect((rendered.children![1] as TextSpan).style?.color,
          const Color(0xFF222222));
      final sized = RichTextEditingController();
      sized.value = const TextEditingValue(text: '大字和小字');
      sized.applyStyle(0, 2, const RichSpanStyle(fontSize: 24, color: '#1E88E5'));
      final sizedRendered = sized.buildTextSpan(
        context: null,
        style: const TextStyle(color: Color(0xFF222222), fontSize: 16),
        withComposing: false,
      );
      expect((sizedRendered.children![0] as TextSpan).style?.fontSize, 24);
      expect((sizedRendered.children![0] as TextSpan).style?.color,
          const Color(0xFF1E88E5));
      expect(serializeRichHtml([RichBlock(kind: RichBlockKind.paragraph, spans: spans)]),
          contains('color:#E53935'));
    });

    test('富文本控制器在中文 IME 组合期间保留下划线并避免中间态入库', () {
      final controller = RichTextEditingController();
      controller.value = const TextEditingValue(
        text: 'zhong',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      );
      final rendered = controller.buildTextSpan(
        context: null,
        style: const TextStyle(color: Color(0xFF222222), fontSize: 16),
        withComposing: true,
      );
      expect((rendered.children!.single as TextSpan).style?.decoration,
          TextDecoration.underline);
      final noComposing = controller.buildTextSpan(
        context: null,
        style: const TextStyle(color: Color(0xFF222222), fontSize: 16),
        withComposing: false,
      );
      expect((noComposing.children!.single as TextSpan).style?.decoration,
          isNull);
    });

    testWidgets('富文本空块不显示「输入内容」占位灰字', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await loadTestStore();
      final passwordService = await PasswordService.load();
      final note = store.createNote(format: NoteFormat.rich);
      store.updateNote(
        note,
        title: '空段落笔记',
        content: '<p>第一段</p><p></p><p></p>',
      );
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('空段落笔记'));
      await tester.pumpAndSettle();
      expect(find.text('输入内容…'), findsNothing);

      // 编辑模式下多余的空块也不应出现占位灰字
      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();
      expect(find.text('输入内容…'), findsNothing);

      // 全新空白笔记只显示一次引导文案
      await tester.tap(find.byTooltip('返回列表'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新建笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('富文本格式'));
      await tester.pumpAndSettle();
      expect(find.text('开始输入正文，可设置字体颜色、插入或粘贴图片…'), findsNothing);
      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();
      expect(find.text('开始输入正文，可设置字体颜色、插入或粘贴图片…'), findsOneWidget);
      expect(find.text('输入内容…'), findsNothing);
    });

    testWidgets('富文本选中文字可设置与清除字体颜色，并持久化到 HTML',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await loadTestStore();
      final passwordService = await PasswordService.load();
      final note = store.createNote(format: NoteFormat.rich);
      store.updateNote(
        note,
        title: '颜色笔记',
        content: '<p>红色文字与默认文字</p>',
      );
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('颜色笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();

      final field = find.byKey(const Key('rich-canvas-field'));
      await tester.tap(field);
      await tester.pumpAndSettle();
      tester.widget<TextField>(field).controller!.selection =
          const TextSelection(baseOffset: 0, extentOffset: 4);
      await tester.pump();

      await tester.tap(find.byKey(const Key('rich-tool-字体颜色')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('rich-color-#E53935')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      final html = store.noteById(note.id)?.content ?? '';
      expect(html, contains('<span style="color:#E53935">红色文字</span>'));
      expect(parseRichHtml(html).first.spans.first.style.color, '#E53935');

      // 编辑态下用真实 TextField.style 验证颜色覆盖基础文字色
      final editingField = tester.widget<TextField>(field);
      final editingRendered = editingField.controller!.buildTextSpan(
        context: tester.element(field),
        style: editingField.style,
        withComposing: false,
      );
      expect((editingRendered.children!.first as TextSpan).style?.color,
          const Color(0xFFE53935));

      // 切回只读，验证真实颜色渲染到 TextSpan
      await tester.tap(find.byTooltip('完成编辑'));
      await tester.pumpAndSettle();
      final readOnlyField = tester.widget<TextField>(field);
      final rendered = readOnlyField.controller!.buildTextSpan(
        context: tester.element(field),
        style: readOnlyField.style,
        withComposing: false,
      );
      expect((rendered.children!.first as TextSpan).style?.color,
          const Color(0xFFE53935));

      // 再次编辑并清除颜色
      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();
      await tester.tap(field);
      await tester.pumpAndSettle();
      tester.widget<TextField>(field).controller!.selection =
          const TextSelection(baseOffset: 0, extentOffset: 4);
      await tester.pump();
      await tester.tap(find.byKey(const Key('rich-tool-字体颜色')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除颜色'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(store.noteById(note.id)?.content, isNot(contains('color:')));

      store.dispose();
    });

    testWidgets('富文本中文输入法组合与上屏不重建输入框、不回滚正文',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await loadTestStore();
      final passwordService = await PasswordService.load();
      final note = store.createNote(format: NoteFormat.rich);
      store.updateNote(note, title: '中文笔记', content: '<p></p>');
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('中文笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();

      final field = find.byKey(const Key('rich-canvas-field'));
      final controller = tester.widget<TextField>(field).controller!;

      // 拼音组合阶段：不重建控制器，也不把拼音中间态写入正文
      controller.value = const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      await tester.pumpAndSettle();
      expect(identical(tester.widget<TextField>(field).controller, controller),
          isTrue);
      expect(controller.value.composing, const TextRange(start: 0, end: 2));
      expect(store.noteById(note.id)?.content, isNot(contains('ni')));

      // 候选词上屏：经过字数统计的 setState 后控制器仍保持，正文不回滚
      controller.value = const TextEditingValue(
        text: '你好',
        selection: TextSelection.collapsed(offset: 2),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 260));
      await tester.pumpAndSettle();
      expect(store.noteById(note.id)?.content, contains('你好'));
      expect(identical(tester.widget<TextField>(field).controller, controller),
          isTrue);

      store.dispose();
    });

    testWidgets('富文本支持从剪贴板粘贴图片并写入 HTML', (tester) async {
      final directory =
          Directory.systemTemp.createTempSync('simple_note_paste_');
      addTearDown(() {
        NoteImageStore.configureForTesting(null);
        const MethodChannel('pasteboard').setMockMethodCallHandler(null);
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      });
      NoteImageStore.configureForTesting(directory.path);
      final pngBytes = Uint8List.fromList(base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII='));
      const MethodChannel('pasteboard').setMockMethodCallHandler((call) async {
        if (call.method == 'image') return pngBytes;
        return null;
      });

      SharedPreferences.setMockInitialValues({});
      final store = await loadTestStore();
      final passwordService = await PasswordService.load();
      final note = store.createNote(format: NoteFormat.rich);
      store.updateNote(note, title: '粘贴笔记', content: '<p>正文</p>');
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('粘贴笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();

      final pasteButton = find.byKey(const Key('rich-tool-粘贴图片'));
      await tester.ensureVisible(pasteButton);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(pasteButton);
        await Future<void>.delayed(const Duration(milliseconds: 700));
      });
      await tester.pumpAndSettle();

      final html = store.noteById(note.id)?.content ?? '';
      expect(html, contains('<img src="images/'));
      expect(richHtmlImageReferences(html).length, 1);
      expect(directory.listSync().length, 1);

      store.dispose();
    });

    testWidgets('富文本模式支持块级所见即所得编辑、插入与删除图片',
        (tester) async {
      final directory =
          Directory.systemTemp.createTempSync('simple_note_rich_');
      addTearDown(() {
        NoteImageStore.configureForTesting(null);
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      });
      NoteImageStore.configureForTesting(directory.path);

      SharedPreferences.setMockInitialValues({});
      final store = await loadTestStore();
      final passwordService = await PasswordService.load();
      final note = store.createNote(format: NoteFormat.rich);
      store.updateNote(
        note,
        title: '富文本笔记',
        content: '<h1>章节标题</h1><p>正文段落</p><ul><li>列表项</li></ul>',
      );
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('富文本笔记'));
      await tester.pumpAndSettle();
      expect(find.textContaining('只读 · 富文本格式'), findsOneWidget);

      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();
      expect(find.byType(RichTextEditor), findsOneWidget);
      expect(find.byKey(const Key('insert-image-button')), findsOneWidget);
      final canvas = find.byKey(const Key('rich-canvas-field'));
      final canvasField = tester.widget<TextField>(canvas);
      final rendered = canvasField.controller!.buildTextSpan(
        context: tester.element(canvas),
        style: canvasField.style,
        withComposing: false,
      );
      TextSpan spanContaining(String needle) => rendered.children!
          .whereType<TextSpan>()
          .firstWhere((s) => (s.text ?? '').contains(needle),
              orElse: () => const TextSpan());
      final headingSpan = spanContaining('章节标题');
      final bodySpan = spanContaining('正文段落');
      expect(headingSpan.style?.fontSize, greaterThan(bodySpan.style!.fontSize!));

      canvasField.controller!.value = const TextEditingValue(
        text: '章节标题\n新的正文内容\n• 列表项',
        selection: TextSelection.collapsed(offset: 13),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(store.noteById(note.id)?.content, contains('新的正文内容'));
      expect(store.noteById(note.id)?.content, contains('<h1>章节标题</h1>'));
      expect(store.noteById(note.id)?.content, contains('<ul><li>列表项</li></ul>'));

      final richState =
          tester.state<RichTextEditorState>(find.byType(RichTextEditor));
      richState.insertImages(['images/img_rich.png']);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(
        store.noteById(note.id)?.content,
        contains('src="images/img_rich.png"'),
      );
      expect(find.byType(RichInlineImageView), findsOneWidget);
      // 内联图片必须清晰可读（宽度至少 160、高度至少 140），
      // 同时有界且不向上溢出遮挡工具栏。
      final inlineRect = tester.getRect(find.byType(RichInlineImageView));
      expect(inlineRect.width, greaterThanOrEqualTo(160));
      expect(inlineRect.width, lessThanOrEqualTo(RichInlineImageView.maxBoxWidth));
      expect(inlineRect.height, greaterThanOrEqualTo(140));
      expect(inlineRect.height, lessThanOrEqualTo(RichInlineImageView.maxBoxHeight));
      final toolbarButtonRect =
          tester.getRect(find.byKey(const Key('insert-image-button')));
      expect(inlineRect.top, greaterThanOrEqualTo(toolbarButtonRect.bottom));

      await tester.tap(find.byKey(const Key('remove-inline-image')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(store.noteById(note.id)?.content, isNot(contains('img_rich.png')));

      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      expect(find.text('切换为 Markdown 格式'), findsNothing);
      expect(find.text('切换为富文本格式'), findsNothing);
      expect(store.noteById(note.id)?.format, NoteFormat.rich);

      store.dispose();
    });

    testWidgets('新建笔记时选择格式，创建后锁定且可持久化', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await loadTestStore();
      final passwordService = await PasswordService.load();
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();

      // 新建 Markdown 格式笔记
      await tester.tap(find.byTooltip('新建笔记'));
      await tester.pumpAndSettle();
      expect(find.text('选择笔记格式，创建后不可更改：'), findsOneWidget);
      await tester.tap(find.text('Markdown 格式'));
      await tester.pumpAndSettle();
      final mdNote = store.noteMetas().first;
      expect(store.noteById(mdNote.id)?.format, NoteFormat.markdown);
      expect(find.textContaining('只读 · Markdown格式'), findsOneWidget);

      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('insert-image-button')), findsNothing);

      // 返回列表再新建富文本格式笔记
      await tester.tap(find.byTooltip('返回列表'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新建笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('富文本格式'));
      await tester.pumpAndSettle();
      final richNote = store.noteMetas().first;
      expect(store.noteById(richNote.id)?.format, NoteFormat.rich);
      expect(find.textContaining('只读 · 富文本格式'), findsOneWidget);

      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('insert-image-button')), findsOneWidget);

      // 重新打开应用后格式保持不变
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();
      expect(store.noteById(mdNote.id)?.format, NoteFormat.markdown);
      expect(store.noteById(richNote.id)?.format, NoteFormat.rich);

      store.dispose();
    });

    testWidgets('空正文的富文本笔记提供输入框，可正常输入、保存与继续编辑',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await loadTestStore();
      final passwordService = await PasswordService.load();
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('新建笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('富文本格式'));
      await tester.pumpAndSettle();
      final note = store.noteMetas().first;
      expect(store.noteById(note.id)?.content, '');

      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('rich-canvas-field')), findsOneWidget);
      expect(find.byType(TextField), findsWidgets);

      await tester.enterText(
        find.byKey(const Key('rich-canvas-field')),
        '第一篇富文本正文',
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(store.noteById(note.id)?.content, contains('第一篇富文本正文'));

      await tester.tap(find.byTooltip('完成编辑'));
      await tester.pumpAndSettle();
      expect(find.textContaining('第一篇富文本正文'), findsOneWidget);

      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('rich-canvas-field')))
            .controller
            ?.text,
        '第一篇富文本正文',
      );

      store.dispose();
    });

    testWidgets('空正文的富文本笔记可直接插入图片块', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await loadTestStore();
      final passwordService = await PasswordService.load();
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('新建笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('富文本格式'));
      await tester.pumpAndSettle();
      final note = store.noteMetas().first;

      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();
      final richState =
          tester.state<RichTextEditorState>(find.byType(RichTextEditor));
      expect(richState.insertImages(['images/img_empty.png']), 1);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(
        store.noteById(note.id)?.content,
        contains('src="images/img_empty.png"'),
      );
      expect(find.byType(RichInlineImageView), findsOneWidget);

      store.dispose();
    });

    testWidgets('富文本笔记回车换行后可继续输入且内容不丢失', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await loadTestStore();
      final passwordService = await PasswordService.load();
      final note = store.createNote(format: NoteFormat.rich);
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('未命名笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();

      final canvas = find.byKey(const Key('rich-canvas-field'));
      await tester.tap(canvas);
      await tester.enterText(canvas, '第一段');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      // 模拟输入法在行尾插入换行（软键盘换行直接写入 TextEditingValue）。
      final controller = tester.widget<TextField>(canvas).controller!;
      controller.value = controller.value.copyWith(
        text: '第一段\n',
        selection: const TextSelection.collapsed(offset: 4),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      controller.value = controller.value.copyWith(
        text: '第一段\n第二段',
        selection: const TextSelection.collapsed(offset: 7),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(store.noteById(note.id)?.content, contains('<p>第一段</p>'));
      expect(store.noteById(note.id)?.content, contains('<p>第二段</p>'));

      store.dispose();
    });

    test('富文本长文档合并相同格式行并缓存样式，保持内容与内联图片完整', () {
      final buffer = StringBuffer();
      for (var i = 0; i < 150; i++) {
        if (i > 0) buffer.write('\n');
        buffer.write('第$i行连续画布正文内容');
      }
      final doc = RichDocument(text: buffer.toString());
      final controller = RichTextEditingController(document: doc);
      final span = controller.buildTextSpan(
        context: null,
        style: const TextStyle(),
        withComposing: false,
      );
      expect(span.children!.length, lessThan(10));
      expect(
        span.children!.whereType<TextSpan>().map((s) => s.text).join(),
        doc.text,
      );
      expect(doc.toHtml(), contains('<p>第0行连续画布正文内容</p>'));

      final styled = doc
          .setLineFormat(0, RichBlockKind.heading1)
          .insertImage(20, 'images/a.png')
          .document;
      final styledController = RichTextEditingController(document: styled);
      styledController.canvasStyle = const RichCanvasStyle(
        palette: AppPalette.light(),
        scale: 1.0,
        readOnly: false,
      );
      final rendered = styledController.buildTextSpan(
        context: null,
        style: const TextStyle(),
        withComposing: false,
      );
      expect(rendered.children!.whereType<WidgetSpan>().length, 1);
      expect(rendered.children!.whereType<TextSpan>().first.style?.fontSize, 24);
      expect(
        rendered.children!.whereType<TextSpan>().map((s) => s.text).join(),
        styled.text.replaceAll(richImagePlaceholder, ''),
      );

      styledController.canvasStyle = const RichCanvasStyle(
        palette: AppPalette.light(),
        scale: 1.2,
        readOnly: false,
      );
      final rescaled = styledController.buildTextSpan(
        context: null,
        style: const TextStyle(),
        withComposing: false,
      );
      expect(
        rescaled.children!.whereType<TextSpan>().first.style?.fontSize,
        closeTo(28.8, 0.001),
      );
    });

    testWidgets('安卓软键盘弹出时收紧装饰区并保持富文本输入区可见', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await loadTestStore();
      final passwordService = await PasswordService.load();
      store.createNote(format: NoteFormat.rich);
      final binding = TestWidgetsFlutterBinding.ensureInitialized();
      binding.window.physicalSizeTestValue = const Size(400, 800);
      binding.window.devicePixelRatioTestValue = 1.0;
      binding.window.viewInsetsTestValue = const _TestWindowPadding(bottom: 300);
      addTearDown(() {
        binding.window.clearPhysicalSizeTestValue();
        binding.window.clearDevicePixelRatioTestValue();
        binding.window.clearViewInsetsTestValue();
      });
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('未命名笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('note-tab-bar')), findsNothing);
      expect(find.text('自动保存到本机'), findsNothing);
      expect(find.textContaining('富文本格式（新建时选定）'), findsNothing);
      final fieldRect = tester.getRect(find.byKey(const Key('rich-canvas-field')));
      expect(fieldRect.height, greaterThan(80));
      expect(fieldRect.bottom, lessThanOrEqualTo(800 - 300 + 1));

      store.dispose();
    });

    testWidgets('小屏手机键盘弹出与收起不卸载输入框，正文始终有可用空间',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await loadTestStore();
      final passwordService = await PasswordService.load();
      store.createNote(format: NoteFormat.rich);
      final binding = TestWidgetsFlutterBinding.ensureInitialized();
      binding.window.physicalSizeTestValue = const Size(360, 640);
      binding.window.devicePixelRatioTestValue = 1.0;
      binding.window.viewInsetsTestValue = const _TestWindowPadding(bottom: 0);
      addTearDown(() {
        binding.window.clearPhysicalSizeTestValue();
        binding.window.clearDevicePixelRatioTestValue();
        binding.window.clearViewInsetsTestValue();
      });
      await tester.pumpWidget(
        SimpleNoteApp(store: store, passwordService: passwordService),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('未命名笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();

      final closedElement =
          find.byKey(const Key('rich-canvas-field')).evaluate().single;
      final closedRect =
          tester.getRect(find.byKey(const Key('rich-canvas-field')));

      // 模拟 Android 9 软键盘弹出：360x640 屏幕被扣去 300px 输入区。
      binding.window.viewInsetsTestValue = const _TestWindowPadding(bottom: 300);
      await tester.pump();
      await tester.pumpAndSettle();

      final openElement =
          find.byKey(const Key('rich-canvas-field')).evaluate().single;
      final openRect =
          tester.getRect(find.byKey(const Key('rich-canvas-field')));
      expect(openElement, same(closedElement));
      expect(openRect.height, greaterThanOrEqualTo(120));
      expect(openRect.bottom, lessThanOrEqualTo(640 - 300 + 1));
      expect(
        openRect.top,
        greaterThanOrEqualTo(tester.getRect(find.byTooltip('完成编辑')).bottom),
      );

      // 收起键盘后仍是同一个输入框，不重建、不丢焦点。
      binding.window.viewInsetsTestValue = const _TestWindowPadding(bottom: 0);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('rich-canvas-field')).evaluate().single,
        same(closedElement),
      );
      expect(closedRect.height, greaterThanOrEqualTo(120));

      store.dispose();
    });

    test('富文本内联图片按原图宽高比等比缩放，横图竖图都不变形', () {
      for (final ratio in [4.0, 2.0, 1.0, 0.5, 1.0 / 3]) {
        final size = RichInlineImageView.fitSize(320, ratio);
        expect(size.width / size.height, closeTo(ratio, 0.01));
        expect(size.width, lessThanOrEqualTo(RichInlineImageView.maxBoxWidth));
        expect(size.height, lessThanOrEqualTo(RichInlineImageView.maxBoxHeight));
      }
    });
  });
}

class _TestWindowPadding implements ui.WindowPadding {
  const _TestWindowPadding({required this.bottom});

  @override
  final double bottom;

  @override
  double get top => 0.0;

  @override
  double get left => 0.0;

  @override
  double get right => 0.0;
}

const _sampleWechatHtml = '''
<!DOCTYPE html>
<html>
<head>
<meta property="og:title" content="如何高效做笔记">
</head>
<body>
<h1 class="rich_media_title" id="activity-name"> 如何高效做笔记 </h1>
<a id="js_name">效率研究所</a>
<em id="publish_time">2024-05-01 08:30</em>
<div class="rich_media_content" id="js_content" style="visibility: hidden;">
  <section>
    <p><span>这是</span><strong>第一段</strong><span>内容。</span></p>
    <p><img data-src="https://mmbiz.qpic.cn/example.jpg" alt="示意图"/></p>
    <h2>三个原则</h2>
    <ul>
      <li>先记录，再整理</li>
      <li>定期回顾</li>
    </ul>
    <blockquote>好记性不如烂笔头。</blockquote>
    <p>参考 <a href="https://example.com/ref">资料</a></p>
  </section>
</div>
<script>var nickname = "效率研究所"; var ct = "1714523400";</script>
</body>
</html>
''';

const _sampleWechatStyledHtml = '''
<html>
<body>
<h1 id="activity-name">排版测试</h1>
<a id="js_name">测试公众号</a>
<div id="js_content">
  <p>
    <span><em><strong><span>-</span></strong></em></span>
    <span><em><strong><span>01</span></strong></em></span>
    <span><em><strong><span>-</span></strong></em></span>
  </p>
  <p><span><span style="font-size: 20px; font-weight: bold;">第一章</span></span></p>
  <section><img data-src="https://mmbiz.qpic.cn/line.png#imgIndex=0" data-ratio="0.006"/></section>
  <section><img data-src="https://mmbiz.qpic.cn/line.png#imgIndex=1" data-ratio="0.006"/></section>
  <p><span style="font-size: 16px; font-weight: bold;">这是加粗正文，不是标题。</span></p>
  <p><img data-src="https://mmbiz.qpic.cn/photo.png?wx_fmt=png#imgIndex=2" alt="配图"/></p>
  <p><span><em><strong><span>-</span></strong></em><em><strong><span>02</span></strong></em><em><strong><span>-</span></strong></em></span></p>
  <p><span><span style="font-size: 20px; font-weight: bold;">第二章</span></span></p>
  <section>------- The end -------</section>
</div>
</body>
</html>
''';
