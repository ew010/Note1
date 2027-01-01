# 简记 macOS 版

macOS 应用需要在装有 Xcode 的 Mac 上构建（Flutter 不支持在 Windows/Linux 上交叉编译 macOS 应用）。

## 环境要求

- macOS 10.14 或更高版本
- Xcode（从 App Store 安装，首次打开需同意许可并安装组件）
- Flutter SDK（项目使用 Flutter 3.0.x / Dart 2.17）
- CocoaPods（`sudo gem install cocoapods`，或参考 Flutter 官方文档）

## 构建

在项目根目录执行：

```bash
bash macos/build_macos.sh
```

脚本会执行 `flutter build macos --release`，并把生成的 `.app` 打包为 `dist/简记_macOS.zip`。

也可以手动构建：

```bash
flutter pub get
flutter build macos --release
open build/macos/Build/Products/Release
```

产物是 `build/macos/Build/Products/Release/简记.app`，可直接双击运行，或拖入“应用程序”文件夹。

## 说明

- 已开启 App Sandbox，并配置了网络访问（公众号导入、谷歌翻译）和用户选择文件的读写权限（导入/导出与备份）。
- 应用未做 Apple 开发者签名与公证。首次打开若被 Gatekeeper 拦截，请在 Finder 中右键点击“简记.app”选择“打开”，或前往“系统设置 → 隐私与安全性”中允许。
- 快捷键：macOS 上使用 `⌘` 替代 `Ctrl`，例如 `⌘B` 粗体、`⌘I` 斜体、`⌘K` 链接、`⌘⇧H` 一级标题等；工具栏提示也会显示为 `⌘`。
