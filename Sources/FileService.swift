import Cocoa
import WebKit
import UniformTypeIdentifiers

/// 负责在磁盘和编辑器之间搬运文本，并处理各种常见文档格式
enum FileService {

    enum Format: String {
        case markdown   // 可直接按 Markdown 编辑并原地保存
        case html       // 需要先转换成 Markdown
        case plainText  // 纯文本，按段落导入
        case unsupported
    }

    struct Document {
        var content: String
        var format: Format
        var editableInPlace: Bool
    }

    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "txt", "text", "mdx"]

    static var markdownType: UTType {
        UTType(filenameExtension: "md") ?? UTType(importedAs: "net.daringfireball.markdown")
    }

    // MARK: - 读取

    static func read(_ url: URL) throws -> Document {
        let ext = url.pathExtension.lowercased()
        let inPlace = markdownExtensions.contains(ext) || ext.isEmpty

        if inPlace {
            return Document(content: try readText(url), format: .markdown, editableInPlace: true)
        }

        switch ext {
        case "html", "htm":
            return Document(content: try readText(url), format: .html, editableInPlace: false)
        case "rtf", "rtfd", "doc", "docx", "odt", "webarchive", "wordml":
            return Document(content: try readRichText(url, ext: ext), format: .plainText, editableInPlace: false)
        default:
            // 未知扩展名：能当文本读就当文本读
            if let text = try? readText(url) {
                return Document(content: text, format: .markdown, editableInPlace: false)
            }
            throw NSError(domain: "MarkPad", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "暂不支持打开 .\(ext) 格式的文件。"
            ])
        }
    }

    static func readText(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if data.isEmpty { return "" }

        // BOM 优先
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8) ?? ""
        }
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .utf16) { return s }
        if let s = String(data: data, encoding: .utf16LittleEndian) { return s }

        // 中文老文件常见 GB18030
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb) { return s }
        if let s = String(data: data, encoding: .isoLatin1) { return s }

        throw NSError(domain: "MarkPad", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "无法识别该文件的文字编码。"
        ])
    }

    static func readRichText(_ url: URL, ext: String) throws -> String {
        let data = try Data(contentsOf: url)
        let type: NSAttributedString.DocumentType
        switch ext {
        case "docx": type = .officeOpenXML
        case "doc": type = .docFormat
        case "odt": type = .openDocument
        case "webarchive": type = .webArchive
        case "wordml": type = .wordML
        default: type = .rtf
        }
        let attributed = try NSAttributedString(data: data,
                                                options: [.documentType: type],
                                                documentAttributes: nil)
        return tidyExtractedText(attributed.string)
    }

    /// Word / RTF 里常有多余空行与首行缩进，简单整理
    private static func tidyExtractedText(_ text: String) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        lines = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [String] = []
        var blankRun = 0
        for line in lines {
            if line.isEmpty {
                blankRun += 1
                if blankRun > 1 { continue }
                out.append("")
            } else {
                blankRun = 0
                out.append(line)
            }
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 写入

    /// 写文件；keepBackups > 0 时先把上一版轮转存成 .bak1/.bak2/.bak3
    static func write(_ text: String, to url: URL, keepBackups: Int = 0) throws {
        if keepBackups > 0,
           let previous = try? String(contentsOf: url, encoding: .utf8),
           previous != text {
            rotateBackups(for: url, keep: keepBackups)
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// .bak1 最新，旧的依次顺延，最多保留 keep 份
    private static func rotateBackups(for url: URL, keep: Int) {
        let fm = FileManager.default
        for index in stride(from: keep, through: 1, by: -1) {
            let source = url.appendingPathExtension("bak\(index)")
            guard fm.fileExists(atPath: source.path) else { continue }
            if index == keep {
                try? fm.removeItem(at: source)
            } else {
                let destination = url.appendingPathExtension("bak\(index + 1)")
                try? fm.removeItem(at: destination)
                try? fm.moveItem(at: source, to: destination)
            }
        }
        let first = url.appendingPathExtension("bak1")
        try? fm.removeItem(at: first)
        try? fm.copyItem(at: url, to: first)
    }

    // MARK: - 目录树

    private static let skippedFolders: Set<String> = [
        ".git", ".obsidian", ".trash", ".build", "node_modules", "Pods", "vendor", "assets"
    ]

    /// 递归列出工作区里可编辑的文档
    static func tree(at root: URL, maxDepth: Int = 6) -> [[String: Any]] {
        return children(of: root, depth: 0, maxDepth: maxDepth)
    }

    private static func children(of dir: URL, depth: Int, maxDepth: Int) -> [[String: Any]] {
        guard depth <= maxDepth else { return [] }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var folders: [[String: Any]] = []
        var files: [[String: Any]] = []

        for item in items {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: item.path, isDirectory: &isDirectory) else { continue }
            let name = item.lastPathComponent

            if isDirectory.boolValue {
                if skippedFolders.contains(name.lowercased()) { continue }
                let kids = children(of: item, depth: depth + 1, maxDepth: maxDepth)
                folders.append([
                    "type": "dir",
                    "name": name,
                    "path": item.path,
                    "children": kids
                ])
            } else {
                let ext = item.pathExtension.lowercased()
                guard markdownExtensions.contains(ext) else { continue }
                files.append([
                    "type": "file",
                    "name": name,
                    "path": item.path
                ])
            }
        }

        folders.sort { ($0["name"] as? String ?? "").localizedStandardCompare($1["name"] as? String ?? "") == .orderedAscending }
        files.sort { ($0["name"] as? String ?? "").localizedStandardCompare($1["name"] as? String ?? "") == .orderedAscending }
        return folders + files
    }

    /// 在目录下新建一个不重名的空文档
    static func createMarkdownFile(in dir: URL, preferredName: String? = nil) throws -> URL {
        let fm = FileManager.default
        let base: String
        if let preferred = preferredName?.trimmingCharacters(in: .whitespacesAndNewlines), !preferred.isEmpty {
            base = preferred
        } else {
            base = "未命名"
        }
        var candidate = dir.appendingPathComponent(base.hasSuffix(".md") ? base : base + ".md")
        var index = 1
        while fm.fileExists(atPath: candidate.path) {
            index += 1
            candidate = dir.appendingPathComponent(base + " \(index).md")
        }
        try "".write(to: candidate, atomically: true, encoding: .utf8)
        return candidate
    }

    /// 同名副本：「原名 副本.md」「原名 副本 2.md」…
    static func duplicate(_ url: URL) throws -> URL {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        func makeURL(_ index: Int) -> URL {
            let suffix = index <= 1 ? "" : " \(index)"
            let name = ext.isEmpty ? "\(base) 副本\(suffix)" : "\(base) 副本\(suffix).\(ext)"
            return dir.appendingPathComponent(name)
        }
        var index = 1
        var target = makeURL(index)
        while fm.fileExists(atPath: target.path) {
            index += 1
            target = makeURL(index)
        }
        try fm.copyItem(at: url, to: target)
        return target
    }

    /// 把文件或目录复制进目标目录，重名时自动加序号
    static func copyItem(_ source: URL, into dir: URL) throws -> URL {
        let fm = FileManager.default
        let ext = source.pathExtension
        let base = source.deletingPathExtension().lastPathComponent
        func makeURL(_ index: Int) -> URL {
            if index <= 0 { return dir.appendingPathComponent(source.lastPathComponent) }
            let name = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            return dir.appendingPathComponent(name)
        }
        var index = 0
        var target = makeURL(index)
        while fm.fileExists(atPath: target.path) {
            index += 1
            target = makeURL(index)
        }
        try fm.copyItem(at: source, to: target)
        return target
    }

    // MARK: - 图片

    /// 找出 Markdown 里引用的本地图片，转成 data URI 供编辑器内显示。
    /// 笔记被移进子分组后，相对路径仍可能指向工作区根目录，所以允许再按 workspaceRoot 找一次。
    static func localImages(in markdown: String, base: URL, workspaceRoot: URL? = nil) -> [[String: String]] {
        guard let regex = try? NSRegularExpression(
            pattern: "!\\[[^\\]]*\\]\\(([^)\\s]+)(?:\\s+\"[^\"]*\")?\\)") else { return [] }
        let text = markdown as NSString
        var results: [[String: String]] = []
        var seen = Set<String>()

        for match in regex.matches(in: markdown, range: NSRange(location: 0, length: text.length)) {
            let raw = text.substring(with: match.range(at: 1))
            if raw.hasPrefix("http") || raw.hasPrefix("data:") { continue }
            if seen.contains(raw) { continue }
            seen.insert(raw)

            let decoded = raw.removingPercentEncoding ?? raw
            var candidates = [base.appendingPathComponent(decoded)]
            if let root = workspaceRoot, root.path != base.path {
                candidates.append(root.appendingPathComponent(decoded))
            }
            guard let fileURL = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
                  let data = try? Data(contentsOf: fileURL) else { continue }

            results.append([
                "path": raw,
                "dataURI": "data:\(mimeType(for: fileURL.pathExtension));base64,\(data.base64EncodedString())"
            ])
        }
        return results
    }

    static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "heic": return "image/heic"
        case "bmp": return "image/bmp"
        case "tiff", "tif": return "image/tiff"
        default: return "image/png"
        }
    }

    /// 把选中的图片复制到文档同级的 assets 目录，返回相对路径与可直接显示的 data URI
    static func importImage(_ source: URL, beside documentURL: URL) throws -> (relative: String, dataURI: String) {
        let fm = FileManager.default
        let folder = documentURL.deletingLastPathComponent().appendingPathComponent("assets", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        let ext = source.pathExtension.isEmpty ? "png" : source.pathExtension.lowercased()
        let base = source.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: " ", with: "-")
        var name = "\(base).\(ext)"
        var target = folder.appendingPathComponent(name)
        var index = 1
        while fm.fileExists(atPath: target.path) {
            name = "\(base)-\(index).\(ext)"
            target = folder.appendingPathComponent(name)
            index += 1
        }
        try fm.copyItem(at: source, to: target)

        let data = try Data(contentsOf: target)
        let dataURI = "data:\(mimeType(for: ext));base64,\(data.base64EncodedString())"
        return ("assets/\(name)", dataURI)
    }
}
