import AppKit
import WebKit

/// The button that copies a code block in the preview, shown while the pointer is over the block.
///
/// There is one for all blocks, and it stays outside `<main>`. So it is no part of what is searched, selected, measured,
/// printed or exported, and it does not scroll sideways with the code.
enum CopyButton {
    static let messageName = "copied"

    static let css = WebFile.text(PackageResources.copy_button_css)

    /// Part of `PreviewPage.script`.
    static let script = WebFile.text(PackageResources.copy_button_js, ["MESSAGE": messageName])

    final class Messages: NSObject, WKScriptMessageHandlerWithReply {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            guard let text = message.body as? String, let view = message.webView as? PreviewView else { return replyHandler(false, nil) }
            view.pasteboard.clearContents()
            let copied = view.pasteboard.setString(text, forType: .string)
            if copied { NSAccessibility.post(element: view.window ?? view, notification: .announcementRequested, userInfo: [.announcement: "Copied"]) }
            replyHandler(copied, nil)
        }
    }
}
