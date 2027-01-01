# 简记（simple_note）

一款**离线优先、无需账号、无服务器**的 Markdown 笔记应用，支持 **Android / Windows / macOS** 三端，基于 Flutter 3.0.x（Dart 2.17）构建。

当前版本：**1.26.8（versionCode 42）** · 仓库：<https://github.com/ew010/Note1>

所有笔记默认保存在本机 SQLite 数据库中；只有当你主动使用「翻译」或「导入公众号文章」时才会发起网络请求。

---

## 目录

- [核心特性](#核心特性)
- [功能详解](#功能详解)
  - [笔记与文件夹](#笔记与文件夹)
  - [多标签页](#多标签页)
  - [笔记格式与只读预览](#笔记格式与只读预览)
  - [Markdown 格式化与快捷键](#markdown-格式化与快捷键)
  - [文档目录与跳转](#文档目录与跳转)
  - [插入与渲染图片](#插入与渲染图片)
  - [字号与主题](#字号与主题)
  - [笔记上锁与解锁密码](#笔记上锁与解锁密码)
  - [导入](#导入)
  - [翻译](#翻译)
  - [导出与备份](#导出与备份)
- [界面布局与菜单](#界面布局与菜单)
- [数据存储与性能设计](#数据存储与性能设计)
- [工程目录结构](#工程目录结构)
- [主要依赖](#主要依赖)
- [环境要求与本地开发](#环境要求与本地开发)
- [构建与发布](#构建与发布)
- [GitHub Actions](#github-actions)
- [安全与隐私](#安全与隐私)
- [已知限制](#已知限制)
- [测试](#测试)

---

## 核心特性

| 类别 | 能力 |
| --- | --- |
| 基础整理 | 文件夹新建/重命名/删除、未归档区、按更新时间倒序、标题与正文全文搜索 |
| 多标签 | 顶部标签栏同时打开多篇笔记，点击切换、单独关闭，标题随编辑实时更新 |
| 编辑体验 | 新建笔记时选择 **Markdown 格式**（源码编辑）或 **富文本格式**（连续画布 HTML 所见即所得编辑），创建后格式锁定；只读即所见即所得预览 |
| 长文支持 | 自动提取 `#`～`######` 文档目录并跳转；分段懒加载、防抖保存、SQLite 增量写入 |
| 多媒体 | **仅富文本格式可插入与粘贴图片**：一次选择多张或直接 `Ctrl+V` / `⌘+V` 粘贴剪贴板图片，图片自动独占一行，按原图宽高比等比清晰显示（横图竖图均不变形）；支持本地 / 网络 / `data:` 图片渲染，导出时自动打包 |
| 行内样式 | 富文本支持选区设置**字体颜色**（12 色预设 + 自定义 HEX）、**字号**、粗体、斜体、下划线、删除线与行内代码，真实 `TextSpan` 立即渲染并以 HTML 持久化 |
| 外观 | 跟随系统 / 浅色 / 深色 / 纯黑「黑暗模式」；正文字号 80%～160% 无级调节并持久化 |
| 隐私 | 单篇笔记上锁，解锁密码采用随机盐 + 12000 轮 HMAC-SHA256 迭代存储 |
| 导入 | `.md` / `.markdown` 批量导入、公众号文章链接导入、完整备份（JSON / ZIP）恢复 |
| 翻译 | 谷歌翻译，支持 9 种目标语言、长文分块、自动重试、系统/自定义代理、暂停与断点续翻 |
| 导出 | 单篇 Markdown（含图片 ZIP）、文件夹 Markdown ZIP、完整备份（JSON / ZIP） |
| 存储 | SQLite（WAL 模式）+ 元数据缓存 + SQL 侧搜索，旧版 SharedPreferences 数据自动迁移 |
| 平台 | Android APK、Windows x64 免安装便携包、macOS 应用；CI 自动构建 |

---

## 功能详解

### 笔记与文件夹

- 侧栏固定提供「**全部笔记**」「**未归档**」两个视图，以及用户创建的文件夹，每项右侧显示笔记数量；文件夹支持新建、重命名、删除。
- 删除文件夹**不会删除其中的笔记**，这些笔记会移动到「未归档」。
- 笔记列表按 `updatedAt` 倒序排列，每条显示标题、140 字摘要、所属文件夹、更新时间，以及上锁 / 只读标记；列表项菜单支持「上锁 / 取消上锁」「只读 / 编辑」「导出 Markdown」「删除笔记」。
- 搜索框同时匹配标题与正文；上锁笔记**只匹配标题**，避免泄露正文；搜索词中的 `%`、`_`、`\` 会被转义为普通字符，不会误当作 SQL 通配符。
- 长文摘要与列表预览在 SQLite 侧截取前 200 字符，不把整篇正文读入内存。

### 多标签页

- 从列表打开笔记会加入顶部标签栏，标签显示上锁图标与标题（过长省略），随编辑实时更新。
- 点击标签切换笔记；每个标签右侧的 `×` 可单独关闭，关闭当前标签会自动切到相邻标签，关闭最后一个标签回到列表。
- 点击「返回列表」**保留标签栏**，再次打开笔记可直接切回之前打开的标签。
- 切换标签或离开笔记时，`NoteEditor.dispose()` 会把尚未落盘的修改立即写回数据库，避免丢内容。
- 最多同时打开 **12 个标签**，超出时自动关闭最早打开的标签；标签栏支持横向滚动。
- 离开笔记页后，上锁笔记的临时解锁状态会清空，重新打开需要再次验证密码。

### 笔记格式与只读预览

- **笔记默认只读**（`isReadOnly = true`）。只读状态下所见即所得渲染，不提供"阅读模式"切换按钮。
- 每篇笔记拥有独立的格式字段 `format`（`markdown` / `rich`），**在新建笔记时从弹窗选定，创建后不可更改**，随笔记持久化；旧笔记与旧备份自动按 Markdown 处理。
- **Markdown 格式**：只读时由 `flutter_markdown` 渲染，点击「编辑」进入 Markdown 源码编辑模式，显示源码格式工具栏与快捷键；**不支持插入图片**。
- **富文本格式**：正文以 HTML 存储（`<p>`、`<h1>`~`<h3>`、`<ul>`、`<ol>`、`<blockquote>`、`<pre>`、`<hr>`、`<img>` 与 `<span style="color:...; font-size:...">`）。只读与编辑共用**单一连续画布**（整篇只有一个输入框，不再按段落拆成多个输入框）；工具栏提供当前行块格式切换（正文/三级标题/无序与有序列表/引用/代码块）、粗体、斜体、下划线、删除线、**字体颜色**、**字号**、**插入图片**与**粘贴图片**。列表/引用回车自动续前缀，图片以 112×68 有界紧凑缩略图通过 `WidgetSpan` 内联在正文流中（`BoxFit.contain` 完整显示，不向上溢出遮挡工具栏）。
- 选中文字后点击「字体颜色」可选择 12 种预设色或输入 `#RRGGBB` / `#RGB` / `#RRGGBBAA` / 颜色名，点击「清除颜色」恢复默认；点击「字号」可选择 12～28 px 或恢复默认。样式通过 `RichTextEditingController.buildTextSpan` 直接渲染为彩色/不同字号的 `TextSpan`，并序列化为 HTML 持久化。
- **长文输入性能**：行起点、行格式、样式与图片索引均缓存并按二分/归并扫描，连续相同格式的行合并为单个 `TextSpan`，样式对象复用；内联图片只限制解码宽度、由 Skia 按原比例推导高度并缓存 `data:` 图片；软键盘弹出时由 `adjustResize` 统一避让一次，自动收起外层 AppBar 与装饰条但保持输入框不卸载，并按手机真实可用高度计算正文区，避免 Android 9 上键盘弹不出或遮挡正文。
- 搜索与列表摘要读取 SQLite 的 `plain_text` 列（富文本正文自动提取纯文本），不会命中 HTML 标签与样式属性；目录从 HTML 标题提取；翻译、备份与图片 ZIP 打包同样兼容。
- **富文本导出**：单篇「导出 Markdown」与「导出当前文件夹 Markdown」点击后弹出格式选择，支持三种方式：
  1. **Markdown（保留颜色与字号）**：标题 `#`~`###`、列表 `-`/`1.`、引用 `>`、代码围栏、粗斜体/删除线，颜色与字号以 `<span style="...">` 内联保留，正文中间的内联图片转为 `![alt](images/...)`；
  2. **Markdown（纯文本样式）**：忽略颜色与字号，仅保留通用 Markdown 语法，便于纯文本编辑器阅读；
  3. **HTML 文件（完整富文本）**：导出独立 `.html`，完整保留彩色排版、字号与内联图片，请用浏览器打开。
  选中格式后，若正文引用了本地图片则自动导出为 ZIP（`.zip` 内含 `.md`/`.html` + `images/`，解压后打开其中的笔记文件）；HTML 文件统一写入 UTF-8 BOM 并声明 `<meta charset="utf-8">`，ZIP 中央目录补齐 UTF-8 文件名标志位，避免 Windows 解压器与记事本按 GBK 误读中文。完整备份 JSON/ZIP 则原样保留 HTML 与 `format` 字段，可无损还原。
- 两种模式共用同一份标题栏：左侧为返回按钮（窄屏/平板显示）与文件夹归属下拉，右侧仅保留「编辑 / 完成编辑」「文档目录」和右上角三点菜单。
- 编辑器底部状态栏显示「自动保存到本机」和当前字数；Markdown 源码模式超过 **3 万字**时额外提示「大文档源码编辑可能较慢」，富文本编辑器整篇使用单个可滚动 `TextField`，无需多块控制器。

### Markdown 格式化与快捷键

编辑模式下提供可横向滚动的格式工具栏，并支持 Windows/Linux 的 `Ctrl` 与 macOS 的 `⌘` 两套快捷键（macOS 上工具提示会自动把 `Ctrl` 显示为 `⌘`）：

| 格式 | Windows / Linux | macOS | 说明 |
| --- | --- | --- | --- |
| 粗体 | `Ctrl+B` | `⌘+B` | `**文本**`，再次执行取消格式 |
| 斜体 | `Ctrl+I` | `⌘+I` | `*文本*` |
| 删除线 | `Ctrl+Shift+X` | `⌘+Shift+X` | `~~文本~~` |
| 行内代码 | `Ctrl+E` | `⌘+E` | 单反引号包裹代码 |
| 链接 | `Ctrl+K` | `⌘+K` | `[文字](https://)`，自动选中链接文字/URL |
| 一级标题 | `Ctrl+Shift+H` | `⌘+Shift+H` | `# 标题` |
| 二级标题 | `Ctrl+Alt+2` | `⌘+Alt+2` | `## 标题` |
| 三级标题 | `Ctrl+Alt+3` | `⌘+Alt+3` | `### 标题` |
| 无序列表 | `Ctrl+Shift+L` | `⌘+Shift+L` | `- 项目` |
| 有序列表 | `Ctrl+Shift+O` | `⌘+Shift+O` | `1. 项目` |
| 引用 | `Ctrl+Shift+Q` | `⌘+Shift+Q` | `> 引用` |
| 代码块 | `Ctrl+Shift+C` | `⌘+Shift+C` | 三反引号围栏代码块 |

行内格式与行前缀格式均支持**再次执行取消格式**，且保留选区外的正文。以上快捷键仅用于 Markdown 源码模式；富文本模式使用其独立工具栏设置行内样式。「插入图片」与「粘贴图片」按钮**仅出现在富文本格式**的编辑工具栏中，Markdown 格式不提供该入口。

### 文档目录与跳转

- 自动解析正文中 `#`～`######` 标题，按缩进层级展示；**忽略 fenced 代码块（三反引号 / 三波浪线围栏）内以 `#` 开头的行**。
- 宽屏（≥ 1000px）点击「文档目录」在编辑区右侧展开 260px 目录面板；窄屏以底部弹窗展示，点击标题后自动关闭弹窗并跳转。
- 只读模式下先确保目标标题所在分段已加载，再滚动到对应位置；Markdown 源码编辑模式下按标题的 UTF-16 字符偏移用 `TextPainter` 计算精确行位置并平滑滚动；富文本连续画布模式下按标题字符偏移定位并滚动到对应标题。
- 目录面板提供「回到顶部」，跳转时高亮当前标题。

### 插入与渲染图片

- **只有富文本格式可以插入与粘贴图片**：新建富文本格式笔记并进入编辑后，点击工具栏「插入图片」可一次选择多张本地图片；也可以直接按 `Ctrl+V` / `⌘+V` 或点击「粘贴图片」把剪贴板中的截图/图片粘贴进正文。Markdown 格式不显示这些按钮，调用插入时也会拒绝并提示「仅富文本格式支持插入图片」。图片保存到应用文档目录 `note_images/`，文件名形如 `img_<微秒时间戳>_<随机6位>.<扩展名>`，正文光标处插入相对引用并以内联图片形式直接渲染：
  ```html
  <img src="images/img_1720000000000000_3fa2c1.png" alt="图片">
  ```
- 剪贴板图片读取：Windows / macOS / Linux / iOS 使用 `pasteboard` 插件，Android 在 `MainActivity.kt` 中注册同名 `pasteboard` MethodChannel 读取 `ClipboardManager.primaryClip`；剪贴板无图片时自动回退为纯文本粘贴。
- 单张图片上限 **20 MB**，超出或读取失败的图片会被跳过并提示；多张图片依次插入当前光标处，点击图片右上角的关闭按钮即可移除引用，引用清零后对应文件会在删除笔记或图片清理时回收。
- 只读预览支持三类图片来源：
  - 本地图片：`images/...`、`note_images/...`、相对文件名、`file://`、绝对路径；
  - 网络图片：`http://` / `https://`；
  - `data:` URI（含 base64）。
  - 图片地址中的 `#imgIndex=...` 片段会自动剥离；缺失或加载失败时显示占位提示，不影响其余正文渲染。
- 导出单篇笔记时，若正文包含本地图片，自动打包为 ZIP（`<笔记名>.md` + `images/`）；无图片时仍导出单个 `.md`。
- 导出文件夹 Markdown ZIP 时包含所有被引用且存在的本地图片；完整备份含图片时导出为 ZIP（`backup.json` + `images/`），不含图片时仍为旧版 JSON。
- 导入备份同时兼容 `.json` 与 `.zip`，会恢复 `images/` 中的图片；删除笔记后立即清理不再被任何笔记引用的本地图片。

### 字号与主题

- 字号倍率范围 **80% ～ 160%**，按 `0.05` 步进对齐（即 5% 一档），默认 `100%`；提供「小 85% / 标准 100% / 大 115% / 特大 130%」快捷档位。
- 「字体大小」弹窗是独立 `StatefulWidget`，包含滑块、`A-` / `A+`、快捷档位、实时预览与「恢复默认」；修改立即作用于正文与 Markdown 样式表，并持久化到 `SharedPreferences`（`app_font_scale`）。
- 四种主题模式：**跟随系统 / 浅色模式 / 深色模式 / 黑暗模式**。黑暗模式使用纯黑背景与低对比度分隔线，适合 OLED 屏幕；偏好持久化到 `app_theme_mode`。

### 笔记上锁与解锁密码

- 全局设置一个解锁密码（4～32 个字符），菜单入口为「解锁密码」/「修改解锁密码」；**忘记密码无法找回或绕过**。
- 密码存储格式：`v1$<迭代轮数>$<base64url盐>$<base64url哈希>`，使用 16 字节 `Random.secure()` 随机盐与 **12000 轮 HMAC-SHA256** 迭代，校验使用常量时间比较。
- 对单篇笔记点击「上锁」后：打开、导出、删除、导出整夹备份、导出文件夹 Markdown 等操作均需输入密码；搜索时只匹配标题，列表摘要显示「已上锁 · 输入密码后查看」。
- 已解锁笔记顶部显示「已解锁查看，离开笔记后将自动重新上锁」提示；修改密码后已打开的笔记会重新上锁。

### 导入

| 入口 | 支持内容 | 说明 |
| --- | --- | --- |
| 导入 Markdown | `.md` / `.markdown`（可多选） | 自动识别 YAML front matter 的 `title`、首个一级标题、文件名作为笔记标题，并去除重复的一级标题行；UTF-8 解码容错 |
| 导入公众号文章 | `mp.weixin.qq.com` 文章链接 | 可从整段微信分享文案中提取链接；支持不带协议头的裸链；抓取后解析为 Markdown 并附来源引用块 |
| 导入备份 | `.json` / `.zip` | 提供「合并导入」（保留现有数据，文件夹与笔记作为副本新增）与「替换导入」（清空当前数据后重建） |

公众号解析针对公众号排版做了专门处理：
- 正文定位 `#js_content` / `.rich_media_content`，提取 `#activity-name`、`#js_name`、`#publish_time` 等元数据；
- 图片读取 `data-src`，过滤微信特有标签与装饰性细线图片（转为 `---`），清理 `#imgIndex` 片段；
- 支持多层 `span / em / strong` 嵌套的章节号与标题识别，合并为标准 `##` 标题，避免生成 `***-******01******-***` 之类的异常标记，并防止正文加粗段落被误判为标题。

> 目前**仅支持微信公众号链接**，不支持通用网页链接。

### 翻译

- 入口：笔记页三点菜单 →「翻译」。使用谷歌翻译非官方接口 `translate.googleapis.com/translate_a/single`（`client=gtx`，自动检测源语言），**不是官方 Cloud Translation API**，需要当前网络可访问 Google 服务。
- 支持 9 种目标语言：简体中文、繁體中文、English、日本語、한국어、Français、Deutsch、Español、Русский；根据正文中文占比自动推荐目标语言（中文内容默认译为英文，其他默认译为简体中文）。
- 长文按行拆分为约 **1200 字/段**，超长行按标点优先切分，每段单独请求（20 秒超时，超时/连接失败/HTTP 429 自动重试 2 次），保留换行结构，避免单个 GET 请求过长或卡死。
- **代理支持**：Windows / macOS / Android 的 Dart HTTP 客户端默认不读取系统代理，翻译弹窗提供「代理设置」，可填写 HTTP 代理（如 `127.0.0.1:7890`，留空则自动读取 Windows 系统代理或 `HTTPS_PROXY` 等环境变量）并持久化；遇到谷歌 302 验证跳转时会明确提示「触发访问验证」。
- **暂停与断点续翻**：可随时点击「暂停翻译」，实时查看已译内容；进度（已完成段数、已译文本、检测语言、原文 SHA-256 指纹）保存到 `SharedPreferences`（`translation_checkpoint_<noteId>`），关闭 App 后仍可继续。原文或目标语言变化后旧断点自动失效，也可手动「放弃断点，重新开始」。
- 译文可**另存为新笔记**（标题追加「（译文）」，只读状态下只能选此项）或**替换当前正文**（仅编辑模式下可选）。

### 导出与备份

| 操作 | 产物 | 图片处理 |
| --- | --- | --- |
| 导出当前笔记 Markdown | `<笔记名>.md` 或 `<笔记名>.zip` | 含本地图片时打包为 `<笔记名>.md` + `images/` |
| 导出当前文件夹 Markdown | `<文件夹名>_markdown_<时间戳>.zip` | 每个笔记一个 `.md`（重名自动加序号）+ `images/` |
| 导出备份 | `simple_note_backup_<时间戳>.json` 或 `.zip` | 含图片时为 `backup.json` + `images/`；不含图片时仍为紧凑 JSON（`schemaVersion: 3`） |

- 桌面端（Windows / macOS / Linux）通过系统「保存文件」对话框直接落盘；
- 移动端写入临时目录后调用系统分享面板保存或转发；
- 若备份中包含上锁笔记，导出前需输入解锁密码验证。

---

## 界面布局与菜单

根据窗口宽度自适应三种布局：

| 宽度 | 布局 |
| --- | --- |
| ≥ 1000 px | 三栏：侧栏（264px）｜笔记列表（366px）｜编辑器 + 可选文档目录（260px） |
| 720 ～ 999 px | 双栏：侧栏（252px）｜笔记列表或「标签栏 + 编辑器」 |
| < 720 px | 单栏：抽屉侧栏 + 笔记列表或「标签栏 + 编辑器」，列表页有悬浮「新建笔记」按钮 |

菜单按场景分离，避免重复的三点菜单：

- **列表页（未打开笔记）**：AppBar 显示夜间模式、解锁密码和三点菜单（导入 Markdown / 导入公众号文章 / 导入备份 / 导出备份 / 导出当前文件夹 Markdown）；侧栏底部也提供对应入口。
- **笔记页**：标题栏仅保留「编辑 / 完成编辑」「文档目录」与一个三点菜单，内容包括：上锁 / 取消上锁、字体大小、导出 Markdown、翻译、删除笔记、夜间模式、解锁密码。全局导入/备份、文件夹导出与格式切换项不出现在笔记页。

---

## 数据存储与性能设计

### SQLite 结构

数据库文件：`应用文档目录/simple_note.sqlite`，启用 `PRAGMA journal_mode = WAL`。

Android 端在 `android/app/src/main/jniLibs/` 随包提供 `arm64-v8a`、`armeabi-v7a`、`x86_64` 三种架构的 `libsqlite3.so`（SQLite 3.38.3），不依赖系统开放私有原生库，兼容 Android 9 及限制更严格的定制系统；最低支持 Android 4.1（API 16）。

| 表 | 字段 | 说明 |
| --- | --- | --- |
| `meta` | `key`, `value` | 记录 `legacy_migrated` 迁移标记 |
| `folders` | `id`, `name`, `created_at` | 文件夹 |
| `notes` | `id`, `title`, `content`, `folder_id`, `is_read_only`, `is_locked`, `format`, `created_at`, `updated_at` | 笔记正文、状态与编辑格式（`markdown` / `rich`） |

索引：`idx_notes_updated(updated_at DESC)`、`idx_notes_folder_updated(folder_id, updated_at DESC)`、`idx_notes_title(title)`。

### 旧数据迁移

- 首次启动检查 `meta.legacy_migrated`；若未迁移，读取旧版 `SharedPreferences` 键 `simple_note_database_v1`，在单个事务内写入 SQLite，**迁移成功后才删除旧键**。
- 若旧数据损坏则保留旧键并初始化示例笔记（「欢迎使用简记」「记录一个新想法」），不会静默覆盖用户数据。
- 升级到含双模式的版本时，`_ensureFormatColumn` 会检查 `PRAGMA table_info(notes)` 并为旧表补齐 `format TEXT NOT NULL DEFAULT 'markdown'`，无需手动迁移；旧笔记全部默认为 Markdown 格式。
- 备份导入/导出仍使用原有 JSON 结构（当前 `schemaVersion: 3`，含 `format`、`exportedAt`），完全兼容旧版备份；旧备份缺少 `format` 时读为 Markdown。

### 性能策略

- **增量写入**：每次保存只执行单条 `UPDATE notes SET ...`，不再整库 JSON 编码与整文件重写；编辑输入防抖 350ms，切换标签或退出编辑时立即落盘。
- **轻量元数据缓存**：`NoteMeta` 仅保存 id、标题、文件夹、只读/上锁标记、时间戳和 200 字预览；正文通过 `noteById(id)` 按需读取，列表摘要再截断为 140 字。
- **SQL 侧搜索**：`LIKE ... ESCAPE '\'` 在 SQLite C 层扫描，不把正文复制到 Dart 内存；上锁笔记通过 `is_locked = 0` 条件排除正文匹配。
- **大文档渲染**：`MarkdownPreview` 按标题/空行拆成约 6000 字一段（不切断代码块），首屏加载 5 段，滚动接近底部或点击「继续加载剩余内容」再加载 4 段；标题提取与字数统计防抖 220ms。
- **图片与数据库分离**：图片以文件形式保存在 `note_images/`，数据库仅存相对路径引用。

其他持久化键（SharedPreferences）：`app_theme_mode`、`app_font_scale`、`simple_note_unlock_password_v1`、`translation_checkpoint_<noteId>`。

---

## 工程目录结构

```
simple_note/
├── lib/
│   ├── main.dart                 应用入口、主题/字号状态、HomePage、NoteEditor、快捷键与标签栏
│   ├── models.dart               Note / NoteFolder / NoteDatabase 模型与 JSON 序列化
│   ├── storage.dart              SQLite 持久化、旧数据迁移、元数据缓存与 SQL 搜索
│   ├── markdown_preview.dart     Markdown 样式表、分段懒加载预览、NoteImage 渲染组件
│   ├── markdown_format.dart      MarkdownFormat 枚举与格式化/取消格式化操作
│   ├── markdown_import.dart      .md 文件选择、front matter 与标题解析
│   ├── document_outline.dart     文档目录标题提取（忽略代码块）
│   ├── note_format.dart          Markdown / 富文本格式枚举与能力声明
│   ├── note_images.dart          图片保存、引用解析、插入、备份恢复与无用图片清理
│   ├── rich_html.dart            富文本 HTML 块模型、解析/序列化、纯文本与图片引用提取
│   ├── rich_document.dart        连续画布文档模型、HTML↔连续文本、样式/图片/行格式偏移同步
│   ├── rich_text_editor.dart     富文本编辑器、行内样式控制器与剪贴板图片粘贴
│   ├── export_service.dart       单篇/文件夹/完整备份导出、ZIP 打包与导入解析
│   ├── security.dart             解锁密码哈希与设置/解锁弹窗
│   ├── theme.dart                AppThemeMode、AppPalette 与主题持久化
│   ├── font_scale.dart           字号范围、步进、预设与偏好
│   ├── font_scale_dialog.dart    字号调节弹窗（滑块、A-/A+、实时预览）
│   ├── translation_service.dart  谷歌翻译请求、分块、语言列表与指纹
│   ├── translation_dialog.dart   翻译弹窗、暂停、断点续翻与译文保存
│   ├── translation_checkpoint.dart 翻译断点模型与本地存储
│   ├── translation_proxy.dart    系统/自定义代理检测与翻译 HTTP 客户端
│   ├── wechat_import.dart        公众号链接提取、HTML 抓取与 Markdown 转换
│   └── wechat_import_dialog.dart 公众号导入弹窗
├── test/
│   └── widget_test.dart          62 项单元与 Widget 测试
├── android/                      Android 工程（包名 com.localnote.simple_note，INTERNET 权限）
├── windows/                      Windows 工程（含 runner/sqlite3.dll 与 CMake 安装规则）
├── macos/                        macOS 工程（Podfile、entitlements、构建脚本）
├── .github/workflows/build.yml   CI 测试、三端构建与 Release 发布
├── pubspec.yaml                  依赖与版本定义
└── README.md                     本文档
```

---

## 主要依赖

| 包 | 版本 | 用途 |
| --- | --- | --- |
| `flutter_markdown` | `0.6.14` | Markdown 所见即所得渲染与 `imageBuilder` |
| `sqlite3` | `1.8.0` | 纯 Dart FFI 访问 SQLite，三端共用，无需原生插件注册 |
| `shared_preferences` | `^2.0.15` | 主题、字号、解锁密码、翻译断点与旧版迁移读取 |
| `file_picker` | `^5.2.5` | 选择图片、Markdown、备份文件与桌面保存对话框 |
| `path_provider` | `^2.0.11` | 定位应用文档目录与临时目录 |
| `share_plus` | `^4.5.3` | 移动端导出文件分享 |
| `http` | `^0.13.5` | 公众号抓取与谷歌翻译请求 |
| `html` | `^0.15.0` | 公众号与富文本 HTML DOM 解析 |
| `pasteboard` | `0.2.0` | 桌面 / iOS 剪贴板图片读取（Android 由原生 MethodChannel 实现） |
| `archive` | `3.1.11` | Markdown / 图片 / 备份 ZIP 打包与解包 |
| `crypto` | `^3.0.2` | HMAC-SHA256 密码哈希与译文来源指纹 |
| `uuid` | `^3.0.7` | 笔记与文件夹 ID |
| `path` | `1.8.1` | 跨平台路径拼接 |

---

## 环境要求与本地开发

- **Flutter**：`3.0.x`（Dart SDK `>=2.17.0 <3.0.0`）；CI 中分析与 Android/macOS 固定为 `3.0.0`，Windows 任务单独使用 `3.7.12`（兼容新版 runner 的 Visual Studio 2022）。
- **Android**：Android SDK + JDK 11。
- **Windows**：Windows 10/11 x64 + Visual Studio 2022「使用 C++ 的桌面开发」工作负载。
- **macOS**：macOS + Xcode + CocoaPods。

```bash
flutter pub get
flutter analyze
flutter test
```

---

## 构建与发布

### Android

```bash
flutter build apk --release --no-tree-shake-icons
# 产物：build/app/outputs/flutter-apk/app-release.apk
```

### Windows

```bash
flutter build windows --release
# 产物：build/windows/runner/Release/（含 简记.exe 与 sqlite3.dll）
```

Windows 系统不自带 `sqlite3.dll`，仓库已随附 `windows/runner/sqlite3.dll`（SQLite 3.55.0），`windows/CMakeLists.txt` 会在构建时复制到产物目录。分发时需保留整个 `Release` 目录中的 `data/`、`flutter_windows.dll`、`sqlite3.dll` 与插件 DLL。

### macOS

```bash
bash macos/build_macos.sh
# 产物：dist/简记_macOS.zip
```

也可直接执行 `flutter build macos --release`。`macos/Runner/Configs/AppInfo.xcconfig` 中产品名为「简记」、Bundle ID 为 `com.localnote.simple_note`；`MainFlutterWindow.swift` 设置初始窗口 1120×740、最小 680×540 并居中；entitlements 启用了 App Sandbox、网络客户端与用户选择文件读写权限。

产物为**未签名 `.app`**，首次打开需在「系统设置 → 隐私与安全性」中放行，或在 Finder 中右键选择「打开」。上架或分发给他人需要 Apple Developer 签名与公证。

---

## GitHub Actions

工作流文件：`.github/workflows/build.yml`，Flutter 版本由顶部 `FLUTTER_VERSION` 指定（当前 `3.0.0`），Windows 任务使用 `FLUTTER_WINDOWS_VERSION`（当前 `3.7.12`）。

CI 兼容性处理：

- **Windows**：`windows-latest` 仅预装 Visual Studio 2022，而 Flutter 3.0 的桌面构建只识别 VS 2019，因此 Windows 任务使用支持 VS 2022 的 Flutter 3.7.12（Dart 2.19，与项目代码兼容）；同时因 Flutter 3.7 的 `flutter_test` 要求 `path 1.8.2`（Flutter 3.0 要求 `1.8.1`），且 vswhere 回退逻辑仍可能选中 `Visual Studio 16 2019` 生成器，CI 在构建前仅于临时工作区调整该依赖、将 Flutter 的 VS 最低版本与生成器限制为 17 / VS 2022 并重新编译 `flutter_tools.snapshot`，不改动仓库中的 `pubspec.yaml` / `pubspec.lock` 或本地 SDK。
- **macOS**：Flutter 3.0 生成的 `macos/Podfile` 与 `podhelper.rb` 使用了 Ruby 3.2 已移除的 `File.exists?`；Podfile 顶部已通过 `::File.define_singleton_method` 补齐兼容方法，适配新版 macOS runner 的 Ruby 3.4 / CocoaPods 1.17。

| 触发条件 | 执行内容 |
| --- | --- |
| 推送到 `main` / `master`、Pull Request、手动触发 | 运行 `test`（`flutter analyze` + `flutter test`），通过后并行构建 Android APK、Windows x64 便携包、macOS 应用，上传为 Actions Artifacts |
| 推送 `v*` 标签 | 在上述基础上，把三端产物发布为 GitHub Release（`contents: write`） |

产物名称：`simple-note-android`（`简记.apk`）、`simple-note-windows`（`简记_Windows_x64.zip`）、`simple-note-macos`（`简记_macOS.zip`）。

### 发布新版本

```bash
# 1. 更新 pubspec.yaml 的 version（如 1.26.8+42）
# 2. 同步 README.md 与 windows/runner/Runner.rc 中的版本号
git add -A && git commit -m "发布 v1.26.8"
git tag v1.26.8
git push origin main
git push origin v1.26.8
```

> 如果新版 macOS runner 的 Xcode 与 Flutter 3.0.0 不兼容，可在 workflow 中调整 `FLUTTER_VERSION` 或固定 `macos-latest` 的运行器版本。

---

## 安全与隐私

- **本地存储**：笔记、文件夹、图片、字号、主题、密码哈希均保存在本机，不上传任何服务器，也没有账号体系。
- **密码**：仅保存加盐迭代哈希（12000 轮 HMAC-SHA256），不保存明文；校验使用常量时间比较。该密码属于本地笔记解锁用途，**忘记后无法找回**。
- **联网行为**：仅「翻译」请求 `translate.googleapis.com`，「导入公众号文章」请求 `mp.weixin.qq.com` 及文章中的图片 CDN；Android 清单仅声明 `INTERNET` 权限，macOS 沙盒仅放行网络客户端与用户选择的文件读写。
- **备份**：导出的 JSON / ZIP 为明文，含上锁笔记的内容；请妥善保管备份文件。

---

## 已知限制

1. **链接导入范围**：仅支持微信公众号文章链接（`mp.weixin.qq.com`），不支持通用网页、需登录或 JavaScript 动态渲染的页面；部分公众号图片可能有防盗链，在本机预览或外部 Markdown 编辑器中需要同源 Referer。
2. **翻译依赖网络**：使用非官方谷歌翻译接口，国内网络可能无法直连或被谷歌风控（302 验证）；可在翻译弹窗「代理设置」中填写本机 HTTP 代理，超时/失败时会提示，已翻译的分段会保存为断点供后续重试。
3. **删除不可恢复**：目前删除笔记或文件夹为永久删除，暂无回收站；建议定期导出完整备份。
4. **密码不可找回**：忘记解锁密码后无法打开已上锁笔记，只能通过备份恢复或删除对应笔记。
5. **富文本与 Markdown 不互转**：富文本以 HTML 存储，新建时选定格式后锁定；已创建的富文本笔记不能直接切换为 Markdown 源码格式，需要时可通过「导出 Markdown」另存。超过 3 万字的单篇笔记在 Markdown 源码模式下仍可能卡顿，界面会给出提示。
6. **macOS 签名**：CI 产物为未签名应用，首次打开需手动放行。
7. **Windows 动态库**：需随程序保留 `sqlite3.dll`，否则启动时会报动态库加载失败。

---

## 测试

`test/widget_test.dart` 包含 **62 项**自动化测试，覆盖：

- 文件夹与笔记 CRUD、搜索（含特殊字符与上锁笔记）、旧版 SharedPreferences 数据迁移；
- SQLite 3000 篇笔记批量导入、搜索与增量更新、旧表 `format` 列补齐；
- 新建时 Markdown / 富文本格式选择、格式锁定与持久化、图片插入权限限制、连续画布编辑与内联图片增删；
- HTML 富文本解析/序列化、连续画布 HTML 往返、选区字体颜色与字号覆盖默认样式、清除颜色、中文 IME 组合与上屏、剪贴板图片粘贴写库、空块不显示占位灰字；
- 只读/编辑模式切换、Markdown 格式化与快捷键、字号调节与持久化；
- 文档目录解析（忽略代码块）、跳转、分段懒加载；
- 图片引用解析、占位渲染及备份 ZIP 打包/恢复；
- 公众号嵌套样式章节、装饰图片与图片地址转换；
- 翻译分块、暂停/断点续翻、超时重试、代理偏好与 302 风控识别；
- 顶部多标签切换与关闭、窄屏单三点菜单、笔记页菜单项校验。

```bash
flutter analyze
flutter test
```
