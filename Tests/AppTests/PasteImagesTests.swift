import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AppCore

private func picture(_ width: Int, _ height: Int, as type: UTType = .png, orientation: Int? = nil) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let data = NSMutableData(), destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary })
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// A drop, as the text view sees it.
@MainActor private final class Drag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard: NSPasteboard, draggingLocation: NSPoint
    weak var draggingDestinationWindow: NSWindow?
    init(_ board: NSPasteboard, over view: NSTextView, at location: Int) {
        draggingPasteboard = board
        draggingDestinationWindow = view.window
        let rect = view.layoutManager!.boundingRect(forGlyphRange: NSRange(location: location, length: 0), in: view.textContainer!)
        draggingLocation = view.convert(NSPoint(x: rect.minX + view.textContainerOrigin.x + 1, y: rect.midY + view.textContainerOrigin.y), to: nil)
    }
    let draggingSourceOperationMask: NSDragOperation = [.copy, .link, .generic]
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.default, animatesToDestination = false, numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none
    func slideDraggedImage(to point: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@MainActor @Suite(.serialized) struct PasteImagesTests {
    init() {
        useOwnSettings()
        _ = ownClipboard
        precondition(NSPasteboard.general.name != NSPasteboard.Name("Apple CFPasteboard general"))
    }

    private var board: NSPasteboard { .general }
    private func copy(_ items: [NSPasteboard.PasteboardType: Data]) {
        board.clearContents()
        board.declareTypes(Array(items.keys), owner: nil)
        for (type, data) in items { board.setData(data, forType: type) }
    }
    private func copy(files: [URL]) {
        board.clearContents()
        board.writeObjects(files.map { $0 as NSURL })
    }

    /// A saved document in a folder of its own, which holds nothing else.
    private func document(_ text: String, name: String = "My notes.md", _ body: (Harness, URL) async throws -> Void) async throws {
        let outer = try temporaryFolder(), folder = outer.appending(path: "docs")
        defer { try? FileManager.default.removeItem(at: outer) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        try Data(text.utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        try await body(h, folder)
    }

    private func names(_ folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasSuffix(".md") }.sorted() }
    private func widths(_ h: Harness, _ count: Int) async throws -> [Int]? {
        try await h.until("images load") { try await h.js("return document.images.length === \(count) && [...document.images].every(i => i.complete)") as? Bool == true }
        return try await h.js("return [...document.images].map(i => i.naturalWidth)") as? [Int]
    }

    @Test func screenshotIsSavedAndShown() async throws {
        try await document("a \n") { h, folder in
            h.select(2)
            let png = picture(9, 5)
            copy([.png: png, .tiff: picture(9, 5, as: .tiff)])
            let item = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            #expect(h.editor.textView.validateMenuItem(item))
            h.editor.textView.paste(nil)
            try await h.until("pasted") { h.editor.text == "a ![](My-notes-image-1.png)\n" }
            #expect(h.editor.textView.selectedRange() == NSRange(location: 4, length: 0))
            #expect(try Data(contentsOf: folder.appending(path: "My-notes-image-1.png")) == png)
            #expect(try await widths(h, 1) == [9])

            // The next one goes behind it, and typing is a step of its own.
            h.editor.textView.paste(nil)
            try await h.until("pasted") { h.editor.text == "a ![](My-notes-image-1.png) ![](My-notes-image-2.png)\n" }
            h.type("x")
            let undo = try #require(h.editor.textView.undoManager)
            undo.undo()
            #expect(h.editor.text == "a ![](My-notes-image-1.png) ![](My-notes-image-2.png)\n")
            undo.undo()
            undo.undo()
            #expect(h.editor.text == "a \n" && !undo.canUndo)
            #expect(try names(folder) == ["My-notes-image-1.png", "My-notes-image-2.png"])
        }
    }

    @Test func otherFormats() async throws {
        try await document("", name: "日記 #1 [a].md") { h, folder in
            copy([.tiff: picture(9, 5, as: .tiff)])
            h.editor.textView.paste(nil)
            try await h.until("pasted") { h.editor.text == "![](日記-%231-%5Ba%5D-image-1.png)" }
            #expect(try Data(contentsOf: folder.appending(path: "日記-#1-[a]-image-1.png")).starts(with: [0x89, 0x50]))
            board.declareTypes([.init("com.apple.pict"), .tiff], owner: nil) // which cannot be read any more
            #expect(PastedImages.pictureType(on: board) == .tiff)
            // Lying on its side
            copy([.init(UTType.heic.identifier): picture(64, 32, as: .heic, orientation: 6)])
            h.editor.textView.paste(nil)
            try await h.until("pasted") { h.editor.text.contains("image-2.png") }
            let jpeg = picture(20, 10, as: .jpeg)
            copy([.init(UTType.jpeg.identifier): jpeg, .tiff: picture(20, 10, as: .tiff)])
            h.editor.textView.paste(nil)
            try await h.until("pasted") { h.editor.text.contains("image-1.jpg") }
            #expect(try Data(contentsOf: folder.appending(path: "日記-#1-[a]-image-1.jpg")) == jpeg)
            #expect(try await widths(h, 3) == [9, 32, 20])
        }
    }

    @Test func textComesFirst() async throws {
        try await document("") { h, folder in
            let png = picture(4, 4), web = "https://x.com/a.png"
            @MainActor func paste(_ items: [NSPasteboard.PasteboardType: String]) {
                h.editor.load("")
                copy(items.mapValues { Data($0.utf8) }.merging([.png: png]) { $1 })
                h.editor.textView.paste(nil)
            }
            paste([.string: "a\tb\n1\t2", .html: "<table><tr><td>a<td>b<tr><td>1<td>2</table>"])
            #expect(h.editor.text.hasPrefix("| a "))
            paste([.string: "x"])
            #expect(h.editor.text == "x")
            paste([.string: web]) // the address in a cell
            #expect(h.editor.text == web)
            paste([.html: "<p>x <img src='\(web)'></p>"])
            #expect(h.editor.text == "x ![](\(web))")
            #expect(try names(folder).isEmpty)
            // Browsers
            for items in [[.html: "<meta charset='utf-8'><img src='\(web)' alt='A'/>"], [.string: web, .URL: web]] as [[NSPasteboard.PasteboardType: String]] {
                let count = try names(folder).count
                paste(items)
                try await h.until("pasted") { h.editor.text == "![](My-notes-image-\(count + 1).png)" }
            }
            // Without the image there is only the address.
            h.editor.load("")
            copy([.html: Data("<img src='\(web)' alt='A'/>".utf8)])
            h.editor.textView.paste(nil)
            #expect(h.editor.text == "![A](\(web))")
            copy([.png: png, .string: Data("x".utf8)])
            h.editor.load("")
            h.editor.textView.pasteAsPlainText(nil)
            #expect(h.editor.text == "x")
        }
    }

    @Test func filesAreCopiedOnlyFromElsewhere() async throws {
        try await document("one\n\ntwo") { h, folder in
            let below = folder.appending(path: "pics (1)"), outside = folder.deletingLastPathComponent().appending(path: "my pic.jpg"), jpeg = picture(6, 3, as: .jpeg)
            try FileManager.default.createDirectory(at: below, withIntermediateDirectories: true)
            try picture(5, 3).write(to: below.appending(path: "é.png"))
            try jpeg.write(to: outside)
            let text = h.editor.textView

            copy(files: [below.appending(path: "é.png")])
            #expect(text.performDragOperation(Drag(board, over: text, at: 5)))
            try await h.until("dropped") { h.editor.text == "one\n\n![é](pics%20%281%29/é.png)two" }
            #expect(text.selectedRange() == NSRange(location: 7, length: 1))
            #expect(try names(folder) == ["pics (1)"])

            h.select(3)
            for name in ["my pic.jpg", "my pic 2.jpg"] {
                copy(files: [outside])
                text.paste(nil)
                try await h.until("pasted") { h.editor.text.contains("(\(name.replacing(" ", with: "%20")))") }
                #expect(try Data(contentsOf: folder.appending(path: name)) == jpeg)
            }
            #expect(h.editor.text.hasPrefix("one![my pic](my%20pic.jpg) ![my pic](my%20pic%202.jpg)\n\n"))
            #expect(try await widths(h, 3) == [6, 6, 5])
            #expect(FileManager.default.fileExists(atPath: outside.path))
        }
    }

    @Test func severalFilesStayInTheListItem() async throws {
        try await document("- a\n- b") { h, folder in
            let files = [UTType.gif, .bmp, .tiff, .heic].map { type in folder.appending(path: "x.\(type.preferredFilenameExtension!)") }
            for (file, type) in zip(files, [UTType.gif, .bmp, .tiff, .heic]) { try picture(40, 20, as: type).write(to: file) }
            copy(files: files)
            h.select(3)
            h.editor.textView.paste(nil)
            try await h.until("pasted") { h.editor.text == "- a![x](x.gif) ![x](x.bmp) ![x](x.tiff) ![x](x.heic)\n- b" }
            #expect(h.editor.textView.selectedRange() == NSRange(location: h.editor.text.utf16.count - 4, length: 0))
            #expect(try await widths(h, 4) == [40, 40, 40, 40])
            #expect(try await h.js("return document.querySelectorAll('li').length") as? Int == 2)
        }
    }

    @Test func everyFormatTakenIsShown() async throws {
        try await document("") { h, folder in
            let svg = Data("<svg xmlns='http://www.w3.org/2000/svg' width='40' height='20'/>".utf8)
            var files: [URL] = []
            for (name, type) in [("svg", nil), ("ico", .ico), ("avif", UTType("public.avif")), ("jpg", .jpeg), ("webp", .webP)] as [(String, UTType?)] {
                guard type.map({ (CGImageDestinationCopyTypeIdentifiers() as! [String]).contains($0.identifier) }) ?? true else { continue } // macOS cannot make one
                files.append(folder.appending(path: "x.\(name)"))
                try (type.map { picture(name == "ico" ? 32 : 40, name == "ico" ? 32 : 20, as: $0) } ?? svg).write(to: files.last!)
            }
            copy(files: files)
            h.editor.textView.paste(nil)
            #expect(try await widths(h, files.count)?.allSatisfy { $0 >= 32 } == true)
        }
    }

    /// What was possible before stays as it was.
    @Test func otherDropsAndPastes() async throws {
        try await document("a\n\n```\n\n```\n") { h, folder in
            let image = folder.appending(path: "a.png"), other = folder.appending(path: "b.txt"), text = h.editor.textView
            try picture(4, 4).write(to: image)
            try Data("x".utf8).write(to: other)
            copy(files: [other])
            #expect(text.performDragOperation(Drag(board, over: text, at: 0)))
            #expect(h.editor.text.hasPrefix(other.path))
            h.editor.load("a")
            copy(files: [image, other])
            text.paste(nil)
            #expect(h.editor.text.contains(image.path) && !h.editor.text.contains("!["))
            h.editor.load("```\n\n```")
            h.select(4)
            copy(files: [image])
            text.paste(nil)
            #expect(h.editor.text == "```\n\(image.path)\n```")
            h.editor.load("ab")
            copy([.string: Data("x".utf8)])
            #expect(text.performDragOperation(Drag(board, over: text, at: 1)))
            #expect(h.editor.text.count == 3 && h.editor.text.contains("x"))
            #expect(try names(folder) == ["a.png", "b.txt"])
        }
    }

    @Test func pictureInCodeChangesNothing() async throws {
        try await document("```\n\n```") { h, folder in
            h.select(4)
            copy([.png: picture(4, 4)])
            h.editor.textView.paste(nil)
            try await Task.sleep(for: .milliseconds(100))
            #expect(h.editor.text == "```\n\n```" && h.controller.window?.attachedSheet == nil)
            #expect(try names(folder).isEmpty)
        }
    }

    @Test func pastedTwiceStaysInOrder() async throws {
        try await document("") { h, folder in
            for size in [3000, 4] { // the second is ready long before the first
                copy([.tiff: picture(size, size, as: .tiff)])
                h.editor.textView.paste(nil)
            }
            try await h.until("pasted", .seconds(10)) { h.editor.text == "![](My-notes-image-1.png) ![](My-notes-image-2.png)" }
            #expect(try await widths(h, 2) == [3000, 4])
            // The caret is in the first one now.
            for size in [5, 6] {
                h.editor.textView.setSelectedRange(NSRange(location: 2, length: 0))
                copy([.png: picture(size, size)])
                h.editor.textView.paste(nil)
            }
            try await h.until("pasted") { h.editor.text.contains("image-4.png") }
            #expect(try await widths(h, 4) == [3000, 5, 6, 4])
        }
    }

    @Test func documentMovedOrClosedMeanwhile() async throws {
        try await document("a") { h, folder in
            let other = folder.deletingLastPathComponent().appending(path: "other")
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            let file = other.appending(path: "Moved.md")
            copy([.tiff: picture(3000, 2000, as: .tiff)])
            h.editor.textView.paste(nil)
            try FileManager.default.moveItem(at: folder.appending(path: "My notes.md"), to: file)
            h.document.fileURL = file
            try await h.until("pasted", .seconds(10)) { h.editor.text == "![](Moved-image-1.png)a" }
            #expect(try names(other) == ["Moved-image-1.png"] && names(folder).isEmpty)

            let editor = h.editor
            editor.textView.paste(nil)
            h.document.close()
            await editor.savingImages?.value
            #expect(editor.text == "![](Moved-image-1.png)a")
            #expect(try names(other) == ["Moved-image-1.png"])
        }
    }

    private func sheetText(_ h: Harness) async throws -> String {
        try await h.until("sheet") { h.controller.window?.attachedSheet != nil }
        let sheet = h.controller.window!.attachedSheet!
        func text(_ view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(text) }
        let found = text(sheet.contentView!).joined(separator: "\n")
        h.controller.window!.endSheet(sheet)
        return found
    }

    @Test func unsavedDocumentAsksToBeSaved() async throws {
        let h = try await Harness("a")
        defer { h.close() }
        copy([.png: picture(4, 4)])
        h.editor.textView.paste(nil)
        #expect(try await sheetText(h).contains("Save the document before you add images."))
        #expect(h.editor.text == "a")
    }

    @Test func failureLeavesEverythingAlone() async throws {
        try await document("a") { h, folder in
            let inside = folder.appending(path: "in.png"), outside = folder.deletingLastPathComponent().appending(path: "out.png")
            try picture(4, 4).write(to: inside)
            try picture(4, 4).write(to: outside)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            copy([.png: picture(4, 4)])
            h.editor.textView.paste(nil)
            #expect(try await sheetText(h).contains("permission"))
            copy(files: [inside, outside])
            h.editor.textView.paste(nil)
            #expect(try await sheetText(h).contains("out.png"))
            #expect(h.editor.text == "a" && h.editor.textView.undoManager?.canUndo == false)

            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            copy([.png: Data("no image".utf8)])
            h.editor.textView.paste(nil)
            #expect(try await sheetText(h).contains("can’t be read"))
            // The first copy goes when the second one fails.
            let gone = folder.deletingLastPathComponent().appending(path: "gone.png")
            try picture(4, 4).write(to: gone)
            let images = PastedImages.files([outside, gone])
            try FileManager.default.removeItem(at: gone)
            await #expect(throws: (any Error).self) { try await images.save(besides: folder.appending(path: "My notes.md")) }
            #expect(try names(folder) == ["in.png"])
        }
    }

    @Test func goesWhereItWasPastedWhateverIsTypedMeanwhile() async throws {
        try await document("one two") { h, folder in
            h.select(4, 3)
            copy([.tiff: picture(3000, 2000, as: .tiff)])
            h.editor.textView.paste(nil)
            h.select(0)
            h.type("x ")
            #expect(h.editor.text == "x one two")
            try await h.until("pasted", .seconds(10)) { h.editor.text == "x one ![two](My-notes-image-1.png)" }
            #expect(h.editor.textView.selectedRange() == NSRange(location: 2, length: 0))

            // Typing at the place itself goes on after the image.
            h.editor.load("")
            h.editor.textView.paste(nil)
            h.type("ab")
            try await h.until("pasted", .seconds(10)) { h.editor.text == "![](My-notes-image-2.png)ab" }
            #expect(h.editor.textView.selectedRange().location == h.editor.text.utf16.count)

            // Code by now: nothing is left behind.
            h.editor.load("")
            h.editor.textView.paste(nil)
            h.select(0)
            h.editor.update(to: "```\n\n```")
            try await Task.sleep(for: .seconds(1))
            #expect(h.editor.text == "```\n\n```")
            #expect(try names(folder) == ["My-notes-image-1.png", "My-notes-image-2.png"])
        }
    }
}
