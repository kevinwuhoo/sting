import AppKit
import Testing
import UniformTypeIdentifiers
@testable import AppCore
@testable import PreviewCore
@testable import SourceEditing

/// Not tests: these make the clips and pictures of the guide. `scripts/guide-clips.sh` runs them.
@MainActor struct GuideClips {
    nonisolated static let folder = ProcessInfo.processInfo.environment["GUIDE_CLIPS"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    nonisolated static let looks = folder == nil ? [] : [false, true]

    private func film(_ name: String, _ text: String, _ isDark: Bool, _ width: Double = 760, _ height: Double = 300,
                      _ layout: DocumentWindowController.Layout = .split, at url: URL? = nil, act: (Film) async throws -> Void) async throws {
        let h = if let url { try await Harness(contentsOf: url) } else { try await Harness(text) }
        defer { h.close() }
        let film = try await Film(h, "\(name)-\(isDark ? "dark" : "light")", in: Self.folder!, isDark: isDark, size: NSSize(width: width, height: height), layout: layout)
        try await act(film)
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func completing(isDark: Bool) async throws {
        try await film("completing", "## Packing\n\n- Tent", isDark, 760, 230) { f in
            let newline = #selector(NSResponder.insertNewline(_:))
            f.h.select(f.h.editor.utf16Count)
            try await f.start()
            try await f.pause(0.6)
            try await f.press("Return", newline)
            try await f.type("Stove")
            try await f.press("Return", newline)
            try await f.type("Gas")
            try await f.press("Tab", #selector(NSResponder.insertTab(_:)))
            try await f.type(" (")
            try await f.pause(0.6)
            try await f.type("2 cans)")
            try f.poster()
            try await f.pause(0.3)
            try await f.press("Return", newline)
            try await f.press("Return", newline)
            try await f.type("Map")
            try await f.pause(2)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func formattingBar(isDark: Bool) async throws {
        try await film("formatting-bar", "## Ferry times\n\nBoats go every hour from six.\n\nTickets are sold on board.\n\nThe last ferry leaves at noon on Sunday.\n", isDark, 760, 230) { f in
            let view = f.h.editor.textView
            try await f.start()
            try await f.pause(0.4)
            try await f.drag(over: "at noon")
            try await f.h.until("bar") { view.isBarVisible }
            try await f.pause(0.9)
            try f.poster()
            let bold = try #require(view.formatBar?.subviews.compactMap { $0 as? NSSegmentedControl }.first)
            let button = NSRect(x: 0, y: 0, width: bold.bounds.width / CGFloat(bold.segmentCount), height: bold.bounds.height)
            try await f.movePointer(to: f.center(of: button, in: bold), over: 0.7)
            try await f.click()
            view.apply(.bold)
            try await f.pause(2.4)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func insertMenu(isDark: Bool) async throws {
        try await film("insert-menu", "", isDark, 760, 425) { f in
            let view = f.h.editor.textView
            f.h.select(f.h.editor.utf16Count)
            try await f.start()
            try await f.pause(0.6)
            try await f.type("/")
            try await f.h.until("menu") { view.isInsertMenuVisible }
            try await f.pause(0.8)
            try f.poster()
            try await f.pause(0.6)
            try await f.type("tab", every: 0.22)
            try await f.pause(0.7)
            try await f.press("Return", #selector(NSResponder.insertNewline(_:)))
            try await f.type("Item")
            try await f.pause(2.2)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func linkSuggestions(isDark: Bool) async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Ferry times.md", "Packing list.md", "Places to eat.md"] { try Data("# \(name)\n".utf8).write(to: folder.appending(path: name)) }
        try FileManager.default.createDirectory(at: folder.appending(path: "Maps"), withIntermediateDirectories: true)
        let file = folder.appending(path: "Trip.md")
        try Data("## Before you go\n\n".utf8).write(to: file)
        try await film("link-suggestions", "", isDark, 760, 260, at: file) { f in
            let view = f.h.editor.textView
            f.h.select(f.h.editor.utf16Count)
            try await f.start()
            try await f.pause(0.5)
            try await f.type("Check [the list](")
            try await f.h.until("list") { view.isInsertMenuVisible }
            try await f.pause(0.9)
            try f.poster()
            try await f.pause(0.5)
            try await f.type("pa", every: 0.25)
            try await f.pause(0.8)
            try await f.press("Return", #selector(NSResponder.insertNewline(_:)))
            try await f.type(".")
            try await f.pause(2.2)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func tableBar(isDark: Bool) async throws {
        try await film("table-bar", "## Ferry times\n\nBoats go all year.\n\n| From    | Leaves |\n| ------- | ------ |\n| Harbour | 9:05   |\n| Island  | 12:00  |\n\n", isDark, 760, 290) { f in
            let view = f.h.editor.textView
            try await f.start()
            try await f.pause(0.4)
            let cell = f.location(of: "9:05", end: true)
            try await f.movePointer(to: f.place(of: cell), .iBeam, over: 0.8)
            try await f.click()
            f.h.select(cell)
            try await f.h.until("bar") { view.isTableBarVisible }
            try await f.pause(1)
            try f.poster()
            for command in [TableCommand.alignRight, .headerRow] {
                let (control, segment) = try #require(view.tableBar).button(command), width = control.bounds.width / CGFloat(control.segmentCount)
                try await f.movePointer(to: f.center(of: NSRect(x: width * CGFloat(segment), y: 0, width: width, height: control.bounds.height), in: control), over: 0.7)
                try await f.pause(0.2)
                try await f.click()
                view.applyFromTableBar(command, keepsPlace: true)
                try await f.pause(1.4)
            }
            try await f.pause(1)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func pasting(isDark: Bool) async throws {
        let board = NSPasteboard.withUniqueName() // the real one belongs to the user
        defer { board.releaseGlobally() }
        try await film("pasting", "", isDark, 760, 330) { f in
            let view = f.h.editor.textView
            @MainActor func paste(_ html: String, from place: String) async throws {
                f.say("Copied from \(place)")
                try await f.pause(1.3)
                board.clearContents()
                board.setString(html, forType: .html)
                try await f.press("⌘V") { #expect(view.pasteMarkdown(from: board)) }
                try await f.pause(1.6)
            }
            try await f.start()
            try await f.pause(0.4)
            try await paste("<h2>Before you go</h2><ul><li>Book the <b>early</b> ferry</li><li>See the <a href='https://example.com/map'>map</a></li></ul>", from: "a web page")
            for _ in 0..<3 { try await f.press("Return", #selector(NSResponder.insertNewline(_:))) }
            try await paste("<table><tr><td>From</td><td>Leaves</td></tr><tr><td>Harbour</td><td align=right>9:05</td></tr><tr><td>Island</td><td align=right>12:00</td></tr></table>", from: "a spreadsheet")
            try f.poster()
            try await f.pause(1.2)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func tableButtons(isDark: Bool) async throws {
        try await film("table-buttons", "## Ferry times\n\n| From    | Leaves |\n| ------- | ------ |\n| Harbour | 9:05   |\n| Island  | 12:00  |\n\n", isDark, 760, 250) { f in
            let view = f.h.editor.textView
            try await f.start()
            try await f.pause(0.3)
            try await f.hover(to: f.place(of: f.location(of: "9:05")), over: 0.8)
            try await f.h.until("buttons") { view.tableButtons.contains { !$0.isHidden } }
            try await f.pause(0.8)
            try f.poster()
            let row = view.tableButtons[0], column = view.tableButtons[1]
            try await f.hover(to: f.center(of: row.bounds, in: row))
            try await f.pause(0.2)
            try await f.click()
            #expect(row.accessibilityPerformPress())
            try await f.pause(0.5)
            try await f.type("Lighthouse")
            try await f.pause(0.6)
            try await f.hover(to: f.place(of: f.location(of: "9:05")))
            try await f.pause(0.3)
            try await f.hover(to: f.center(of: column.bounds, in: column))
            try await f.pause(0.2)
            try await f.click()
            #expect(column.accessibilityPerformPress())
            try await f.pause(0.5)
            try await f.type("Price")
            try await f.pause(2.2)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func wrappedItems(isDark: Bool) async throws {
        let text = "- Book the ferry early, because the morning one is often full\n- Rent bikes at the harbour\n  - Ask for a child seat, since they only have a few of them\n"
        defer { Preference.listIndent.isOn = true }
        for isOn in [true, false] {
            Preference.listIndent.isOn = isOn
            try await film("wrapped-items-\(isOn ? "on" : "off")", text, isDark, 520, 118, .editor) { f in
                f.h.controller.window!.makeFirstResponder(nil)
                try await f.pause(0.3)
                try await f.still()
            }
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func doubleClick(isDark: Bool) async throws {
        let text = "## Day 2\n\nTake the early ferry to the island.\n\nWalk to the lighthouse and have lunch there.\n\nThe ferry back leaves at six.\n"
        try await film("double-click", text, isDark, 760, 250) { f in
            let lunch = try await f.placeInPreview(Film.word("lunch"))
            try await f.start()
            try await f.pause(0.4)
            try await f.movePointer(to: lunch, .iBeam, over: 0.9)
            try await f.pause(0.3)
            try await f.clickInPreview(at: lunch, clicks: 2)
            try await f.h.until("caret") { f.h.editor.textView.selectedRange().location == f.location(of: "lunch") }
            f.say("Double-click")
            try await f.pause(1)
            try f.poster()
            try await f.pause(0.3)
            f.say(nil)
            try await f.type("a late ")
            try await f.pause(2.2)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func reopening(isDark: Bool) async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder); Preference.resume.isOn = true }
        let file = folder.appending(path: "Trip.md")
        let days = ["Harbour", "Lighthouse", "Old town", "Beaches", "Market", "North coast", "Museum", "Ferry home"]
        try Data(("# Island trip\n\n" + days.enumerated().map { "## Day \($0 + 1): \($1)\n\nPlans, addresses and opening times.\n\n- Morning\n- Afternoon\n- Evening\n" }.joined(separator: "\n")).utf8).write(to: file)
        try await film("reopening.1", "", isDark, 760, 260, at: file) { f in
            f.h.editor.contentView.scroll(to: .zero)
            try await f.pause(0.4)
            try await f.start()
            try await f.pause(0.7)
            let end = 595.0 // the heading of day 5 is in view in both panes
            for i in 1...75 {
                let t = Double(i) / 75
                f.h.editor.contentView.scroll(to: NSPoint(x: 0, y: end * t * t * (3 - 2 * t)))
                try await f.pause(1 / 60)
            }
            try await f.pause(0.4)
            let place = f.location(of: "Day 5: Market", end: true)
            try await f.movePointer(to: f.place(of: place), .iBeam)
            try await f.click()
            f.h.select(place)
            try await f.pause(0.9)
            f.hidePointer()
            f.say("⌘W closes the file")
            try await f.pause(1.4)
            try await f.stop()
        }
        try await film("reopening.2", "", isDark, 760, 260, at: file) { f in
            #expect(f.h.editor.textView.selectedRange().location == f.location(of: "Day 5: Market", end: true))
            f.say("Opened again")
            try await f.start()
            try await f.pause(1)
            try f.poster()
            try await f.pause(2.2)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func movingLines(isDark: Bool) async throws {
        try await film("moving-lines", "## Before you go\n\n1. Pack\n2. Book the ferry\n    - Morning, if possible\n3. Rent bikes\n", isDark, 760, 230) { f in
            let view = f.h.editor.textView
            f.h.select(f.location(of: "Pack", end: true))
            try await f.start()
            try await f.pause(0.8)
            try f.poster()
            for _ in 0..<2 {
                try await f.press("⌃⌘↓") { view.moveLineDown(nil) }
                try await f.pause(0.4)
            }
            try await f.press("⌃⌘↑") { view.moveLineUp(nil) }
            try await f.pause(2)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func typingATable(isDark: Bool) async throws {
        try await film("typing-a-table", "## Ferry times\n\n| From | Leaves |\n|---|---|\n| Harbour | 9:05", isDark, 760, 230) { f in
            let tab = #selector(NSResponder.insertTab(_:))
            f.h.select(f.h.editor.utf16Count)
            try await f.start()
            try await f.pause(0.8)
            try await f.press("Tab", tab)
            try await f.type("Lighthouse")
            try await f.press("Tab", tab)
            try await f.type("12:00")
            try await f.pause(0.5)
            try f.poster()
            try await f.pause(0.3)
            for _ in 0..<2 { try await f.press("Return", #selector(NSResponder.insertNewline(_:))) }
            try await f.pause(2)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func diagram(isDark: Bool) async throws {
        let text = "How a page gets on the site:\n\n```mermaid\nflowchart LR\n  Draft --> Review --> Publish\n```\n\nAsk Sam if something is unclear.\n"
        try await film("diagram", text, isDark, 760, 300, .preview) { f in
            let h = f.h, window = h.controller.window!
            @MainActor func key(_ characters: String, _ code: UInt16) {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
                    if type == .keyDown { h.preview.keyDown(with: event) } else { h.preview.keyUp(with: event) }
                }
            }
            try await h.preview.finishDrawings()
            window.makeFirstResponder(h.preview)
            try await f.pause(0.5)
            let place = try await f.placeInPreview("const r = document.querySelector('.diagram > img').getBoundingClientRect();")
            try await f.start()
            try await f.pause(0.5)
            let edge = try await f.placeInPreview("const b = document.querySelector('.diagram > img').getBoundingClientRect(), r = { x: b.x, y: b.bottom, width: 0, height: 0 };")
            try await f.movePointer(to: place, over: 0.8) { if $0.y > edge.y { f.cursor = .zoomIn } }
            try await f.pause(0.2)
            try await f.clickInPreview(at: place)
            try await h.until("enlarged") { try await h.js("return !!document.querySelector('#zoom:modal')") as? Bool == true }
            f.cursor = .zoomOut // the pointer is now beside the diagram
            try await f.pause(1.2)
            try f.poster()
            f.hidePointer()
            for _ in 0..<2 { try await f.press("+") { key("+", 24) } }
            try await f.pause(0.4)
            try await f.press("Escape") { key("\u{1b}", 53) }
            try await f.pause(1.4)
            try await f.stop()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func blockedImages(isDark: Bool) async throws {
        try await film("blocked-images", "## Where to eat\n\nThe café at the harbour opens at seven.\n\n![Harbour](https://example.com/harbour.png)\n", isDark, 760, 175) { f in
            try await f.h.until("notice") { f.h.controller.previewPane.imageNotice != nil }
            try await f.pause(0.5)
            try await f.still()
        }
    }

    @Test(.enabled(if: folder != nil), arguments: looks) func settings(isDark: Bool) async throws {
        Harness.startApp()
        Film.lookActive
        let apps = DefaultApps.system
        defer { DefaultApps.system = apps }
        let markdown = MarkdownFileType(type: UTType(filenameExtension: "md")!, extensions: ["md", "markdown", "mdown", "mkd"])
        let mdx = MarkdownFileType(type: UTType(filenameExtension: "sting-test-mdx")!, extensions: ["mdx"])
        DefaultApps.system = DefaultApps( // not what this Mac happens to have
            own: URL(filePath: "/nowhere/Sting.app"),
            current: { URL(filePath: $0 == markdown.type ? "/nowhere/Sting.app" : "/System/Applications/TextEdit.app") },
            set: { _, _ in }, types: { [markdown, mdx] })
        let window = SettingsWindow()
        defer { window.close() }
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        window.makeFirstResponder(nil)
        try await window.pretendToBeInFront()
        try await Task.sleep(for: .milliseconds(500))
        try await Film.still(of: window, "settings-\(isDark ? "dark" : "light")", in: Self.folder!)
    }
}
