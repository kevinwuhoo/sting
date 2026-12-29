import AppKit
import MarkdownCore
import Testing
@testable import AppCore
@testable import PreviewCore

@MainActor @Suite(.serialized) struct EmojiNameTests {
    init() {
        useOwnSettings()
        Preference.emojiNames.isOn = true
    }

    private func key(_ code: UInt16, _ characters: String, _ h: Harness) {
        h.editor.textView.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: h.controller.window!.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }
    private func type(_ s: String, _ h: Harness) { for c in s { h.type(String(c)) } }
    private func names(_ h: Harness) -> [String] { h.editor.textView.insertMenu?.items.map(\.title) ?? [] }

    @Test func thePreviewShowsTheEmojiAndTheSourceKeepsTheName() async throws {
        let text = "# :rocket: Go\n\n:tada: `:tada:`\n", h = try await Harness(text)
        defer { h.close() }
        try await h.until("the emoji") { try await h.js("return document.querySelector('main').textContent.includes('🎉 :tada:') && document.getElementById('rocket-go')?.textContent === '🚀 Go'") as? Bool == true }
        #expect(h.editor.text == text)
        let page = String(decoding: try await HTMLExport.page(for: TextSnapshot(copying: text as NSString), as: GFMDialect(), named: "Name", folder: nil, allowsRemoteImages: false), as: UTF8.self)
        #expect(page.contains("🎉 <code>:tada:</code>") && page.contains("🚀 Go"))
        let print = try await PrintPage.load(TextSnapshot(copying: text as NSString), as: GFMDialect(), folder: nil, allowsRemoteImages: false, paper: NSSize(width: 595, height: 842))
        #expect(try await print.call("return document.querySelector('main').textContent.includes('🎉 :tada:')") as? Bool == true)
    }

    @Test func insertsTheNameWithTheKeyboard() async throws {
        let h = try await Harness(""), view = h.editor.textView, undo = h.document.undoManager!
        defer { h.close() }
        type("Done :t", h)
        #expect(!view.isInsertMenuVisible && !view.insertMenuHandles(#selector(NSResponder.insertNewline(_:))))
        type("a", h)
        #expect(view.isInsertMenuVisible && names(h).contains("tada") && h.controller.window!.firstResponder === view && view.visibleRect.contains(view.insertMenu!.frame))
        if let path = ProcessInfo.processInfo.environment["STING_SHOTS"], let image = h.editor.bitmapImageRepForCachingDisplay(in: h.editor.bounds) {
            h.editor.cacheDisplay(in: h.editor.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: path + "/emoji.png"))
        }
        type("d", h)
        #expect(names(h) == ["tada"])
        try await h.until("undo group") { undo.groupingLevel == 0 }
        key(36, "\r", h)
        #expect(h.editor.text == "Done :tada:" && view.selectedRange().location == 11 && !view.isInsertMenuVisible && !view.insertMenuOverlay.isOpen)
        try await h.until("undo group") { undo.groupingLevel == 0 }
        undo.undo()
        #expect(h.editor.text == "Done :tad" && !view.isInsertMenuVisible)
        try await h.settle()
    }

    @Test func staysOutOfTheWay() async throws {
        let h = try await Harness(""), view = h.editor.textView, window = h.controller.window!
        defer { h.close(); Preference.emojiNames.isOn = true }
        for leave in [{ self.key(53, "\u{1B}", h) }, { h.select(0) }, { view.moveLeft(nil) }, { self.type(" ", h) }, { self.type("da:", h) }, { window.resignKey() }, { h.editor.update(to: "zero") }, { view.selectAll(nil) }] {
            h.editor.update(to: "")
            type(":ta", h)
            #expect(view.isInsertMenuVisible)
            leave()
            #expect(!view.isInsertMenuVisible && !view.insertMenuOverlay.isOpen)
        }
        for text in ["Note:ta", "10:30", "`:ta", ":D", ":taq"] {
            h.editor.update(to: "")
            type(text, h)
            #expect(!view.isInsertMenuVisible, "\(text)")
        }
        // A typo hides it until it is deleted.
        view.deleteBackward(nil)
        #expect(view.isInsertMenuVisible)
        Preference.emojiNames.isOn = false
        #expect(!view.isInsertMenuVisible)
        h.editor.update(to: "")
        type(":ta", h)
        #expect(!view.insertMenuOverlay.isOpen)
        try await h.settle()
    }
}
