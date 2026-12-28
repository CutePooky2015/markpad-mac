import Cocoa
import WebKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler,
                         WKNavigationDelegate, NSWindowDelegate {

    private(set) var window: NSWindow!
    private(set) var webView: WKWebView!

    private var currentURL: URL?
    private var cutURL: URL?
    private var pendingOpenURL: URL?
    private var pageReady = false
    private var isTerminating = false
    private var bypassCloseGuard = false
    private var pendingImageInsert = false
    private var snapshotPath: String?
    private var workspaceURL: URL?
    private let workspaceKey = "MarkPadWorkspacePath"
    private let lastDocumentKey = "MarkPadLastDocumentPath"
    private var backupEnabled = true
    private var lastSelectedText = ""

    // MARK: - 启动

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--snapshot"), args.count > index + 1 {
            snapshotPath = args[index + 1]
        }
        if let index = args.firstIndex(of: "--open-file"), args.count > index + 1 {
            pendingOpenURL = URL(fileURLWithPath: args[index + 1])
        }
        debugLog("applicationDidFinishLaunching")
        buildWindow()
        debugLog("window built")
        buildWebView()
        debugLog("webview built")
        loadEditorPage()
        debugLog("page loading")
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        guard let first = filenames.first else {
            sender.reply(toOpenOrPrint: .failure)
            return
        }
        let url = URL(fileURLWithPath: first)
        if pageReady {
            requestFlushThen { self.openURL(url) }
        } else {
            pendingOpenURL = url
        }
        sender.reply(toOpenOrPrint: .success)
    }

    private func buildWindow() {
        let rect = NSRect(x: 0, y: 0, width: 1120, height: 790)
        window = NSWindow(contentRect: rect,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered,
                          defer: false)
        window.title = "MarkPad"
        window.minSize = NSSize(width: 640, height: 440)
        window.center()
        window.setFrameAutosaveName("MarkPadMainWindow")
        window.tabbingMode = .disallowed
        window.delegate = self
    }

    private func buildWebView() {
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "native")
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        webView = MarkPadWebView(frame: window.contentView!.bounds, configuration: config)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        window.contentView?.addSubview(webView)
        window.makeKeyAndOrderFront(nil)
        debugLog("webview ready")
    }

    private func debugLog(_ message: String) {
        guard snapshotPath != nil else { return }
        let url = URL(fileURLWithPath: "/tmp/markpad-debug.log")
        let line = "\(Date().timeIntervalSince1970) \(message)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            handle.closeFile()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private var webRoot: URL {
        if let bundled = Bundle.main.url(forResource: "Web", withExtension: nil) {
            return bundled
        }
        let sourceDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        return sourceDir.deletingLastPathComponent().appendingPathComponent("Web")
    }

    private func loadEditorPage() {
        let index = webRoot.appendingPathComponent("index.html")
        webView.loadFileURL(index, allowingReadAccessTo: webRoot)
    }

    // MARK: - 与网页通信

    private func send(_ event: String, _ payload: [String: Any] = [:]) {
        guard pageReady else { return }
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        var json = String(data: data, encoding: .utf8) ?? "{}"
        json = json.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
                   .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        webView.evaluateJavaScript("window.MarkPad && window.MarkPad.\(event) && window.MarkPad.\(event)(\(json))")
    }

    /// 取回网页里当前的 Markdown 内容（异步）
    private func requestMarkdown(_ completion: @escaping (String) -> Void) {
        guard pageReady else { completion(""); return }
        webView.evaluateJavaScript("window.MarkPad ? window.MarkPad.serialize() : ''") { result, _ in
            completion((result as? String) ?? "")
        }
    }

    /// 先把未落盘的内容写回当前文件，再继续
    private func requestFlushThen(_ next: @escaping () -> Void) {
        requestMarkdown { [weak self] markdown in
            guard let self else { return }
            if let url = self.currentURL, !markdown.isEmpty {
                try? self.writeDocument(markdown, to: url)
            }
            next()
        }
    }

    func userContentController(_ userContentController: WKUserContentController,
                              didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let cmd = body["cmd"] as? String else { return }

        switch cmd {
        case "ready":
            pageReady = true
            send("hostInfo", ["version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"])
            restoreWorkspace()
            if let url = pendingOpenURL {
                pendingOpenURL = nil
                openURL(url)
            } else {
                restoreLastDocument()
            }
        case "state":
            if let dirty = body["dirty"] as? Bool {
                window.isDocumentEdited = dirty
            }
        case "save":
            performSave(markdown: body["markdown"] as? String ?? "", forcePanel: false)
        case "saveAs":
            performSave(markdown: body["markdown"] as? String ?? "", forcePanel: true)
        case "open":
            requestFlushThen { self.presentOpenPanel() }
        case "new":
            requestFlushThen { self.startNewDocument() }
        case "exportHTML":
            exportHTML(html: body["html"] as? String ?? "",
                       suggestedName: body["name"] as? String ?? "未命名")
        case "copyWeChat":
            copyRichText(html: body["html"] as? String ?? "",
                         plain: body["plain"] as? String ?? "")
        case "pickImage":
            pickImage()
        case "chooseFolder":
            chooseWorkspace()
        case "refreshTree":
            sendWorkspace()
        case "openPath":
            if let path = body["path"] as? String {
                let url = URL(fileURLWithPath: path)
                requestFlushThen { self.openURL(url) }
            }
        case "createFile":
            let rawDir = body["dir"] as? String ?? ""
            let name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if rawDir.isEmpty {
                if let ws = workspaceURL {
                    createFile(in: ws, name: name)
                } else {
                    startNewUntitled(name: name)
                }
            } else {
                createFile(in: URL(fileURLWithPath: rawDir), name: name)
            }
        case "flush":
            requestFlushThen {}
        case "notice":
            showNotice(body["text"] as? String ?? "")
        case "settings":
            if let backup = body["backup"] as? Bool { backupEnabled = backup }
        case "theme":
            let dark = body["dark"] as? Bool ?? false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        case "contextMenu":
            showContextMenu(body)
        case "createFolder":
            if let dir = body["dir"] as? String, let name = body["name"] as? String {
                createFolder(in: URL(fileURLWithPath: dir), name: name)
            }
        case "rename":
            if let path = body["path"] as? String, let value = body["value"] as? String {
                renameItem(at: URL(fileURLWithPath: path),
                           to: value,
                           isDir: body["isDir"] as? Bool ?? false)
            }
        case "moveFile":
            if let from = body["from"] as? String, let toDir = body["toDir"] as? String {
                moveFile(from: URL(fileURLWithPath: from), toDir: URL(fileURLWithPath: toDir))
            }
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
        debugLog("didFinish")
        send("hostInfo", ["version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"])
        if let url = pendingOpenURL {
            pendingOpenURL = nil
            openURL(url)
        }
        if snapshotPath != nil {
            if CommandLine.arguments.contains("--demo") {
                send("openDocument", [
                    "name": "演示文档.md",
                    "path": "",
                    "content": Self.demoMarkdown,
                    "format": "markdown",
                    "saved": true,
                    "images": []
                ])
            }
            if CommandLine.arguments.contains("--source") {
                webView.evaluateJavaScript("window.MarkPad && MarkPad.exec('toggleSource')")
            }
            if let index = CommandLine.arguments.firstIndex(of: "--eval"),
               CommandLine.arguments.count > index + 1 {
                webView.evaluateJavaScript(CommandLine.arguments[index + 1])
            }
            captureSnapshot()
        }
    }

    /// 开发用：把窗口内容截成 PNG 后退出
    private func captureSnapshot() {
        guard let path = snapshotPath else { return }
        let args = CommandLine.arguments
        if args.contains("--dark") {
            window.appearance = NSAppearance(named: .darkAqua)
        }
        if args.contains("--scroll") {
            webView.evaluateJavaScript("document.getElementById('canvas').scrollTop = 640; true")
        }
        debugLog("captureSnapshot scheduled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            self.webView.takeSnapshot(with: WKSnapshotConfiguration()) { image, error in
                self.debugLog("snapshot callback image=\(image != nil) error=\(String(describing: error))")
                if let image = image,
                   let tiff = image.tiffRepresentation,
                   let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                }
                NSApp.terminate(nil)
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        debugLog("didFailProvisional \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        debugLog("didFail \(error.localizedDescription)")
    }

    private static let demoMarkdown = """
    # 写作是与自己的对话

    九月的风穿过窗子，带着一点桂花的味道。我在**午后的光**里写下这段文字，记录下那些微小却真实的瞬间。

    ## 这一周

    - 读完了《瓦尔登湖》的前半本
    - 学会了做番茄牛腩
    - 给阳台的绿萝换了盆

    ## 一点想法

    > 生活不是我们活过的日子，而是我们记住的日子。

    写作的意义，大概就是**把易逝的东西留下来**。

    ### 代码片段

    ```js
    const days = ["周一", "周二"];
    days.forEach(d => console.log(d));
    ```

    | 项目 | 进度 |
    | --- | --- |
    | 读书 | 60% |
    | 写作 | 30% |

    ---

    明天继续。
    """

    // MARK: - 菜单动作

    @objc func newDocument(_ sender: Any?) {
        requestFlushThen { self.startNewDocument() }
    }

    @objc func openDocument(_ sender: Any?) {
        requestFlushThen { self.presentOpenPanel() }
    }

    @objc func saveDocument(_ sender: Any?) {
        requestMarkdown { self.performSave(markdown: $0, forcePanel: false) }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        requestMarkdown { self.performSave(markdown: $0, forcePanel: true) }
    }

    @objc func exportHTML(_ sender: Any?) {
        webView.evaluateJavaScript("window.MarkPad ? JSON.stringify({html: MarkPad.exportHTML(), name: MarkPad.documentName()}) : '{}'") { result, _ in
            guard let raw = result as? String,
                  let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            self.exportHTML(html: obj["html"] as? String ?? "",
                            suggestedName: obj["name"] as? String ?? "未命名")
        }
    }

    @objc func copyForWeChat(_ sender: Any?) {
        webView.evaluateJavaScript("window.MarkPad ? JSON.stringify({html: MarkPad.wechatHTML(), plain: MarkPad.plainText()}) : '{}'") { result, _ in
            guard let raw = result as? String,
                  let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            self.copyRichText(html: obj["html"] as? String ?? "",
                              plain: obj["plain"] as? String ?? "")
        }
    }

    @objc func editorCommand(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? String else { return }
        webView.evaluateJavaScript("window.MarkPad && window.MarkPad.exec('\(command)')")
    }

    // MARK: - 打开

    /// 记住上次编辑的文档，下次启动时自动打开
    private func rememberDocument(_ url: URL?) {
        guard snapshotPath == nil else { return }
        let defaults = UserDefaults.standard
        if let url = url {
            defaults.set(url.path, forKey: lastDocumentKey)
        } else {
            defaults.removeObject(forKey: lastDocumentKey)
        }
    }

    private func restoreLastDocument() {
        guard currentURL == nil else { return }
        guard let path = UserDefaults.standard.string(forKey: lastDocumentKey), !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            UserDefaults.standard.removeObject(forKey: lastDocumentKey)
            return
        }
        openURL(url)
    }

    private func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.message = "选择要打开的文档"
        panel.prompt = "打开"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [
            FileService.markdownType, .plainText, .html, .rtf, .text,
            UTType(filenameExtension: "docx") ?? .data,
            UTType(filenameExtension: "doc") ?? .data,
            UTType(filenameExtension: "odt") ?? .data
        ]
        panel.allowsOtherFileTypes = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            self.openURL(url)
        }
    }

    private func openURL(_ url: URL) {
        do {
            let resolved = url.resolvingSymlinksInPath()
            let doc = try FileService.read(resolved)
            currentURL = doc.editableInPlace ? resolved : nil
            window.representedURL = doc.editableInPlace ? resolved : nil
            rememberDocument(doc.editableInPlace ? resolved : nil)
            updateTitle(name: resolved.lastPathComponent)
            window.isDocumentEdited = false
            let base = resolved.deletingLastPathComponent()
            send("openDocument", [
                "name": resolved.lastPathComponent,
                "path": resolved.path,
                "content": doc.content,
                "format": doc.format.rawValue,
                "saved": doc.editableInPlace,
                "images": FileService.localImages(in: doc.content, base: base, workspaceRoot: workspaceURL)
            ])
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法打开「\(url.lastPathComponent)」"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
    }

    private func startNewDocument() {
        requestMarkdown { [weak self] markdown in
            guard let self else { return }
            let hasContent = !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if hasContent, self.currentURL == nil {
                guard self.presentSavePanel(markdown: markdown, suggestedName: nil) != nil else { return }
            }
            // 新建后先进入命名界面；有工作区时直接在该目录落盘
            self.send("promptCreateFile", ["dir": self.workspaceURL?.path ?? ""])
        }
    }

    /// 没有工作区时，新建一个以指定名称命名的未保存文档
    private func startNewUntitled(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "未命名" : trimmed
        let finalName = base.hasSuffix(".md") ? base : base + ".md"
        currentURL = nil
        window.representedURL = nil
        rememberDocument(nil)
        updateTitle(name: finalName)
        window.isDocumentEdited = false
        send("newDocument", ["name": finalName])
    }

    // MARK: - 保存

    private func performSave(markdown: String, forcePanel: Bool) {
        if !forcePanel, let url = currentURL {
            do {
                try writeDocument(markdown, to: url)
                window.isDocumentEdited = false
                send("saved", ["name": url.lastPathComponent, "path": url.path])
            } catch {
                showNotice("保存失败：\(error.localizedDescription)")
            }
            return
        }
        if let url = presentSavePanel(markdown: markdown, suggestedName: suggestedFileName()) {
            currentURL = url
            window.representedURL = url
            rememberDocument(url)
            updateTitle(name: url.lastPathComponent)
            window.isDocumentEdited = false
            send("saved", ["name": url.lastPathComponent, "path": url.path])
            if pendingImageInsert {
                pendingImageInsert = false
                pickImage()
            }
        }
    }

    private func suggestedFileName() -> String? {
        guard let name = window.title.components(separatedBy: " — ").first, name != "未命名" else { return nil }
        return name
    }

    @discardableResult
    private func presentSavePanel(markdown: String, suggestedName: String?) -> URL? {
        let panel = NSSavePanel()
        panel.message = "保存为 Markdown 文件"
        panel.prompt = "保存"
        panel.allowedContentTypes = [FileService.markdownType]
        panel.nameFieldStringValue = suggestedName ?? defaultFileName()
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try FileService.write(markdown, to: url)
            return url
        } catch {
            showNotice("保存失败：\(error.localizedDescription)")
            return nil
        }
    }

    private func defaultFileName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return "\(formatter.string(from: Date())).md"
    }

    private func updateTitle(name: String) {
        window.title = "\(name) — MarkPad"
    }

    // MARK: - 导出与复制

    private func exportHTML(html: String, suggestedName: String) {
        guard !html.isEmpty else {
            showNotice("当前文档没有可导出的内容。")
            return
        }
        let panel = NSSavePanel()
        panel.message = "导出为 HTML 文件"
        panel.prompt = "导出"
        panel.allowedContentTypes = [.html]
        let base = (suggestedName as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(base).html"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try html.write(to: url, atomically: true, encoding: .utf8)
            showNotice("已导出到 \(url.lastPathComponent)")
        } catch {
            showNotice("导出失败：\(error.localizedDescription)")
        }
    }

    private func copyRichText(html: String, plain: String) {
        guard !html.isEmpty || !plain.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !html.isEmpty {
            pasteboard.setData(html.data(using: .utf8), forType: .html)
        }
        if !plain.isEmpty {
            pasteboard.setString(plain, forType: .string)
        }
        showNotice("已复制，可直接粘贴到公众号编辑器")
    }

    // MARK: - 图片

    private func pickImage() {
        guard currentURL != nil else {
            pendingImageInsert = true
            showNotice("请先保存文档，图片会放在文档旁的 assets 文件夹")
            requestMarkdown { self.performSave(markdown: $0, forcePanel: true) }
            return
        }
        let panel = NSOpenPanel()
        panel.message = "选择要插入的图片"
        panel.prompt = "插入"
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let src = panel.url, let docURL = self.currentURL else { return }
            do {
                let imported = try FileService.importImage(src, beside: docURL)
                self.send("insertImage", [
                    "relative": imported.relative,
                    "dataURI": imported.dataURI,
                    "alt": src.deletingPathExtension().lastPathComponent
                ])
            } catch {
                self.showNotice("插入图片失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 工作区

    private func restoreWorkspace() {
        guard let path = UserDefaults.standard.string(forKey: workspaceKey) else {
            sendWorkspace()
            return
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            sendWorkspace()
            return
        }
        workspaceURL = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        sendWorkspace()
    }

    private func sendWorkspace() {
        guard let workspace = workspaceURL else {
            send("workspace", ["path": "", "name": "", "children": []])
            return
        }
        send("workspace", [
            "path": workspace.path,
            "name": workspace.lastPathComponent,
            "children": FileService.tree(at: workspace)
        ])
    }

    private func chooseWorkspace() {
        let panel = NSOpenPanel()
        panel.message = "选择一个文件夹作为你的写作目录"
        panel.prompt = "使用此文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            let resolved = url.resolvingSymlinksInPath()
            self.workspaceURL = resolved
            UserDefaults.standard.set(resolved.path, forKey: self.workspaceKey)
            self.sendWorkspace()
        }
    }

    private func createFile(in dir: URL, name: String? = nil) {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            // 未带名称时先让网页弹出命名输入框
            send("promptCreateFile", ["dir": dir.path])
            return
        }
        do {
            let url = try FileService.createMarkdownFile(in: dir, preferredName: trimmed)
            openURL(url)
            sendWorkspace()
        } catch {
            showNotice("新建文件失败：\(error.localizedDescription)")
        }
    }

    private func createFolder(in dir: URL, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let target = dir.appendingPathComponent(trimmed, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: target.path) else {
            showNotice("「\(trimmed)」已存在")
            return
        }
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            sendWorkspace()
            showNotice("已创建分组「\(trimmed)」")
        } catch {
            showNotice("新建分组失败：\(error.localizedDescription)")
        }
    }

    /// 跟随主文件一起重命名/移动配套的 .bak1 / .bak2 / .bak3 备份
    private func moveBackups(for oldURL: URL, to newURL: URL, isDir: Bool) {
        if isDir { return }
        let fm = FileManager.default
        for index in 1...3 {
            let oldBackup = oldURL.appendingPathExtension("bak\(index)")
            guard fm.fileExists(atPath: oldBackup.path) else { continue }
            let newBackup = newURL.appendingPathExtension("bak\(index)")
            try? fm.removeItem(at: newBackup)
            try? fm.moveItem(at: oldBackup, to: newBackup)
        }
    }

    private func renameItem(at url: URL, to newName: String, isDir: Bool) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var finalName = trimmed
        let ext = url.pathExtension
        if !isDir, !ext.isEmpty, (trimmed as NSString).pathExtension.isEmpty {
            finalName = trimmed + "." + ext
        }
        let target = url.deletingLastPathComponent().appendingPathComponent(finalName, isDirectory: isDir)
        guard target.path != url.path else { return }
        guard !FileManager.default.fileExists(atPath: target.path) else {
            showNotice("「\(finalName)」已存在")
            return
        }
        do {
            try FileManager.default.moveItem(at: url, to: target)
            moveBackups(for: url, to: target, isDir: isDir)
            if let current = currentURL, current.path == url.path {
                currentURL = target
                window.representedURL = target
                rememberDocument(target)
                updateTitle(name: target.lastPathComponent)
                send("saved", ["name": target.lastPathComponent, "path": target.path])
            }
            sendWorkspace()
            showNotice("已重命名")
        } catch {
            showNotice("重命名失败：\(error.localizedDescription)")
        }
    }

    private func moveFile(from: URL, toDir: URL) {
        let target = toDir.appendingPathComponent(from.lastPathComponent)
        guard target.path != from.path else { return }
        guard !FileManager.default.fileExists(atPath: target.path) else {
            showNotice("目标分组里已有同名文件")
            return
        }
        do {
            try FileManager.default.moveItem(at: from, to: target)
            moveBackups(for: from, to: target, isDir: false)
            if let current = currentURL, current.path == from.path {
                currentURL = target
                window.representedURL = target
                rememberDocument(target)
                updateTitle(name: target.lastPathComponent)
                send("saved", ["name": target.lastPathComponent, "path": target.path])
            }
            sendWorkspace()
            showNotice("已移动到「\(toDir.lastPathComponent)」")
        } catch {
            showNotice("移动失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 写入与备份

    private func writeDocument(_ markdown: String, to url: URL) throws {
        try FileService.write(markdown, to: url, keepBackups: backupEnabled ? 3 : 0)
    }

    // MARK: - 右键菜单

    @objc func openSettingsAction(_ sender: Any?) {
        webView.evaluateJavaScript("window.MarkPad && window.MarkPad.openSettings()")
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func menuItem(_ title: String, _ action: Selector, _ object: Any) -> NSMenuItem {
        let item = menuItem(title, action)
        item.representedObject = object
        return item
    }

    private func showContextMenu(_ body: [String: Any]) {
        let kind = body["kind"] as? String ?? "editor"
        lastSelectedText = body["selectedText"] as? String ?? ""

        let menu = NSMenu()
        menu.autoenablesItems = false

        switch kind {
        case "editor":
            menu.addItem(menuItem("撤销", #selector(contextUndo)))
            menu.addItem(menuItem("重做", #selector(contextRedo)))
            menu.addItem(.separator())
            let cut = menuItem("剪切", #selector(contextCut))
            cut.isEnabled = !lastSelectedText.isEmpty
            menu.addItem(cut)
            let copy = menuItem("拷贝", #selector(contextCopy))
            copy.isEnabled = !lastSelectedText.isEmpty
            menu.addItem(copy)
            menu.addItem(menuItem("粘贴", #selector(contextPaste)))
            let remove = menuItem("删除", #selector(contextDelete))
            remove.isEnabled = !lastSelectedText.isEmpty
            menu.addItem(remove)
            menu.addItem(.separator())
            menu.addItem(menuItem("全选", #selector(contextSelectAll)))
            menu.addItem(.separator())
            menu.addItem(menuItem("插入链接…", #selector(contextInsertLink)))
            menu.addItem(menuItem("插入图片…", #selector(contextInsertImage)))

        case "file":
            let path = body["path"] as? String ?? ""
            let name = body["name"] as? String ?? ""
            let url = URL(fileURLWithPath: path)
            let folder = url.deletingLastPathComponent().path
            let baseName = (name as NSString).deletingPathExtension

            menu.addItem(menuItem("新建分类", #selector(newGroupInMenu(_:)), folder))
            menu.addItem(menuItem("新建笔记", #selector(newFileInMenu(_:)), folder))
            menu.addItem(.separator())
            menu.addItem(menuItem("重命名…", #selector(promptRenameMenu(_:)),
                                  ["path": path, "name": baseName, "isDir": false]))
            menu.addItem(menuItem("剪切", #selector(cutPathMenu(_:)), path))
            menu.addItem(menuItem("复制", #selector(copyPathMenu(_:)), path))
            menu.addItem(menuItem("粘贴", #selector(pasteIntoMenu(_:)), folder))
            menu.addItem(menuItem("复制为副本", #selector(duplicateMenu(_:)), path))
            menu.addItem(.separator())
            menu.addItem(menuItem("在访达中显示", #selector(revealMenu(_:)), path))
            menu.addItem(menuItem("删除…", #selector(deleteMenu(_:)),
                                  ["path": path, "isDir": false]))

        case "dir":
            let path = body["path"] as? String ?? ""
            let name = body["name"] as? String ?? ""
            menu.addItem(menuItem("新建分类", #selector(newGroupInMenu(_:)), path))
            menu.addItem(menuItem("新建笔记", #selector(newFileInMenu(_:)), path))
            menu.addItem(.separator())
            menu.addItem(menuItem("重命名…", #selector(promptRenameMenu(_:)),
                                  ["path": path, "name": name, "isDir": true]))
            menu.addItem(menuItem("剪切", #selector(cutPathMenu(_:)), path))
            menu.addItem(menuItem("复制", #selector(copyPathMenu(_:)), path))
            menu.addItem(menuItem("粘贴", #selector(pasteIntoMenu(_:)), path))
            menu.addItem(.separator())
            menu.addItem(menuItem("在访达中显示", #selector(revealMenu(_:)), path))
            menu.addItem(menuItem("删除分组…", #selector(deleteMenu(_:)),
                                  ["path": path, "isDir": true]))

        case "sidebar":
            // 侧边栏空白处：与文件/分组同一套菜单，只是只保留能作用于目录的项
            let target = body["path"] as? String ?? (workspaceURL?.path ?? "")
            let hasTarget = !target.isEmpty

            let newGroup = menuItem("新建分类", #selector(newGroupInMenu(_:)), target)
            newGroup.isEnabled = hasTarget
            menu.addItem(newGroup)

            let newNote = menuItem("新建笔记", #selector(newFileInMenu(_:)), target)
            newNote.isEnabled = hasTarget
            menu.addItem(newNote)

            menu.addItem(.separator())

            let pasteItem = menuItem("粘贴", #selector(pasteIntoMenu(_:)), target)
            pasteItem.isEnabled = hasTarget
            menu.addItem(pasteItem)

            if hasTarget {
                menu.addItem(.separator())
                menu.addItem(menuItem("在访达中显示", #selector(revealMenu(_:)), target))
            }

        default:
            return
        }

        let x = body["x"] as? Double ?? 0
        let y = body["y"] as? Double ?? 0

        // 优先用鼠标所在的窗口坐标定位，避免网页坐标与视图翻转坐标系不一致
        var point = NSPoint(x: CGFloat(x),
                            y: webView.isFlipped ? CGFloat(y) : webView.bounds.height - CGFloat(y))
        let mouseInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let mouseInWeb = webView.convert(mouseInWindow, from: nil)
        if webView.bounds.contains(mouseInWeb) {
            point = mouseInWeb
        }
        point.x = max(0, min(point.x, webView.bounds.width - 2))
        point.y = max(0, min(point.y, webView.bounds.height - 2))
        menu.popUp(positioning: nil, at: point, in: webView)
    }

    // MARK: - 右键菜单动作

    private func runJS(_ script: String) {
        webView.evaluateJavaScript(script)
    }

    @objc private func contextUndo() { runJS("document.execCommand('undo')") }
    @objc private func contextRedo() { runJS("document.execCommand('redo')") }

    @objc private func contextCut() {
        copyToPasteboard(lastSelectedText)
        runJS("window.MarkPad && window.MarkPad.deleteSelection()")
    }

    @objc private func contextCopy() {
        copyToPasteboard(lastSelectedText)
    }

    @objc private func contextPaste() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        let data = try? JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed)
        let json = data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        runJS("window.MarkPad && window.MarkPad.pasteText(\(json))")
    }

    @objc private func contextDelete() {
        runJS("window.MarkPad && window.MarkPad.deleteSelection()")
    }

    @objc private func contextSelectAll() {
        runJS("document.execCommand('selectAll')")
    }

    @objc private func contextInsertLink() {
        runJS("window.MarkPad && window.MarkPad.exec('link')")
    }

    @objc private func contextInsertImage() {
        runJS("window.MarkPad && window.MarkPad.exec('image')")
    }

    private func copyToPasteboard(_ text: String) {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc private func promptRenameMenu(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: Any] else { return }
        send("promptRename", [
            "path": info["path"] as? String ?? "",
            "name": info["name"] as? String ?? "",
            "isDir": info["isDir"] as? Bool ?? false
        ])
    }

    @objc private func newFileInMenu(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        createFile(in: URL(fileURLWithPath: path))
    }

    @objc private func newGroupInMenu(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        send("promptNewGroup", ["dir": path])
    }

    @objc private func cutPathMenu(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        let url = URL(fileURLWithPath: path)
        cutURL = url
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        showNotice("已剪切「\(url.lastPathComponent)」，粘贴到目标分组即可")
    }

    @objc private func copyPathMenu(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        let url = URL(fileURLWithPath: path)
        cutURL = nil
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        showNotice("已复制「\(url.lastPathComponent)」")
    }

    @objc private func pasteIntoMenu(_ sender: NSMenuItem) {
        guard let dirPath = sender.representedObject as? String else { return }
        let dir = URL(fileURLWithPath: dirPath)

        // 剪切后粘贴 = 移动
        if let source = cutURL {
            cutURL = nil
            guard FileManager.default.fileExists(atPath: source.path) else {
                showNotice("原文件已不存在")
                return
            }
            moveFile(from: source, toDir: dir)
            return
        }

        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let items = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        guard !items.isEmpty else {
            showNotice("剪贴板里没有可粘贴的文件")
            return
        }
        var copied = 0
        for item in items {
            if (try? FileService.copyItem(item, into: dir)) != nil { copied += 1 }
        }
        sendWorkspace()
        showNotice(copied > 0 ? "已粘贴 \(copied) 个项目" : "粘贴失败")
    }

    @objc private func duplicateMenu(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        do {
            let copy = try FileService.duplicate(URL(fileURLWithPath: path))
            sendWorkspace()
            showNotice("已创建「\(copy.lastPathComponent)」")
        } catch {
            showNotice("创建副本失败：\(error.localizedDescription)")
        }
    }

    @objc private func revealMenu(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    @objc private func deleteMenu(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: Any],
              let path = info["path"] as? String else { return }
        let isDir = info["isDir"] as? Bool ?? false
        let url = URL(fileURLWithPath: path)

        let alert = NSAlert()
        alert.messageText = isDir
            ? "删除分组「\(url.lastPathComponent)」？"
            : "删除文档「\(url.lastPathComponent)」？"
        alert.informativeText = isDir
            ? "分组里的所有文件都会一起删除，此操作不可撤销。"
            : "文件会被移到废纸篓。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            if isDir {
                try FileManager.default.removeItem(at: url)
            } else {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
            if let current = currentURL, current.path == path {
                currentURL = nil
                window.representedURL = nil
                rememberDocument(nil)
                updateTitle(name: "未命名")
            }
            sendWorkspace()
            showNotice("已删除")
        } catch {
            showNotice("删除失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 提示

    private func showNotice(_ text: String) {
        send("notice", ["text": text])
    }

    // MARK: - 关闭与退出

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if snapshotPath != nil { return true }
        if bypassCloseGuard || isTerminating { return true }
        confirmSaveBeforeExit { [weak self] canExit in
            guard let self else { return }
            if canExit { self.closeForReal() }
        }
        return false
    }

    /// 退出 / 关窗前统一询问是否保存；canExit 为 true 表示可以继续退出
    private func confirmSaveBeforeExit(_ completion: @escaping (Bool) -> Void) {
        requestMarkdown { [weak self] markdown in
            guard let self else { completion(true); return }
            let hasContent = !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard hasContent else { completion(true); return }

            let alert = NSAlert()
            alert.messageText = "退出前要保存文件吗？"
            if let url = self.currentURL {
                alert.informativeText = "当前文档：\(url.lastPathComponent)"
            } else {
                alert.informativeText = "这份文档还没有保存到磁盘。"
            }
            alert.addButton(withTitle: "保存")
            alert.addButton(withTitle: "不保存")
            alert.addButton(withTitle: "取消")

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                if let url = self.currentURL {
                    try? self.writeDocument(markdown, to: url)
                    completion(true)
                } else if self.presentSavePanel(markdown: markdown, suggestedName: nil) != nil {
                    completion(true)
                } else {
                    completion(false)
                }
            case .alertSecondButtonReturn:
                completion(true)
            default:
                completion(false)
            }
        }
    }

    private func closeForReal() {
        bypassCloseGuard = true
        isTerminating = true
        window.close()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if snapshotPath != nil { return .terminateNow }
        guard !isTerminating else { return .terminateNow }
        confirmSaveBeforeExit { [weak self] canExit in
            guard let self else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            if canExit {
                self.isTerminating = true
                sender.reply(toApplicationShouldTerminate: true)
            } else {
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }
}
