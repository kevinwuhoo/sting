import CryptoKit
import Foundation
import MarkdownCore
import WebKit

/// Makes one HTML file of a document, which looks like the preview and needs nothing else.
///
/// Documents are untrusted, and in a browser nothing holds them back as the preview does. So the file gets only what
/// is on the lists in `script`. WebKit parses each block as in the preview, into a document that is never shown and
/// loads and runs nothing, and `write` goes through the elements and writes them out once.
///
/// A browser may build other elements from the file than those it was written from, which is how filters are often
/// tricked. It does not matter here, because the file is safe tag by tag, wherever the tags end up:
/// - Every "<" from the document's text and attributes is escaped, so all tags are ones that `write` made.
/// - None of them makes a browser read what follows as anything but tags and text, as <style> or <title> would.
/// - Every name comes from a list, and each attribute on it is harmless on any element, or an address that was checked.
///
/// The content policy in the file is a second line of defence.
@MainActor package enum HTMLExport {
    struct Failure: LocalizedError {
        var errorDescription: String? { "The document couldn’t be exported." }
        var recoverySuggestion: String? { "It may be too large or too complex. Try again, or export a part of it." }
    }

    /// In bytes, before they are encoded. An image counts as often as it is used.
    nonisolated static let maxImageSize = 20_000_000, maxImagesSize = 100_000_000
    static var timeout = Duration.seconds(30)

    package static func page(for text: TextSnapshot, as dialect: any Dialect, named name: String, folder: URL?, allowsRemoteImages: Bool, style: PreviewStyle = PreviewStyle()) async throws -> Data {
        let blocks = await Renderer().render(text, as: dialect).blocks.map(\.html)
        return try await page(of: blocks, named: name, folder: folder, allowsRemoteImages: allowsRemoteImages, style: style)
    }

    /// The blocks need not be ones that the parser would make.
    static func page(of blocks: [String], named name: String, folder: URL?, allowsRemoteImages: Bool, style: PreviewStyle = PreviewStyle()) async throws -> Data {
        let (view, wanted) = try await read(blocks, folder: folder, allowsRemoteImages: allowsRemoteImages)
        try await draw(in: view)
        let images = await load(wanted)
        let written = try await call(view, "return exporter.write(images, name);", ["images": images.map(\.address), "name": name])
        guard written.count == 3 else { throw Failure() }
        return await assemble(title: written[0], body: written[1], mathCSS: written[2], images: images.map(\.data), allowsRemoteImages: allowsRemoteImages, style: style)
    }

    /// Parses the blocks in a new view, for `RichText` too. Also gives the addresses of the local images.
    static func read(_ blocks: [String], folder: URL?, allowsRemoteImages: Bool) async throws -> (WKWebView, [String]) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        let files = PreviewSchemeHandler()
        files.folder = folder
        let wanted = try await call(view, script + "\nreturn exporter.read(blocks, page, hasFolder, remote);", [
            "blocks": blocks, "page": files.pageURL.absoluteString, "hasFolder": folder != nil, "remote": allowsRemoteImages,
        ])
        return (view, wanted)
    }

    @concurrent package static func write(_ page: Data, to url: URL) async throws { try page.write(to: url, options: .atomic) }

    /// Does not wait for a script that hangs. Its process ends with the view.
    static func call(_ view: WKWebView, _ script: String, _ arguments: [String: Any]) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            var waiting: CheckedContinuation<[String], any Error>? = continuation
            func finish(_ result: Result<[String], any Error>) {
                waiting?.resume(with: result)
                waiting = nil
            }
            let timer = Task {
                try await Task.sleep(for: timeout)
                finish(.failure(Failure()))
            }
            view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: world) { result in
                timer.cancel()
                finish(((try? result.get()) as? [String]).map(Result.success) ?? .failure(Failure()))
            }
        }
    }
    private static let world = WKContentWorld.world(name: "export")

    // MARK: Diagrams and formulas

    /// Puts drawings in place of their sources, before anything is written, so that `write` checks them like the rest.
    /// For rich text only the light diagrams, as an app that text is pasted into can neither switch nor show formulas.
    static func draw(in view: WKWebView, asRichText: Bool = false) async throws {
        let found = try await call(view, "return exporter.toDraw();", [:]) // kind and source in turn
        guard !found.isEmpty else { return }
        let requests = stride(from: 0, to: found.count - 1, by: 2).flatMap { i -> [Drawings.Request] in
            guard let kind = Drawings.Request.Kind(rawValue: found[i]), !asRichText || kind == .diagram else { return [] }
            let light = Drawings.Request(kind: kind, source: found[i + 1])
            var dark = light
            dark.dark = true
            return kind == .diagram && !asRichText ? [light, dark] : [light]
        }
        let patience = Drawings.Patience()
        var made: [Drawings.Drawing] = []
        // In parts, as there is a time limit for each.
        while made.count < requests.count { made += await Drawings.shared.draw(Array(requests[made.count...].prefix(100)), patience: patience) }
        if asRichText { // `place` expects something for each
            var diagrams = made[...]
            made = stride(from: 0, to: found.count - 1, by: 2).flatMap { found[$0] == "diagram" ? [diagrams.popFirst() ?? [:], [:]] : [[:]] }
        }
        _ = try await call(view, "return exporter.place(made);", ["made": made])
    }

    // MARK: Images

    private struct Image { var address: String; var data: Data }

    /// The local images that can go into the file, by the preview's rules.
    @concurrent private static func load(_ wanted: [String]) async -> [Image] {
        var uses: [String: Int] = [:], order: [String] = []
        for address in wanted {
            if uses[address] == nil { order.append(address) }
            uses[address, default: 0] += 1
        }
        var images: [Image] = [], room = maxImagesSize
        for address in order {
            let count = uses[address]!
            guard let path = URL(string: address)?.path(percentEncoded: false),
                  let image = await PreviewSchemeHandler.image(at: path, maxBytes: min(maxImageSize, room / count)) else { continue }
            room -= image.data.count * count
            images.append(Image(address: address, data: Data("data:\(image.type);base64,".utf8) + image.data.base64EncodedData()))
        }
        return images
    }

    // MARK: The file

    private nonisolated static let css = PreviewPage.css.replacing(/\s*\/\*.*?\*\//, with: "")

    @concurrent private static func assemble(title: String, body: String, mathCSS: String, images: [Data], allowsRemoteImages: Bool, style: PreviewStyle) async -> Data {
        // An element for each, so that a mistake at the end of one leaves the next alone.
        let sheets = [css + mathCSS] + style.sheets
        let hashes = sheets.map { "'sha256-\(Data(SHA256.hash(data: Data($0.utf8))).base64EncodedString())'" }.joined(separator: " ")
        var page = Data("""
            <!DOCTYPE html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src \(hashes); img-src data:\(allowsRemoteImages ? " https:" : ""); base-uri 'none'; form-action 'none'">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="color-scheme" content="light dark">
            <title>\(title)</title>
            \(sheets.map { "<style>\($0)</style>" }.joined(separator: "\n"))
            </head>
            <body>
            <main><div>

            """.utf8)
        var body = body
        body.makeContiguousUTF8()
        // Every other piece is the number of an image.
        for (i, piece) in body.utf8.split(separator: 0, omittingEmptySubsequences: false).enumerated() {
            if i.isMultiple(of: 2) { page.append(contentsOf: piece) } else if let n = Int(Substring(piece)) { page.append(images[n]) }
        }
        page.append(Data("</div></main>\n</body>\n</html>\n".utf8))
        return page
    }

    /// `read` parses the blocks and returns the addresses of the local images. `write` gets those that could be loaded,
    /// and returns the title and the content, both as HTML. "\0", which no HTML holds, marks where an image belongs.
    private static let script = WebFile.text(PackageResources.export_js, [
        "RICH_TEXT": WebFile.text(PackageResources.rich_text_js),
        "CODE_TOKENIZER": CodeTokenizer.script, "MAX_LENGTH": "\(CodeColors.maxLength)", "MAX_LINE_LENGTH": "\(CodeColors.maxLineLength)",
    ])
}
