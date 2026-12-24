# MarkPad

一个面向 macOS 的轻量 Markdown 编辑器，原生 Swift + WKWebView 外壳，所见即所得编辑体验。

## 功能

- 所见即所得编辑，支持标题、列表、引用、代码块、表格、分割线、链接与图片
- 正文上方的文章总标题区，保存时写入文件首行的 `# 标题`
- 工具栏：打开 / 保存、字体与字号（Word 式中文号数）、粗体斜体删除线、列表、引用、代码块、插入图片与表格
- 左侧边栏：文件树 + 大纲导航
  - 分组即磁盘子文件夹，支持新建、重命名、删除、拖拽移动
  - 根目录笔记自动归入「未分组」
  - 右键菜单支持剪切、复制、粘贴、复制为副本
- Markdown 源码模式一键切换
- 复制为公众号富文本（内联样式，可直接粘贴到公众号编辑器）
- 自动保存（间隔可调，单位分钟），可选保留最近 3 份 `.bak` 轮转备份
- 设置面板：界面字体、夜间模式、是否显示文件扩展名、自动保存开关与间隔
- 退出或关窗前统一提示保存

## 系统要求

- macOS 12 及以上（Apple Silicon）
- Windows 10 / 11（x64，见下方 Windows 版）
- 从源码构建 macOS 版需要 Xcode 命令行工具（`swiftc`）

## 构建（macOS）

```bash
bash build.sh
```

产物在 `build/MarkPad.app`，安装：

```bash
cp -R build/MarkPad.app /Applications/
```

首次从命令行构建的版本是 ad-hoc 签名，若系统提示"无法验证开发者"，在应用图标上右键 → 打开 即可。

## Windows 版

`windows/` 目录是 Electron 版，复用同一套前端，功能与 macOS 版对齐。

```bash
cd windows
npm install
npm start          # 开发模式运行
npm run dist:win   # 打包 exe（建议在 Windows 或 CI 上执行）
```

推送 `v*` 标签或手动触发 GitHub Actions 的「Build Windows」工作流，会自动构建
`MarkPad-Setup-<版本>.exe`（安装版）与 `MarkPad-<版本>-portable.exe`（免安装版）。

## 技术说明

- `Sources/`：Swift 宿主（窗口、菜单、文件读写、JS 桥接、右键菜单、备份轮转）
- `Web/`：编辑器前端（`app.js` 负责 Markdown ↔ HTML、目录树、设置；`marked` 解析、`turndown` 反向转换）
- `windows/`：Electron 宿主，用 preload 模拟 WKWebView 的 `webkit.messageHandlers.native` 桥接，前端代码零改动复用
- 本地文件读写全部经由原生层，网页通过 `webkit.messageHandlers.native` 与宿主通信

## 版本

当前版本：0.1

## 许可

[MIT](LICENSE)
