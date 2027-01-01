import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

const translationProxyPrefKey = 'simple_note_translation_proxy';

/// 将用户输入的代理地址规范化为 `host:port`。
///
/// 支持 `127.0.0.1:7890`、`http://127.0.0.1:7890`、`https://proxy.example.com:8080`；
/// 空字符串或非法地址返回 null（表示自动检测系统代理）。
String? normalizeProxyAddress(String raw) {
  var value = raw.trim();
  if (value.isEmpty) return null;
  if (!value.contains('://')) value = 'http://$value';
  final uri = Uri.tryParse(value);
  if (uri == null || uri.host.isEmpty || uri.port <= 0) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  return '${uri.host}:${uri.port}';
}

Future<String> loadTranslationProxy() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getString(translationProxyPrefKey) ?? '';
}

Future<void> saveTranslationProxy(String raw) async {
  final prefs = await SharedPreferences.getInstance();
  final normalized = normalizeProxyAddress(raw);
  if (normalized == null) {
    await prefs.remove(translationProxyPrefKey);
  } else {
    await prefs.setString(translationProxyPrefKey, normalized);
  }
}

/// 从环境变量与 Windows 系统代理设置中检测代理地址。
Future<String?> detectSystemProxy() async {
  for (final key in const <String>[
    'HTTPS_PROXY',
    'https_proxy',
    'HTTP_PROXY',
    'http_proxy',
    'ALL_PROXY',
    'all_proxy',
  ]) {
    final normalized = normalizeProxyAddress(Platform.environment[key] ?? '');
    if (normalized != null) return normalized;
  }
  if (Platform.isWindows) {
    return _readWindowsProxy();
  }
  return null;
}

/// 读取 Windows「Internet 选项」中的系统代理设置。
Future<String?> _readWindowsProxy() async {
  const settingsKey =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';
  try {
    final enable = await Process.run(
      'reg',
      ['query', settingsKey, '/v', 'ProxyEnable'],
    ).timeout(const Duration(seconds: 2));
    if (!enable.stdout.toString().contains('0x1')) return null;

    final server = await Process.run(
      'reg',
      ['query', settingsKey, '/v', 'ProxyServer'],
    ).timeout(const Duration(seconds: 2));
    final match = RegExp(r'ProxyServer\s+REG_SZ\s+(.+)')
        .firstMatch(server.stdout.toString());
    if (match == null) return null;
    final raw = match.group(1)!.trim();

    // 可能是 127.0.0.1:7890，也可能是 http=127.0.0.1:7890;https=127.0.0.1:7890
    final https = RegExp(r'https=([^;]+)').firstMatch(raw);
    final httpEntry = RegExp(r'http=([^;]+)').firstMatch(raw);
    if (https != null) return normalizeProxyAddress(https.group(1)!);
    if (httpEntry != null) return normalizeProxyAddress(httpEntry.group(1)!);
    return normalizeProxyAddress(raw);
  } catch (_) {
    return null;
  }
}

/// 禁用自动跟随重定向，把谷歌翻译的 302 验证码跳转识别为明确的「访问验证」错误。
class _NoRedirectClient extends http.BaseClient {
  _NoRedirectClient(this._inner);

  final IOClient _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.maxRedirects = 0;
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

/// 创建用于翻译请求的 HTTP 客户端。
///
/// 优先使用 [customProxy]，否则自动读取系统代理；同时禁用自动重定向，
/// 以便把谷歌翻译的 302 验证跳转识别为明确的「访问验证」错误。
Future<http.Client> createTranslationHttpClient({String? customProxy}) async {
  final proxy =
      normalizeProxyAddress(customProxy ?? '') ?? await detectSystemProxy();
  final httpClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..findProxy = (_) => proxy == null ? 'DIRECT' : 'PROXY $proxy';
  return _NoRedirectClient(IOClient(httpClient));
}
