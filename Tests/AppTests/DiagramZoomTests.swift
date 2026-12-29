import AppKit
import Testing
@testable import AppCore
@testable import PreviewCore

/// Clicks, keys and scrolling are events sent to the view, because the page ignores clicks that a script makes.
@MainActor @Suite(.serialized) struct DiagramZoomTests {
    private static let diagram = "```mermaid\nflowchart LR\n  A[Start] --> B[End]\n```"
    private static let large = "```mermaid\nflowchart LR\n" + (0..<40).map { "  A\($0)[Step number \($0)] --> A\($0 + 1)\n  A\($0) --> B\($0)\n" }.joined() + "```"

    private func mouse(_ h: Harness, _ type: NSEvent.EventType, _ x: Double, _ y: Double, clicks: Int = 1) {
        let event = NSEvent.mouseEvent(with: type, location: h.preview.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: h.controller.window!.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        switch type {
        case .leftMouseDown: h.preview.mouseDown(with: event)
        case .leftMouseUp: h.preview.mouseUp(with: event)
        default: h.preview.mouseDragged(with: event)
        }
    }
    private func click(_ h: Harness, _ x: Double, _ y: Double) { mouse(h, .leftMouseDown, x, y); mouse(h, .leftMouseUp, x, y) }
    private func click(_ h: Harness, _ selector: String) async throws {
        let p = try #require(try await h.js("const r = document.querySelector('\(selector)').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]") as? [Double])
        click(h, p[0], p[1])
    }
    private func press(_ h: Harness, _ key: String, _ code: UInt16) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: h.controller.window!.windowNumber,
                                         context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
            if type == .keyDown { h.preview.keyDown(with: event) } else { h.preview.keyUp(with: event) }
        }
    }

    private func isOpen(_ h: Harness) async throws -> Bool { try await h.js("return !!document.querySelector('#zoom:modal')") as? Bool == true }
    private func open(_ h: Harness) async throws {
        h.controller.window!.makeFirstResponder(h.preview)
        try await click(h, ".diagram > img")
        try await h.until("enlarged") { try await isOpen(h) }
    }
    private func closed(_ h: Harness, _ how: String) async throws { try await h.until("closed by \(how)") { try await !isOpen(h) } }
    /// x, y, width and height of the enlarged diagram, then the size of the window.
    private func place(_ h: Harness) async throws -> [Double] {
        try #require(try await h.js("const r = document.querySelector('#zoom > img').getBoundingClientRect(); return [r.x, r.y, r.width, r.height, innerWidth, innerHeight]") as? [Double])
    }
    private func document(_ diagram: String = diagram) async throws -> Harness {
        let h = try await Harness("Text\n\n\(diagram)\n\n" + String(repeating: "More\n\n", count: 100))
        try await h.preview.finishDrawings()
        return h
    }

    @Test func fitsTheWindowAndLeavesThePageAlone() async throws {
        let h = try await document(Self.large)
        defer { h.close() }
        #expect(try await h.js("return getComputedStyle(document.querySelector('.diagram > img')).cursor") as? String == "zoom-in")
        let page = "return [scrollY, document.documentElement.scrollHeight, document.querySelector('.diagram > img').getBoundingClientRect().y]"
        let before = try await h.js(page) as? [Double]
        try await open(h)
        let p = try await place(h)
        #expect(p[2] <= p[4] - 47 && p[3] <= p[5] - 47 && max(p[2] / p[4], p[3] / p[5]) > 0.8, "\(p)")
        #expect(abs(p[0] + p[2] / 2 - p[4] / 2) < 1 && abs(p[1] + p[3] / 2 - p[5] / 2) < 1)
        #expect(try await h.js("const i = document.querySelector('#zoom > img'); return i.src.startsWith('data:image/svg+xml,') && i.complete && i.naturalWidth > 1000") as? Bool == true)
        #expect(try await h.js(page) as? [Double] == before)
        h.controller.window!.setContentSize(NSSize(width: 700, height: 500))
        try await h.until("fitted again") { let p = try await place(h); return p[4] < 400 && p[2] <= p[4] - 47 && p[2] > p[4] * 0.8 }
        press(h, "\u{1b}", 53)
        try await closed(h, "Escape")
        #expect(try await h.pageMatchesText())
    }

    @Test func zoomsWithKeysAndScrolling() async throws {
        let h = try await document()
        defer { h.close() }
        try await open(h)
        let fitted = try await place(h)
        press(h, "+", 24)
        try await h.until("larger") { try await abs(place(h)[2] / fitted[2] - 1.25) < 0.01 }
        press(h, "-", 27)
        press(h, "-", 27)
        try await h.until("smaller") { try await abs(place(h)[2] / fitted[2] - 0.8) < 0.01 }
        press(h, "0", 29)
        try await h.until("fitted") { try await place(h) == fitted }

        // The point under the pointer stays.
        let x = fitted[0] + fitted[2] / 4, y = fitted[1] + fitted[3] / 4
        let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 40, wheel2: 0, wheel3: 0))
        let window = h.controller.window!, screen = window.convertPoint(toScreen: h.preview.convert(NSPoint(x: x, y: y), to: nil))
        scroll.location = CGPoint(x: screen.x, y: NSScreen.screens[0].frame.height - screen.y)
        let event = try #require(NSEvent(cgEvent: scroll))
        h.preview.scrollWheel(with: event)
        try await h.until("zoomed by scrolling") { try await place(h)[2] > fitted[2] * 1.05 }
        #expect(try await h.js("return scrollY") as? Double == 0)
        for _ in 0..<40 { press(h, "+", 24) }
        try await Task.sleep(for: .milliseconds(200))
        let most = try await place(h)
        #expect(most[2] < fitted[2] * 5)
        for _ in 0..<60 { press(h, "-", 27) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await place(h)[2] > 20)
    }

    @Test func movesByDraggingWithoutClosingOrLosingIt() async throws {
        let h = try await document()
        defer { h.close() }
        try await open(h)
        let p = try await place(h), x = p[4] / 2, y = p[5] / 2
        mouse(h, .leftMouseDown, x, y)
        mouse(h, .leftMouseDragged, x + 30, y + 20)
        mouse(h, .leftMouseUp, x + 30, y + 20)
        try await h.until("moved") { let q = try await place(h); return abs(q[0] - p[0] - 30) < 1 && abs(q[1] - p[1] - 20) < 1 }
        // Beside the diagram too, and far past the edge.
        mouse(h, .leftMouseDown, 5, 5)
        mouse(h, .leftMouseDragged, 3000, 3000)
        mouse(h, .leftMouseUp, 3000, 3000)
        try await h.until("at the edge") { let q = try await place(h); return q[0] > p[0] + 60 && q[0] < q[4] && q[1] < q[5] }
        press(h, "\u{F702}", 123)
        try await h.until("moved by a key") { try await place(h)[0] < p[4] - 1 }
        #expect(try await isOpen(h))
        #expect(!h.preview.hasSelection)
    }

    @Test func manyWaysOut() async throws {
        let h = try await document()
        defer { h.close() }
        try await open(h)
        click(h, 5, 5)
        try await closed(h, "a click beside it")
        try await open(h)
        try await click(h, "#zoom > button")
        try await closed(h, "the button")

        _ = try await h.js("document.querySelector('.diagram > img').focus()")
        press(h, "\r", 36)
        try await h.until("opened by Return") { try await isOpen(h) }
        #expect(try await h.js("return document.querySelectorAll('#zoom').length") as? Int == 1)
        let find = NSMenuItem()
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        h.controller.previewPane.performFindPanelAction(find)
        try await closed(h, "Find")
        try await open(h)
        h.controller.previewPane.willFind()
        await h.controller.previewPane.selectFirst(FindRules(query: "More")) // typed in a bar that was open already
        try await closed(h, "a search")
        #expect(h.preview.hasSelection)
        h.controller.window!.makeFirstResponder(h.preview)

        try await open(h)
        h.select((h.editor.text as NSString).range(of: "Text").location)
        h.type("Other ")
        try await h.settle()
        #expect(try await isOpen(h), "an edit elsewhere")
        h.select((h.editor.text as NSString).range(of: "End]").location)
        h.type("The ")
        try await closed(h, "a new drawing")
        try await open(h)
        h.editor.textView.selectAll(nil)
        h.type("nothing")
        try await closed(h, "its removal")
    }

    @Test func escapeClosesItFromTheSourceToo() async throws {
        let h = try await document()
        defer { h.close() }
        func escape() { h.editor.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }
        try await open(h)
        h.controller.window!.makeFirstResponder(h.editor.textView)
        escape()
        try await closed(h, "Escape in the source")
        #expect(h.controller.window!.firstResponder === h.editor.textView)

        // Nor does an edit take the keyboard away.
        try await open(h)
        h.controller.window!.makeFirstResponder(h.editor.textView)
        h.select((h.editor.text as NSString).range(of: "End]").location)
        h.type("The ")
        try await closed(h, "a new drawing")
        try await h.settle()
        #expect(h.controller.window!.firstResponder === h.editor.textView)
    }

    @Test func aDoubleClickOpensItToo() async throws {
        let h = try await Harness(Self.diagram + "\n\n" + String(repeating: "More\n\n", count: 100))
        defer { h.close() }
        try await h.preview.finishDrawings()
        // At the edge of the diagram, where the second click is beside the enlarged one.
        let p = try #require(try await h.js("const r = document.querySelector('.diagram > img').getBoundingClientRect(); return [r.x + r.width / 2, r.y + 2]") as? [Double])
        click(h, p[0], p[1])
        try await h.until("enlarged") { try await isOpen(h) }
        #expect(try await place(h)[1] > p[1])
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { mouse(h, type, p[0], p[1], clicks: 2) }
        try await Task.sleep(for: .milliseconds(150))
        #expect(try await isOpen(h))
    }

    /// Neither ordinary images nor what the document makes look like a diagram.
    @Test func onlyDrawnDiagramsAreEnlarged() async throws {
        let svg = "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='200' height='100'/%3E"
        let h = try await Harness("<div class=\"drawing diagram drawn\"><img class=fake src=\"\(svg)\" width=200 height=100></div>\n\n\(Self.diagram)")
        defer { h.close() }
        try await h.preview.finishDrawings()
        try await click(h, "img.fake")
        _ = try await h.js("document.querySelector('.diagram > img:not(.fake)').click()")
        try await Task.sleep(for: .milliseconds(150))
        #expect(try await !isOpen(h))
        try await click(h, ".diagram > img:not(.fake)")
        try await h.until("enlarged") { try await isOpen(h) }
        if let path = ProcessInfo.processInfo.environment["ZOOM_PNG"] {
            let image = try await h.preview.takeSnapshot(configuration: nil)
            try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
        }
    }
}
