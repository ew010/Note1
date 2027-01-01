package com.localnote.simple_note

import android.content.ClipboardManager
import android.content.Context
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity: FlutterActivity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    // 强制软键盘弹出时缩放窗口，避免部分 Android 9 机型沿用 adjustPan 遮住编辑区。
    window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
  }

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    // pasteboard 插件未提供 Android 实现，这里补齐剪贴板图片读取，
    // 使富文本编辑器在 Android 上也能直接粘贴图片。
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pasteboard")
      .setMethodCallHandler { call, result ->
        when (call.method) {
          "image" -> result.success(readClipboardImage())
          else -> result.notImplemented()
        }
      }
  }

  private fun readClipboardImage(): ByteArray? {
    val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return null
    val clip = clipboard.primaryClip ?: return null
    if (clip.itemCount == 0) return null
    val uri = clip.getItemAt(0).uri ?: return null
    return try {
      contentResolver.openInputStream(uri)?.use { it.readBytes() }
    } catch (e: Exception) {
      null
    }
  }
}
