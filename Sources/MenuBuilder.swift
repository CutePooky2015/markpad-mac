import Cocoa

enum MenuBuilder {

    /// 交给 AppDelegate 处理的菜单动作
    private static let customActions: Set<String> = [
        "newDocument:", "openDocument:", "saveDocument:", "saveDocumentAs:",
        "exportHTML:", "copyForWeChat:", "editorCommand:"
    ]

    static func build() -> NSMenu {
        let mainMenu = NSMenu()

        // 应用菜单
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 MarkPad", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = appMenu.addItem(withTitle: "设置…",
                                           action: #selector(AppDelegate.openSettingsAction(_:)),
                                           keyEquivalent: ",")
        settingsItem.target = NSApp.delegate
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 MarkPad", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "显示全部", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 MarkPad", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        mainMenu.addItem(fileMenuItem())
        mainMenu.addItem(editMenuItem())
        mainMenu.addItem(formatMenuItem())
        mainMenu.addItem(viewMenuItem())
        mainMenu.addItem(windowMenuItem())
        return mainMenu
    }

    private static func item(_ title: String, _ action: String, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: Selector(action), keyEquivalent: key)
        menuItem.keyEquivalentModifierMask = modifiers
        if customActions.contains(action) {
            menuItem.target = NSApp.delegate
        }
        return menuItem
    }

    private static func fileMenuItem() -> NSMenuItem {
        let menu = NSMenu(title: "文件")
        menu.addItem(item("新建", "newDocument:", "n"))
        menu.addItem(item("打开…", "openDocument:", "o"))
        menu.addItem(jsItem("打开文件夹…", "chooseFolder", "o", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("保存", "saveDocument:", "s"))
        menu.addItem(item("另存为…", "saveDocumentAs:", "s", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("导出 HTML…", "exportHTML:", "e", [.command, .shift]))
        menu.addItem(item("复制为公众号富文本", "copyForWeChat:", "c", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("关闭窗口", "performClose:", "w"))
        let root = NSMenuItem(title: "文件", action: nil, keyEquivalent: "")
        root.submenu = menu
        return root
    }

    private static func editMenuItem() -> NSMenuItem {
        let menu = NSMenu(title: "编辑")
        menu.addItem(item("撤销", "undo:", "z"))
        menu.addItem(item("重做", "redo:", "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("剪切", "cut:", "x"))
        menu.addItem(item("拷贝", "copy:", "c"))
        menu.addItem(item("粘贴", "paste:", "v"))
        menu.addItem(item("全选", "selectAll:", "a"))
        let root = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        root.submenu = menu
        return root
    }

    private static func formatMenuItem() -> NSMenuItem {
        let menu = NSMenu(title: "格式")
        menu.addItem(jsItem("加粗", "bold", "b"))
        menu.addItem(jsItem("斜体", "italic", "i"))
        menu.addItem(jsItem("删除线", "strike", ""))
        menu.addItem(.separator())
        menu.addItem(jsItem("标题 1", "h1", "1"))
        menu.addItem(jsItem("标题 2", "h2", "2"))
        menu.addItem(jsItem("标题 3", "h3", "3"))
        menu.addItem(jsItem("正文", "paragraph", "0"))
        menu.addItem(.separator())
        menu.addItem(jsItem("无序列表", "ul", ""))
        menu.addItem(jsItem("有序列表", "ol", ""))
        menu.addItem(jsItem("引用", "quote", ""))
        menu.addItem(jsItem("代码块", "code", ""))
        menu.addItem(jsItem("分割线", "hr", ""))
        menu.addItem(.separator())
        menu.addItem(jsItem("插入链接", "link", "k"))
        menu.addItem(jsItem("插入图片", "image", ""))
        menu.addItem(jsItem("插入表格", "table", ""))
        menu.addItem(.separator())
        menu.addItem(jsItem("清除格式", "clear", ""))
        let root = NSMenuItem(title: "格式", action: nil, keyEquivalent: "")
        root.submenu = menu
        return root
    }

    private static func viewMenuItem() -> NSMenuItem {
        let menu = NSMenu(title: "视图")
        menu.addItem(jsItem("显示/隐藏侧边栏", "toggleSidebar", "\\"))
        menu.addItem(.separator())
        menu.addItem(jsItem("所见即所得 / 源码", "toggleSource", "/"))
        menu.addItem(.separator())
        menu.addItem(jsItem("放大字号", "zoomIn", "+"))
        menu.addItem(jsItem("缩小字号", "zoomOut", "-"))
        menu.addItem(jsItem("恢复默认字号", "zoomReset", "0", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("切换全屏", "toggleFullScreen:", "f", [.command, .control]))
        let root = NSMenuItem(title: "视图", action: nil, keyEquivalent: "")
        root.submenu = menu
        return root
    }

    private static func windowMenuItem() -> NSMenuItem {
        let menu = NSMenu(title: "窗口")
        menu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        let root = NSMenuItem(title: "窗口", action: nil, keyEquivalent: "")
        root.submenu = menu
        NSApp.windowsMenu = menu
        return root
    }

    /// 转交给编辑器网页执行的命令
    private static func jsItem(_ title: String, _ command: String,
                               _ key: String,
                               _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let menuItem = item(title, "editorCommand:", key, modifiers)
        menuItem.representedObject = command
        return menuItem
    }
}
