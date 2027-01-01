import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

class TranslationException implements Exception {
  const TranslationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 用户主动暂停翻译时抛出，携带已经完成的译文与断点位置。
class TranslationPausedException implements Exception {
  const TranslationPausedException({
    required this.translatedText,
    required this.detectedLanguage,
    required this.completedChunks,
    required this.totalChunks,
  });

  final String translatedText;
  final String detectedLanguage;
  final int completedChunks;
  final int totalChunks;

  @override
  String toString() => '翻译已暂停';
}

class TranslationLanguage {
  const TranslationLanguage(this.code, this.label);

  final String code;
  final String label;
}

const supportedTranslationLanguages = <TranslationLanguage>[
  TranslationLanguage('zh-CN', '简体中文'),
  TranslationLanguage('zh-TW', '繁體中文'),
  TranslationLanguage('en', 'English'),
  TranslationLanguage('ja', '日本語'),
  TranslationLanguage('ko', '한국어'),
  TranslationLanguage('fr', 'Français'),
  TranslationLanguage('de', 'Deutsch'),
  TranslationLanguage('es', 'Español'),
  TranslationLanguage('ru', 'Русский'),
];

class TranslationResult {
  const TranslationResult({
    required this.text,
    required this.detectedLanguage,
    this.completedChunks = 0,
    this.totalChunks = 0,
  });

  final String text;
  final String detectedLanguage;
  final int completedChunks;
  final int totalChunks;
}

class TranslationChunk {
  const TranslationChunk(this.text, this.separatorBefore);

  final String text;
  final String separatorBefore;
}

/// 原文指纹：笔记内容或目标语言变化后，旧断点自动失效。
String translationSourceHash(String text) => sha256
    .convert(utf8.encode(text.replaceAll('\r\n', '\n').replaceAll('\r', '\n')))
    .toString();

List<TranslationChunk> splitTranslationChunks(String text, int maxChars) {
  final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final chunks = <TranslationChunk>[];
  final current = StringBuffer();
  var pendingSeparator = '';

  void flush() {
    final value = current.toString().trim();
    if (value.isNotEmpty) {
      chunks.add(TranslationChunk(value, pendingSeparator));
      pendingSeparator = '\n';
    }
    current.clear();
  }

  for (final line in normalized.split('\n')) {
    if (line.length > maxChars) {
      flush();
      for (final piece in _splitLongLine(line, maxChars)) {
        final value = piece.trim();
        if (value.isEmpty) continue;
        chunks.add(TranslationChunk(value, pendingSeparator));
        pendingSeparator = '';
      }
      continue;
    }
    final projected =
        current.isEmpty ? line.length : current.length + 1 + line.length;
    if (projected > maxChars && current.isNotEmpty) {
      flush();
    }
    if (current.isNotEmpty) current.write('\n');
    current.write(line);
  }
  flush();
  return chunks;
}

/// 根据正文内容猜测更合适的目标语言：中文内容默认译为英文，其他默认译为简体中文。
String suggestTargetLanguage(String text) {
  final sample = text.replaceAll(RegExp(r'\s+'), '');
  if (sample.isEmpty) return 'zh-CN';
  final cjkCount = RegExp(r'[\u4e00-\u9fff]').allMatches(sample).length;
  if (cjkCount / sample.length > 0.15) return 'en';
  return 'zh-CN';
}

String translationLanguageLabel(String code) {
  final normalized = code.trim().toLowerCase();
  const chineseNames = <String, String>{
    'zh': '中文',
    'zh-cn': '中文',
    'zh-hans': '中文',
    'zh-tw': '繁体中文',
    'zh-hant': '繁体中文',
    'en': '英语',
    'ja': '日语',
    'ko': '韩语',
    'fr': '法语',
    'de': '德语',
    'es': '西班牙语',
    'ru': '俄语',
    'it': '意大利语',
    'pt': '葡萄牙语',
    'th': '泰语',
    'vi': '越南语',
    'ar': '阿拉伯语',
  };
  final name = chineseNames[normalized];
  if (name != null) return name;
  for (final language in supportedTranslationLanguages) {
    if (language.code.toLowerCase() == normalized) return language.label;
  }
  return code.trim().isEmpty ? '未知' : code.trim();
}

/// 使用谷歌翻译免费接口翻译文本，自动检测源语言。
///
/// 长文本会按行拆分成多个请求，避免单个 GET 请求过长，并保留原有换行结构。
/// 支持从 [startChunk] 断点继续，以及通过 [shouldStop] 随时暂停。
Future<TranslationResult> translateWithGoogle(
  String text, {
  required String targetLanguage,
  http.Client? client,
  int maxCharsPerRequest = 1200,
  Duration timeoutPerRequest = const Duration(seconds: 20),
  int maxRetries = 2,
  Duration retryDelay = const Duration(milliseconds: 900),
  void Function(int current, int total)? onProgress,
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
  if (text.trim().isEmpty) {
    throw const TranslationException('没有可翻译的内容');
  }
  if (!supportedTranslationLanguages
      .any((language) => language.code == targetLanguage)) {
    throw TranslationException('不支持的目标语言：$targetLanguage');
  }

  final chunks = splitTranslationChunks(text, maxCharsPerRequest);
  final safeStart = startChunk < 0
      ? 0
      : (startChunk > chunks.length ? chunks.length : startChunk);
  final httpClient = client ?? http.Client();
  final buffer = StringBuffer(initialText);
  var detectedLanguage = initialDetectedLanguage;
  var completed = safeStart;

  TranslationPausedException pausedException() => TranslationPausedException(
        translatedText: buffer.toString(),
        detectedLanguage: detectedLanguage,
        completedChunks: completed,
        totalChunks: chunks.length,
      );

  try {
    for (var index = safeStart; index < chunks.length; index++) {
      if (shouldStop?.call() == true) {
        throw pausedException();
      }
      final chunk = chunks[index];
      onProgress?.call(index + 1, chunks.length);
      final uri = Uri.https(
        'translate.googleapis.com',
        '/translate_a/single',
        {
          'client': 'gtx',
          'sl': 'auto',
          'tl': targetLanguage,
          'dt': 't',
          'q': chunk.text,
        },
      );

      const requestHeaders = <String, String>{
        'User-Agent': 'Mozilla/5.0 (Linux; Android 13; Pixel 7) '
            'AppleWebKit/537.36 (KHTML, like Gecko) '
            'Chrome/120.0.0.0 Mobile Safari/537.36',
        'Accept': 'application/json,text/plain,*/*',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6',
      };
      final attempts = maxRetries < 0 ? 1 : maxRetries + 1;
      http.Response? response;
      for (var attempt = 0; attempt < attempts; attempt++) {
        if (shouldStop?.call() == true) {
          throw pausedException();
        }
        try {
          final candidate = await httpClient
              .get(uri, headers: requestHeaders)
              .timeout(timeoutPerRequest);
          if (candidate.statusCode == 429 && attempt + 1 < attempts) {
            await Future<void>.delayed(retryDelay * (attempt + 1));
            continue;
          }
          response = candidate;
          break;
        } catch (error) {
          if (shouldStop?.call() == true) {
            throw pausedException();
          }
          if (error is TimeoutException ||
              error is SocketException ||
              error is http.ClientException) {
            if (attempt + 1 < attempts) {
              await Future<void>.delayed(retryDelay * (attempt + 1));
              continue;
            }
            if (error is TimeoutException) {
              throw TranslationException(
                '翻译请求超时（已尝试 $attempts 次），可能是当前网络无法访问谷歌翻译；'
                '可在翻译弹窗「代理设置」中填写代理地址后重试',
              );
            }
            throw const TranslationException(
              '无法连接谷歌翻译，请确认网络可以访问 Google 服务，'
              '或在「代理设置」中填写代理地址',
            );
          }
          rethrow;
        }
      }

      final reply = response!;
      if (reply.statusCode >= 300 && reply.statusCode < 400) {
        final location = reply.headers['location'] ?? '';
        if (location.contains('sorry') || location.contains('google.com')) {
          throw const TranslationException(
            '谷歌翻译触发了访问验证，请稍后重试或在「代理设置」中配置代理',
          );
        }
        throw TranslationException(
          '谷歌翻译请求被重定向（HTTP ${reply.statusCode}），请配置代理后重试',
        );
      }
      if (reply.statusCode == 429) {
        throw const TranslationException(
          '谷歌翻译请求过于频繁（HTTP 429），请稍后重试',
        );
      }
      if (reply.statusCode != 200) {
        throw TranslationException(
          '谷歌翻译暂时不可用（HTTP ${reply.statusCode}），请稍后重试',
        );
      }

      final parsed = _parseGoogleResponse(reply.bodyBytes);
      if (parsed.detectedLanguage.isNotEmpty) {
        detectedLanguage = parsed.detectedLanguage;
      }
      buffer.write(chunk.separatorBefore);
      buffer.write(parsed.text);
      completed = index + 1;
      onChunkDone?.call(
        completed,
        chunks.length,
        buffer.toString(),
        detectedLanguage,
      );
    }
  } finally {
    if (client == null) httpClient.close();
  }

  return TranslationResult(
    text: buffer.toString(),
    detectedLanguage: detectedLanguage,
    completedChunks: completed,
    totalChunks: chunks.length,
  );
}

class _GoogleTranslation {
  const _GoogleTranslation(this.text, this.detectedLanguage);

  final String text;
  final String detectedLanguage;
}

List<String> _splitLongLine(String line, int maxChars) {
  final pieces = <String>[];
  var remaining = line;
  while (remaining.length > maxChars) {
    final window = remaining.substring(0, maxChars);
    var cut = maxChars;
    final matches = RegExp(r'[。！？.!?;；]').allMatches(window);
    if (matches.isNotEmpty) {
      final end = matches.last.end;
      if (end > maxChars ~/ 3) cut = end;
    }
    pieces.add(remaining.substring(0, cut));
    remaining = remaining.substring(cut);
  }
  if (remaining.isNotEmpty) pieces.add(remaining);
  return pieces;
}

_GoogleTranslation _parseGoogleResponse(List<int> bodyBytes) {
  final body = utf8.decode(bodyBytes, allowMalformed: true);
  dynamic data;
  try {
    data = jsonDecode(body);
  } on FormatException {
    throw const TranslationException('谷歌翻译返回异常，无法解析结果');
  }
  if (data is! List || data.isEmpty || data[0] is! List) {
    throw const TranslationException('谷歌翻译返回异常，无法解析结果');
  }

  final buffer = StringBuffer();
  for (final segment in data[0] as List) {
    if (segment is List && segment.isNotEmpty && segment[0] is String) {
      buffer.write(segment[0] as String);
    }
  }
  final translated = buffer.toString();
  if (translated.trim().isEmpty) {
    throw const TranslationException('谷歌翻译没有返回译文，请稍后重试');
  }

  var detectedLanguage = '';
  if (data.length > 2 && data[2] is String) {
    detectedLanguage = data[2] as String;
  }
  return _GoogleTranslation(translated, detectedLanguage);
}
