import AppKit
import MarkdownCore
import Network
import Synchronization
import TestCorpus
import Testing
@testable import AppCore
@testable import PreviewCore

@MainActor @Suite(.serialized) struct SecurityTests {
    @Test func documentsCannotRunScriptsOrReachTheNetwork() async throws {
        let h = try await Harness("""
            <img src=x onerror="document.documentElement.dataset.pwned=1">
            <svg onload="document.documentElement.dataset.pwned=1"></svg>
            <iframe srcdoc="<script>parent.document.documentElement.dataset.pwned=1</script>"></iframe>

            <a id="js" href="javascript:document.documentElement.dataset.pwned=1">x</a>
            <img id="remote" src="https://example.com/a.png">
            <meta http-equiv="refresh" content="0;url=https://example.com/">
            <base href="https://example.com/">
            """)
        defer { h.close() }
        _ = try await h.js("document.getElementById('js').click()")
        try await Task.sleep(for: .milliseconds(400))
        #expect(try await h.js("return document.documentElement.dataset.pwned ?? 'safe'") as? String == "safe")
        #expect(try await h.js("return document.getElementById('remote').naturalWidth") as? Int == 0)
        #expect(try await h.js("return document.baseURI") as? String == "mdpreview://doc/")
        #expect(try await h.pageMatchesText())
    }

    @Test func localImagesLoadButOtherFilesDoNot() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let docs = folder.appending(path: "my docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 7, pixelsHigh: 5, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        try png.write(to: docs.appending(path: "a b.png"))
        try png.write(to: folder.appending(path: "up.png"))
        try Data("secret".utf8).write(to: folder.appending(path: "secret.txt"))
        try FileManager.default.createSymbolicLink(at: docs.appending(path: "link.png"), withDestinationURL: folder.appending(path: "secret.txt"))
        let file = docs.appending(path: "x.md")
        try Data("![](a%20b.png) ![](../up.png) ![](link.png) ![](../secret.txt)".utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        try await h.until("images load") { try await h.js("return [...document.images].every(i => i.complete)") as? Bool == true }
        #expect(try await h.js("return [...document.images].map(i => i.naturalWidth)") as? [Int] == [7, 7, 0, 0])
        #expect(await PreviewSchemeHandlerProbe.status(h.preview, folder.appending(path: "secret.txt")) == false)
    }

    @Test func preconnectDoesNotReachTheNetwork() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let connections = Mutex(0)
        listener.newConnectionHandler = { connection in connections.withLock { $0 += 1 }; connection.cancel() }
        let port: UInt16 = await withCheckedContinuation { c in
            listener.stateUpdateHandler = { if case .ready = $0 { c.resume(returning: listener.port!.rawValue) } }
            listener.start(queue: .global())
        }
        defer { listener.cancel() }
        let h = try await Harness("<link rel=\"preconnect\" href=\"http://127.0.0.1:\(port)\">\n\ntext <link rel=preconnect href=http://127.0.0.1:\(port)>")
        defer { h.close() }
        h.type("x")
        try await h.settle()
        try await Task.sleep(for: .milliseconds(500))
        #expect(connections.withLock { $0 } == 0)
    }

    @Test func nestedUseCannotHangThePreview() async throws {
        let levels = (1...8).map { n in "<g id=\"l\(n)\">" + String(repeating: "<use href=\"#l\(n - 1)\"/>", count: 10) + "</g>" }.joined()
        let h = try await Harness("<svg><circle id=\"l0\" r=\"1\"/>\(levels)</svg>")
        defer { h.close() }
        h.editor.textView.selectAll(nil)
        h.type("fine")
        try await h.settle()
        #expect(try await h.js("return document.querySelector('p').textContent") as? String == "fine")
    }

    @Test func documentsCannotTakeTheKeyboard() async throws {
        let h = try await Harness("text\n")
        defer { h.close() }
        h.controller.window!.makeFirstResponder(h.editor.textView)
        h.type("<input autofocus>\n\n<p tabindex=0 autofocus>x</p>\n\n")
        try await h.settle()
        try await Task.sleep(for: .milliseconds(150))
        #expect(h.controller.window!.firstResponder === h.editor.textView)
    }

    @Test func namedElementsCannotBreakThePage() async throws {
        let h = try await Harness("<img name=\"createElement\"><form name=\"createDocumentFragment\"></form>\n\n" + String(repeating: "text\n\n", count: 300))
        defer { h.close() }
        #expect(try await h.pageMatchesText())
        #expect(h.preview.alphaValue == 1)
    }

}

@MainActor private enum PreviewSchemeHandlerProbe {
    /// Whether the page can load a file as an image.
    static func status(_ view: PreviewView, _ file: URL) async -> Bool {
        let script = "return await new Promise(r => { const i = new Image(); i.onload = () => r(true); i.onerror = () => r(false); i.src = src; })"
        return (try? await view.call(script, ["src": "mdpreview://doc" + file.path()])) as? Bool ?? false
    }
}
