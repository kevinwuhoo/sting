import AppKit
import MarkdownCore
import Network
import PDFKit
import Synchronization
import TestCorpus
import Testing
@testable import AppCore
@testable import PreviewCore

/// Nothing here shows a panel or goes to a printer: every test prints to a file.
@MainActor @Suite(.serialized) struct PrintingTests {
    @Test(arguments: DocumentWindowController.Layout.allCases) func printsTheWholeCurrentTextInLightColours(layout: DocumentWindowController.Layout) async throws {
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        defer { NSApp.appearance = nil }
        let h = try await Harness("# Title of the text\n\n" + (0..<300).map { "Paragraph \($0) says *something*.\n\n" }.joined() + "The very end.")
        defer { h.close() }
        let item = NSMenuItem()
        item.tag = layout.rawValue
        h.controller.changeLayout(item)
        h.select(0)
        h.type("Unsaved words\n\n")
        let pdf = try await h.pdf()
        let text = try #require(pdf.string)
        #expect(text.hasPrefix("Unsaved words\nTitle of the text"))
        #expect(text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("The very end."))
        #expect(!text.contains("*"))
        for i in 0..<300 where !text.contains("Paragraph \(i) says something.") { Issue.record("paragraph \(i) is missing") }
        #expect((8...16).contains(pdf.pageCount))
        #expect(h.document.isDocumentEdited)

        let colours = try #require(pdf.page(at: 0)).pixels()
        #expect(colours.first?.brightnessComponent == 1)
        #expect(colours.contains { $0.brightnessComponent < 0.25 })
    }

    @Test func allCodeHasItsColours() async throws {
        let fence = "```swift\n" + String(repeating: "let a = 1\n", count: 120) + "```\n\n"
        let h = try await Harness(String(repeating: fence, count: 30))
        defer { h.close() }
        let pdf = try await h.pdf()
        #expect(pdf.pageCount > 40)
        for i in 0..<pdf.pageCount {
            let isRed = pdf.page(at: i)!.pixels().contains { $0.redComponent > 0.6 && $0.greenComponent < 0.45 && $0.blueComponent < 0.45 }
            #expect(isRed, "page \(i)") // the keyword
        }
    }

    @Test func drawingsArePrintedWhole() async throws {
        let wide = (0..<60).map { "x_{\($0)}" }.joined(separator: "+")
        let h = try await Harness(String(repeating: "Text\n\n", count: 300) + "```mermaid\nflowchart LR\n  A[Start] --> B[End]\n```\n\n```math\n\(wide)+\\text{last}\n```\n")
        defer { h.close() }
        let page = try await PrintPage.load(TextSnapshot(copying: h.editor.text as NSString), as: GFMDialect(), folder: nil, allowsRemoteImages: false, paper: NSSize(width: 612, height: 792))
        #expect(try await page.call("return document.querySelectorAll('.drawn').length") as? Int == 2)
        #expect(try await page.call("const f = document.querySelector('.display.drawn'), r = f.querySelector('math').getBoundingClientRect(); return r.right <= innerWidth + 1") as? Bool == true)
        let pdf = try await h.pdf()
        #expect(pdf.string?.contains("last") == true)
    }

    @Test func linksWork() async throws {
        let h = try await Harness("[web](https://example.com/a) [jump](#far)\n\n" + String(repeating: "text\n\n", count: 100) + "## Far\n\nend")
        defer { h.close() }
        let pdf = try await h.pdf(), links = pdf.page(at: 0)!.annotations
        #expect(links.first?.url?.absoluteString == "https://example.com/a")
        #expect(links.last?.destination?.page == pdf.page(at: pdf.pageCount - 1))
    }

    /// Headings stay with their text, and rows and short code in one piece.
    @Test func pagesBreakInGoodPlaces() async throws {
        var random = Corpus.Random(seed: 5)
        func number(_ range: ClosedRange<Int>) -> Int { .random(in: range, using: &random) }
        func words(_ n: Int) -> String { (0..<n).map { _ in ["alpha", "beta", "gamma"][number(0...2)] }.joined(separator: " ") }
        let text = (0..<200).map { i in
            let block = switch i % 5 {
            case 0: "```\nCodeStart\n" + String(repeating: "x = 1\n", count: number(1...14)) + "CodeEnd\n```\n\n"
            case 1: "| Head | B |\n|---|---|\n" + (0..<number(1...40)).map { "| Row\($0) | \(words(30)) RowEnd |\n" }.joined() + "\n"
            case 2: "- \(words(20))\n- \(words(20))\n\n"
            default: words(number(5...200)) + "\n\n"
            }
            return String(repeating: "#", count: 1 + i % 4) + " Heading \(i)\n\n" + block
        }.joined()
        let h = try await Harness(text)
        defer { h.close() }
        let pdf = try await h.pdf()
        #expect(pdf.pageCount > 50)
        for i in 0..<pdf.pageCount {
            let page = try #require(pdf.page(at: i)?.string)
            let last = page.split(separator: "\n").last ?? ""
            #expect(!last.contains("Heading") && last != "Head B", "page \(i) ends with \(last)")
            func count(_ s: String) -> Int { page.components(separatedBy: s).count - 1 }
            #expect(count("CodeStart") == count("CodeEnd"), "code is split on page \(i)")
            #expect(page.matches(of: /Row\d/).count == count("RowEnd"), "a row is split on page \(i)")
        }
    }

    /// The columns of a long table stay as wide as their text.
    @Test func longTablesKeepTheirShape() async throws {
        let h = try await Harness(Corpus.table(bytes: 36 * 200))
        defer { h.close() }
        let text = try #require(try await h.pdf().string)
        #expect(text.components(separatedBy: "again and again").count == 201)
    }

    @Test func nothingIsCutOffAtTheSide() async throws {
        let columns = (0..<9).map { "column\($0)" }.joined(separator: "|")
        let h = try await Harness("""
            ```
            \(String(repeating: "long ", count: 80)) CODEEND
            ```

            |\(columns)|LASTHEAD|
            |\(String(repeating: "-|", count: 10))
            |\(columns)|LASTCELL|

            |\(String(repeating: "word|", count: 40))Ω|
            |\(String(repeating: "-|", count: 41))

            | a | b |
            |---|---|
            | https://example.com/\(String(repeating: "abcdef", count: 60)) | ADDRESSEND |

            <details><summary>More</summary>

            FOLDEDTEXT

            </details>
            """)
        defer { h.close() }
        let pdf = try await h.pdf(), page = pdf.page(at: 0)!
        #expect(pdf.pageCount == 1)
        let inside = page.bounds(for: .mediaBox).insetBy(dx: PrintPage.margin - 1, dy: PrintPage.margin - 1)
        for word in ["CODEEND", "LASTHEAD", "LASTCELL", "ADDRESSEND", "Ω", "FOLDEDTEXT"] {
            let found = pdf.findString(word)
            #expect(found.count == 1, "\(word)")
            for f in found { #expect(inside.contains(f.bounds(for: page)), "\(word)") }
        }
    }

    @Test func printsLocalImagesAndNoScripts() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let red = NSImage(size: NSSize(width: 300, height: 4000), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
        try NSBitmapImageRep(data: red.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: folder.appending(path: "red.png"))
        let file = folder.appending(path: "a.md")
        try Data("""
            Before

            <img src="red.png" loading="lazy">

            After <img src=x onerror="document.body.textContent='pwned'"><img name="querySelector"><img name="documentElement">

            <svg onload="document.body.textContent='pwned'"></svg><script>document.body.textContent='pwned'</script>
            """.utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        #expect(h.document.exportName == "a")
        let pdf = try await h.pdf()
        #expect(pdf.string?.contains("Before") == true && pdf.string?.contains("After") == true)
        let redPages = (0..<pdf.pageCount).filter { i in pdf.page(at: i)!.pixels().contains { $0.redComponent > 0.9 && $0.greenComponent < 0.3 } }
        #expect(redPages.count == 1) // shrunk to one page
    }

    @Test func remoteImagesNeedPermission() async throws {
        let listener = try NWListener(using: .tcp, on: .any), connections = Mutex(0)
        listener.newConnectionHandler = { connection in connections.withLock { $0 += 1 }; connection.cancel() }
        let port: UInt16 = await withCheckedContinuation { c in
            listener.stateUpdateHandler = { if case .ready = $0 { c.resume(returning: listener.port!.rawValue) } }
            listener.start(queue: .global())
        }
        defer { listener.cancel() }
        let h = try await Harness("![](https://127.0.0.1:\(port)/a.png)\n\ntext")
        defer { h.close() }
        _ = try await h.pdf()
        #expect(connections.withLock { $0 } == 0)
        h.pipeline.isActive = false // so that only printing asks for the image
        h.pipeline.allowsRemoteImages = true
        _ = try await h.pdf()
        #expect(connections.withLock { $0 } > 0)
    }

    @Test func emptyTextAndPageSetup() async throws {
        let h = try await Harness("")
        defer { h.close() }
        #expect(try await h.pdf().pageCount == 1)
        let info = h.document.printInfo.copy() as! NSPrintInfo
        info.paperSize = NSSize(width: 420, height: 595)
        #expect(!h.document.shouldChangePrintInfo(info)) // done already
        #expect(!h.document.isDocumentEdited && h.document.undoManager?.canUndo == false)
        let size = try await h.pdf().page(at: 0)?.bounds(for: .mediaBox).size
        #expect(size.map { abs($0.width - 420) < 1 && abs($0.height - 595) < 1 } == true)
    }

    @Test func printsWithoutAWindow() async throws { // as from the Finder
        Harness.startApp()
        let document = MarkdownDocument()
        try document.read(from: Data("Some text".utf8), ofType: MarkdownDocument.typeName)
        defer { document.close() }
        #expect(try await document.pdf().string?.contains("Some text") == true)
    }

    @Test func largeDocumentsLeaveTheAppResponsive() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 1_000_000) + "\n\nThe[^last] very end.\n\n[^last]: Last note.\n")
        defer { h.close() }
        var longest = Duration.zero
        let watch = Task {
            while !Task.isCancelled {
                let start = ContinuousClock.now
                try await Task.sleep(for: .milliseconds(5))
                longest = max(longest, .now - start)
            }
        }
        let pdf = try await h.pdf(timeout: .seconds(40))
        watch.cancel()
        #expect(pdf.pageCount > 200)
        #expect(pdf.page(at: pdf.pageCount - 1)?.string?.contains("Last note.") == true)
        #expect(longest < .seconds(1))
    }
}

/// Is told by AppKit when printing has ended.
@MainActor private final class Printed: NSObject {
    var succeeded: Bool?
    @objc func document(_ document: NSDocument, didPrint: Bool, contextInfo: UnsafeMutableRawPointer?) { succeeded = didPrint }
}

private extension Harness {
    func pdf(timeout: Duration = .seconds(20)) async throws -> PDFDocument { try await document.pdf(timeout: timeout) }
}

extension MarkdownDocument {
    /// Prints into a file, as Export as PDF does once its panel has closed. Without page numbers, so that a page's text
    /// is the document's; `PageNumberTests` has them.
    func pdf(timeout: Duration = .seconds(20), settings: [NSPrintInfo.AttributeKey: Any] = [.headerAndFooter: false]) async throws -> PDFDocument {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "out.pdf"), printed = Printed(), deadline = ContinuousClock.now + timeout
        let file: [NSPrintInfo.AttributeKey: Any] = [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: url]
        print(withSettings: file.merging(settings) { $1 }, showPrintPanel: false,
              delegate: printed, didPrint: #selector(Printed.document(_:didPrint:contextInfo:)), contextInfo: nil)
        while printed.succeeded == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(printed.succeeded == true)
        return try #require(PDFDocument(data: try Data(contentsOf: url)))
    }
}

private extension PDFPage {
    /// Every few points, from the corner on.
    func pixels() -> [NSColor] {
        let size = bounds(for: .mediaBox).size
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
        context.setFillColor(.white)
        context.fill(CGRect(origin: .zero, size: size))
        draw(with: .mediaBox, to: context)
        return stride(from: 0, to: bitmap.pixelsHigh, by: 2).flatMap { y in stride(from: 0, to: bitmap.pixelsWide, by: 2).map { bitmap.colorAt(x: $0, y: y)! } }
    }
}
