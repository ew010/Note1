import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 单篇笔记的翻译断点，保存在本机，关闭 App 后仍可续翻。
class TranslationCheckpoint {
  const TranslationCheckpoint({
    required this.noteId,
    required this.sourceHash,
    required this.targetLanguage,
    required this.completedChunks,
    required this.totalChunks,
    required this.translatedText,
    required this.detectedLanguage,
    required this.updatedAt,
  });

  final String noteId;
  final String sourceHash;
  final String targetLanguage;
  final int completedChunks;
  final int totalChunks;
  final String translatedText;
  final String detectedLanguage;
  final int updatedAt;

  bool get isComplete => completedChunks >= totalChunks && totalChunks > 0;

  Map<String, dynamic> toJson() => {
        'noteId': noteId,
        'sourceHash': sourceHash,
        'targetLanguage': targetLanguage,
        'completedChunks': completedChunks,
        'totalChunks': totalChunks,
        'translatedText': translatedText,
        'detectedLanguage': detectedLanguage,
        'updatedAt': updatedAt,
      };

  factory TranslationCheckpoint.fromJson(Map<String, dynamic> json) {
    return TranslationCheckpoint(
      noteId: json['noteId']?.toString() ?? '',
      sourceHash: json['sourceHash']?.toString() ?? '',
      targetLanguage: json['targetLanguage']?.toString() ?? '',
      completedChunks: (json['completedChunks'] as num?)?.toInt() ?? 0,
      totalChunks: (json['totalChunks'] as num?)?.toInt() ?? 0,
      translatedText: json['translatedText']?.toString() ?? '',
      detectedLanguage: json['detectedLanguage']?.toString() ?? '',
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class TranslationCheckpointStore {
  static String keyFor(String noteId) => 'translation_checkpoint_$noteId';

  /// 读取断点；如果原文或目标语言已变化，自动清除过期断点。
  static Future<TranslationCheckpoint?> load(
    String noteId, {
    String? sourceHash,
    String? targetLanguage,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(keyFor(noteId));
    if (raw == null || raw.isEmpty) return null;
    try {
      final checkpoint = TranslationCheckpoint.fromJson(
          jsonDecode(raw) as Map<String, dynamic>);
      if (checkpoint.noteId != noteId ||
          checkpoint.isComplete ||
          checkpoint.completedChunks <= 0 ||
          checkpoint.translatedText.trim().isEmpty ||
          (sourceHash != null && checkpoint.sourceHash != sourceHash) ||
          (targetLanguage != null &&
              checkpoint.targetLanguage != targetLanguage)) {
        await prefs.remove(keyFor(noteId));
        return null;
      }
      return checkpoint;
    } on FormatException {
      await prefs.remove(keyFor(noteId));
      return null;
    }
  }

  static Future<void> save(TranslationCheckpoint checkpoint) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      keyFor(checkpoint.noteId),
      jsonEncode(checkpoint.toJson()),
    );
  }

  static Future<void> clear(String noteId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(keyFor(noteId));
  }
}
