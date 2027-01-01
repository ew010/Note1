package com.localnote.simple_note

import android.content.ClipboardManager
import android.content.Context
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity: FlutterActivity() {
  // 软键盘模式由 AndroidManifest 的 android:windowSoftInputMode="adjustResize" 统一控制。
  // 不要在 onCreate 里重复 setSoftInputMode：Android 9 及部分国产 ROM 上会与
  // FlutterActivity 的窗口初始化冲突，导致输入法无法弹出或立即收起。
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
