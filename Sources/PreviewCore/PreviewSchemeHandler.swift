import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves the preview page and local images on a private scheme, so the web view needs no file access.
///
/// The page's address mirrors the document's folder, which makes relative image paths resolve naturally.
final class PreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "mdpreview"

    nonisolated static let host = "doc"

    /// Nil for an unsaved document, which has no folder for images to be relative to.
    var folder: URL?
    var allowsRemoteImages = false
    var style = PreviewStyle()
    var extraStyle = ""
    /// The style of the page that was last served.
    var servedStyle: PreviewStyle?

    var pageURL: URL {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = Self.host
        let path = folder?.path(percentEncoded: false) ?? "/"
        c.path = path.hasSuffix("/") ? path : path + "/"
        return c.url!
    }

    /// Answering a task after WebKit has stopped it raises an exception.
    private var active: Set<ObjectIdentifier> = []

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        if url == pageURL {
            let nonce = UUID().uuidString
            servedStyle = style
            respond(to: task, url, 200, "text/html; charset=utf-8", Data(PreviewPage.html(nonce: nonce, style: style, extraStyle: extraStyle).utf8),
                    ["Content-Security-Policy": PreviewPage.contentSecurityPolicy(nonce: nonce, allowsRemoteImages: allowsRemoteImages)])
            return
        }
        guard folder != nil, url.host() == Self.host else { return respond(to: task, url, 404, "text/plain", Data()) }
        let id = ObjectIdentifier(task)
        active.insert(id)
        let path = url.path(percentEncoded: false)
        Task {
            let image = await Self.image(at: path)
            guard active.remove(id) != nil else { return }
            if let image { respond(to: task, url, 200, image.type, image.data) } else { respond(to: task, url, 404, "text/plain", Data()) }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        active.remove(ObjectIdentifier(task))
    }

    private func respond(to task: any WKURLSchemeTask, _ url: URL, _ status: Int, _ type: String, _ data: Data, _ headers: [String: String] = [:]) {
        let fields = headers.merging(["Content-Type": type, "Content-Length": "\(data.count)", "Cache-Control": "no-cache"]) { a, _ in a }
        task.didReceive(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!)
        task.didReceive(data)
        task.didFinish()
    }

    /// Only images are served, judged by the real file rather than by the name of a link to it.
    @concurrent static func image(at path: String, maxBytes: Int = .max) async -> (data: Data, type: String)? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        let file = URL(filePath: String(cString: resolved))
        guard let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image), let mime = type.preferredMIMEType,
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true,
              let size = info.fileSize, size <= maxBytes,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return (data, mime)
    }
}
