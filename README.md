# 简记 simple_note

一款离线优先、支持 Android / Windows / macOS 的 Markdown 笔记应用，使用 Flutter 3.0.x（Dart 2.17）构建。

## 功能概览

- 文件夹管理、笔记搜索、只读预览与源码编辑（只读即所见即所得，编辑即 Markdown 源码）
- **多标签页**：上方标签栏可同时打开多篇笔记并快速切换、单独关闭（最多 12 个标签）
- 上锁笔记 + 解锁密码；打开笔记默认只读
- 导入 Markdown、导入公众号文章、谷歌翻译（支持暂停与断点续翻）
- 文档目录跳转、Markdown 格式化工具栏与快捷键、字号调节
- 夜间模式 / 纯黑黑暗模式
- **插入图片**：编辑模式下点击工具栏的“插入图片”按钮，可一次选择多张本地图片
- 导出当前笔记 Markdown、导出文件夹 Markdown ZIP、完整备份与恢复
- **GitHub Actions**：自动测试并构建 Android / Windows / macOS 安装包
- **SQLite 存储**：笔记保存在本地 SQLite 数据库中，支持成千上万篇笔记；搜索与保存均为增量操作

## 存储与迁移说明

- 数据库文件位于应用文档目录的 `simple_note.sqlite`（WAL 模式），图片仍单独存放在 `note_images/`。
- 旧版本保存在 SharedPreferences 中的数据会在首次启动时自动迁移到 SQLite，迁移成功后才清除旧键；备份导入/导出仍兼容原有 JSON 与 ZIP 格式。
- 列表只加载标题、时间与 200 字预览，正文按 id 按需读取；搜索在 SQLite 侧完成，不把整库正文装入内存。
- Android 与 macOS 使用系统 SQLite 动态库；Windows 随程序附带 `windows/runner/sqlite3.dll`。

## 插入图片说明

- 图片保存在应用文档目录的 `note_images/` 下，使用唯一文件名；正文中以相对路径引入：
  ```markdown
  ![图片](images/img_1720000000000000_3fa2c1.png)
  ```
- 支持常见图片格式，单张上限 20 MB；图片过大或无法读取时会跳过并提示。
- 只读预览支持本地图片、网络图片（http/https）与 `data:` 图片；图片缺失时显示占位提示，不影响其余正文。
- 导出单篇笔记时，如果正文包含本地图片，会自动连同图片打包为 ZIP（内部为 `<笔记名>.md` 与 `images/` 目录）；没有图片时仍导出单个 `.md`。
- 导出文件夹 Markdown ZIP 时，会包含所有被引用到的本地图片。
- 完整备份包含图片时导出为 ZIP（`backup.json` + `images/`）；不含图片时仍导出旧版 JSON。导入同时兼容 `.json` 和 `.zip`。
- 删除笔记后，会清理不再被任何笔记引用的本地图片。

## 本地开发

```bash
flutter pub get
flutter analyze
flutter test
```

## 构建

```bash
# Android（需要 Android SDK 与 JDK 11）
flutter build apk --release --no-tree-shake-icons

# Windows（需要在 Windows 上安装 Visual Studio 桌面 C++ 工具链）
flutter build windows --release

# macOS（需要在 macOS 上安装 Xcode 与 CocoaPods）
bash macos/build_macos.sh
```

## GitHub Actions

工作流文件位于 `.github/workflows/build.yml`：

- `push` / `pull_request` / 手动触发：运行 `flutter analyze`、`flutter test`，并分别构建 Android APK、Windows x64 便携包、macOS 应用，产物上传为 Actions Artifacts。
- 推送形如 `v1.20.0` 的标签时：额外创建一个 GitHub Release，并附带上述三个平台的产物。
- Flutter 版本由 workflow 顶部的 `FLUTTER_VERSION` 指定（当前为 `3.0.0`）。如果后续升级依赖或调整了 SDK 要求，可修改该值。
- macOS 产物为未签名的 `.app`，首次打开需在“系统设置 → 隐私与安全性”中放行，或在 Finder 中右键选择“打开”。

### 发布新版本

```bash
git tag v1.20.0
git push origin v1.20.0
```

## 目录结构

```
lib/
  main.dart               应用入口、列表页、笔记编辑器
  models.dart             笔记与文件夹数据模型
  storage.dart            SharedPreferences 持久化
  markdown_preview.dart   Markdown 分段预览与图片渲染
  markdown_format.dart    格式化操作
  markdown_import.dart    Markdown 导入解析
  note_images.dart        图片存储、解析与插入
  export_service.dart     导出、备份与 ZIP 打包
  document_outline.dart   文档目录提取
  font_scale.dart         字号偏好
  theme.dart              主题与配色
  security.dart           解锁密码
  translation_*.dart      谷歌翻译与断点续翻
  wechat_import*.dart     公众号文章导入
.github/workflows/build.yml  CI 与自动发布
```
