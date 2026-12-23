import Cocoa
import WebKit

/// 接管右键：交给网页判断目标元素，再由原生弹出中文菜单。
/// 不调用 super，避免系统默认菜单（自动填充 / 共享 / 服务等）混进来。
final class MarkPadWebView: WKWebView {

    override func rightMouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let x = local.x
        let y = isFlipped ? local.y : bounds.height - local.y
        evaluateJavaScript("window.MarkPad && window.MarkPad.handleContextMenu(\(x), \(y))")
    }
}
