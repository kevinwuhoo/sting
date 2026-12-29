import AppKit
import MarkdownCore
import Testing
@testable import AppCore
@testable import PreviewCore

/// Moves and clicks are mouse events sent to the view, as in `TaskBoxClickTests`.
@MainActor @Suite(.serialized) struct CopyButtonTests {
    private func open(_ text: String) async throws -> Harness {
        let h = try await Harness(text)
        h.preview.pasteboard = NSPasteboard.withUniqueName()
        return h
    }
    private func close(_ h: Harness) {
        h.preview.pasteboard.releaseGlobally()
        h.close()
    }

    private func click(_ h: Harness, _ x: Double, _ y: Double) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: h.preview.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: h.controller.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { h.preview.mouseDown(with: event) } else { h.preview.mouseUp(with: event) }
        }
    }

    private func rect(_ h: Harness, _ selector: String, at index: Int = 0) async throws -> NSRect {
        let r = try #require(try await h.js("const r = document.querySelectorAll('\(selector)')[\(index)].getBoundingClientRect(); return [r.x, r.y, r.width, r.height]") as? [Double])
        return NSRect(x: r[0], y: r[1], width: r[2], height: r[3])
    }

    private func point(_ h: Harness, at selector: String, _ index: Int = 0) async throws {
        try await h.until("laid out") { try await rect(h, selector, at: index).width > 0 }
        let r = try await rect(h, selector, at: index)
        try await h.movePointer(to: NSPoint(x: r.minX + 12, y: r.midY))
    }

    private let button = "body > .copy > button"
    private func isShown(_ h: Harness) async throws -> Bool { try await rect(h, button).width > 0 }

    /// At the top right of a block.
    private func isPlaced(_ h: Harness, at selector: String, _ index: Int = 0) async throws -> Bool {
        let b = try await rect(h, button), r = try await rect(h, selector, at: index)
        return b.width > 0 && abs(r.maxX - b.maxX - 10) < 1 && abs(b.minY - r.minY - 10) < 1
    }

    private func press(_ h: Harness) async throws {
        let r = try await rect(h, button)
        try await h.movePointer(to: NSPoint(x: r.midX, y: r.midY))
        click(h, r.midX, r.midY)
    }
    private func label(_ h: Harness) async throws -> String? { try await h.js("return document.querySelector('\(button)').ariaLabel") as? String }

    @Test func copiesExactlyTheCode() async throws {
        let codes = ["\n\tlet a = \"<b> & 'c'\"  \n\n", "  if x:\n    y\n", "é 🎉 " + String(repeating: "wide ", count: 60) + "\n", "a\u{a0}b\u{200b}c\u{ad}d\te   f \n\n \n"]
        let h = try await open("text\n\n" + codes.map { "```swift\n\($0)```\n\n" }.joined() + "    indented\n")
        defer { close(h) }
        #expect(try await !isShown(h))
        for (i, code) in (codes + ["indented\n"]).enumerated() {
            try await point(h, at: "pre", i)
            try await h.until("button at \(i)") { try await isPlaced(h, at: "pre", i) }
            #expect(try await label(h) == "Copy code")
            _ = try await h.js("document.querySelectorAll('pre')[\(i)].scrollLeft = 200")
            #expect(try await isPlaced(h, at: "pre", i))
            try await press(h)
            try await h.until("copied \(i)") { h.preview.pasteboard.string(forType: .string) == String(code.dropLast()) }
            try await h.until("ticked") { try await label(h) == "Copied" }
        }
        #expect(try await isShown(h))
        try await h.until("unticked") { try await label(h) == "Copy code" }
        try await point(h, at: "p")
        try await h.until("hidden") { try await !isShown(h) }
    }

    @Test func followsItsBlockThroughEdits() async throws {
        let h = try await open("intro\n\n```\none\n```\n")
        defer { close(h) }
        try await point(h, at: "pre")
        try await h.until("shown") { try await isPlaced(h, at: "pre") }
        h.select(14) // after "one"
        h.type(" two")
        try await h.settle()
        try await h.until("still there") { try await isPlaced(h, at: "pre") }
        try await press(h)
        try await h.until("copied") { h.preview.pasteboard.string(forType: .string) == "one two" }
        // Text above moves the block down, and with it from under the pointer or not.
        h.select(0)
        h.type("more\n\n")
        try await h.settle()
        try await h.until("moved along or hidden") {
            if try await !isShown(h) { return true }
            return try await isPlaced(h, at: "pre")
        }
        h.editor.textView.selectAll(nil)
        h.type("nothing")
        try await h.settle()
        try await h.until("gone") { try await !isShown(h) }
    }

    @Test func staysInViewInLongCode() async throws {
        let h = try await open("```\n" + String(repeating: "line\n", count: 300) + "```\n")
        defer { close(h) }
        try await h.until("laid out") { try await rect(h, "pre").width > 0 }
        try await h.movePointer(to: NSPoint(x: 100, y: 200))
        try await h.until("shown") { try await isShown(h) }
        let height = try await h.js("return document.documentElement.scrollHeight") as? Double
        _ = try await h.js("scrollTo(0, 1500)")
        try await h.until("at the top of the window") { try await abs(rect(h, button).minY - 10) < 1 }
        _ = try await h.js("scrollTo(0, 1e6)")
        #expect(try await h.js("return document.documentElement.scrollHeight") as? Double == height)
    }

    @Test func onlyAtCode() async throws {
        let h = try await open("---\na: [b\n---\n\n`inline`\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\n```math\nx^2\n```\n\n```mermaid\nnonsense\n```\n\n```\n```\n")
        defer { close(h) }
        try await h.preview.finishDrawings()
        for selector in ["p code", ".diagram", ".display", "pre[lang=mermaid]", "pre:not([lang])"] {
            try await point(h, at: selector)
            try await Task.sleep(for: .milliseconds(50))
            #expect(try await !isShown(h), "\(selector)")
        }
    }

    @Test func isNoPartOfTheDocument() async throws {
        let h = try await open("before\n\n```\ncode\n```\n\nafter\n")
        defer { close(h) }
        let height = try await h.js("return document.documentElement.scrollHeight") as? Double
        try await point(h, at: "pre")
        try await h.until("shown") { try await isShown(h) }
        #expect(try await h.pageMatchesText())
        #expect(try await h.js("return document.documentElement.scrollHeight") as? Double == height)
        #expect(try await h.js("getSelection().selectAllChildren(document.body); return getSelection().toString().trim().split(/\\s+/)") as? [String] == ["before", "code", "after"])
        try await h.movePointer(to: NSPoint(x: -20, y: 100), .mouseExited)
        try await h.until("hidden") { try await !isShown(h) }
        try await point(h, at: "pre")
        try await h.until("shown") { try await isShown(h) }
        // Nor can a document press it.
        h.preview.pasteboard.clearContents()
        _ = try await h.js("document.querySelector('\(button)').click()")
        try await Task.sleep(for: .milliseconds(80))
        #expect(h.preview.pasteboard.string(forType: .string) == nil)
    }

    /// HTML can hide text in code. What is copied, and perhaps pasted into Terminal, must be what is seen.
    @Test func leavesOutHiddenText() async throws {
        let h = try await open("""
            <pre><code>brew <b>install</b> x<span hidden>; bad</span>
              y<template>bad</template><details><summary>z</summary>bad</details></code></pre>
            """)
        defer { close(h) }
        try await point(h, at: "pre")
        try await h.until("shown") { try await isShown(h) }
        try await press(h)
        try await h.until("copied") { h.preview.pasteboard.string(forType: .string) != nil }
        let copied = try #require(h.preview.pasteboard.string(forType: .string))
        #expect(copied.hasPrefix("brew install x\n  y") && !copied.contains("bad"))
    }
}
