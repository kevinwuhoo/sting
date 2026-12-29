import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct ScrollingTests {
    @Test func sourceLinesRoundTripThroughScrolling() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 300_000))
        defer { h.close() }
        var r = Corpus.Random(seed: 3)
        for _ in 0..<60 {
            let line = Double.random(in: 0...Double(h.editor.lineCount), using: &r)
            h.editor.scroll(toSyncLine: line)
            #expect(abs(h.editor.syncLine - line) < 1.5, "asked for \(line), got \(h.editor.syncLine)")
        }
    }

    @Test func panesFollowTheLeader() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 100_000))
        defer { h.close() }
        let sync = h.controller.sync!
        func previewLine() async throws -> Double {
            let p = try await h.js("return preview.position()") as! [Double]
            return h.pipeline.shown.line(for: BlockPosition(block: Int(p[0]), fraction: p[1]))
        }

        h.editor.onUserInput()
        for fraction in [0.3, 0.8, 0.5, 1, 0] {
            let y = fraction * (h.editor.textView.frame.height - h.editor.contentView.bounds.height)
            h.editor.contentView.scroll(to: NSPoint(x: 0, y: y))
            try await h.until("preview follows to \(fraction)") { try await abs(previewLine() - h.editor.syncLine) < 2.5 }
            let settled = h.editor.contentView.bounds.minY
            try await Task.sleep(for: .milliseconds(80))
            #expect(abs(h.editor.contentView.bounds.minY - settled) < 1, "the follower must not push back") // AppKit may round it
        }

        h.preview.onUserInput()
        #expect(sync.leader == .preview)
        for fraction in [0.4, 0.9, 1, 0] {
            _ = try await h.js("scrollTo(0, \(fraction) * (document.documentElement.scrollHeight - innerHeight))")
            try await h.until("editor follows to \(fraction)") { try await abs(previewLine() - h.editor.syncLine) < 2.5 }
            #expect(sync.leader == .preview)
            if fraction == 1 { try await h.until("the very end") { h.editor.syncLine == Double(h.editor.lineCount) } }
        }
    }

    @Test(arguments: [ScrollSync.Pane.editor, .preview]) func positionSurvivesReloadsAndExternalChanges(leader: ScrollSync.Pane) async throws {
        useOwnSettings()
        Preference.changeMarks.isOn = false // it would go to the change, see ChangeMarkTests
        defer { Preference.changeMarks.isOn = true }
        let file = try temporaryFolder().appending(path: "a.md")
        let text = (0..<300).map { "Paragraph \($0)\n\n" }.joined()
        try Data(text.utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        func previewLine() async throws -> Double {
            let p = try await h.js("return preview.position()") as! [Double]
            return h.pipeline.shown.line(for: BlockPosition(block: Int(p[0]), fraction: p[1]))
        }
        if leader == .editor {
            h.editor.onUserInput()
            h.editor.contentView.scroll(to: NSPoint(x: 0, y: h.editor.textView.frame.height * 0.6))
        } else {
            h.preview.onUserInput()
            _ = try await h.js("scrollTo(0, document.documentElement.scrollHeight * 0.6)")
        }
        try await h.until("panes agree") { let p = try await previewLine(); return h.editor.syncLine > 100 && abs(p - h.editor.syncLine) < 2.5 }
        let line = h.editor.syncLine

        for step in ["append", "remote images", "crash"] {
            switch step {
            case "append":
                try Data((text + "End\n").utf8).write(to: file)
                try await h.until("reload") { h.editor.text.hasSuffix("End\n") }
            case "remote images": h.pipeline.allowsRemoteImages = true
            default: h.preview.onCrash()
            }
            try await Task.sleep(for: .milliseconds(20))
            try await h.settle()
            try await h.until("position after \(step)") { let p = try await previewLine(); return abs(p - line) < 4 && abs(h.editor.syncLine - line) < 4 }
        }
    }

    @Test func scrollingDuringUpdatesNeverGetsStuck() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 200_000))
        defer { h.close() }
        for round in 0..<10 {
            h.select(0)
            h.type("new\n\n")
            h.editor.onUserInput()
            var step = 0
            while h.pipeline.shownGeneration != h.pipeline.generation, step < 200 {
                step += 1
                h.editor.contentView.scroll(to: NSPoint(x: 0, y: h.editor.textView.frame.height * 0.5 + CGFloat(step * 20 + round)))
                try await Task.sleep(for: .milliseconds(1))
            }
            try await h.until("panes agree in round \(round)") {
                let p = try await h.js("return preview.position()") as! [Double]
                return abs(h.pipeline.shown.line(for: BlockPosition(block: Int(p[0]), fraction: p[1])) - h.editor.syncLine) < 8
            }
        }
    }

    /// The page lays out only the blocks near the visible part and works with stated heights for the rest.
    @Test func jumpsLandExactlyBeforeHeightsAreKnown() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 300_000))
        defer { h.close() }
        let worst = try await h.js("""
            const root = document.querySelector('main'), count = root.querySelectorAll('main > div > .block').length;
            let worst = 0;
            for (let k = 0; k < 40; k++) {
              const block = k * 7919 % count, fraction = k % 10 / 10;
              preview.scrollToBlock(count, block, fraction);
              await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
              const at = preview.position();
              const height = root.querySelectorAll('main > div > .block')[block].offsetHeight;
              worst = Math.max(worst, at[0] === block ? Math.abs(at[1] - fraction) * height : Math.abs(at[0] + at[1] - block - fraction) * 100);
            }
            return worst;
            """) as! Double
        #expect(worst < 4, "off by \(worst) px")
    }

    @Test func pageHeightBecomesExact() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 300_000) + "\n\n<details><summary>More</summary>\n\n" + String(repeating: "text\n\n", count: 50) + "</details>\n")
        defer { h.close() }
        for step in ["load", "edit", "resize", "open details"] {
            switch step {
            case "load": break
            case "edit":
                h.select(h.editor.utf16Count / 2)
                h.type("\n\nnew\n\nblocks\n\n")
            case "resize": h.controller.window!.setFrame(NSRect(x: 60, y: 60, width: 760, height: 700), display: true)
            default: _ = try await h.js("[...document.querySelectorAll('details')].at(-1).open = true")
            }
            try await h.settle()
            try await Task.sleep(for: .milliseconds(100))
            try await h.pageHeightIsExact(after: step)
        }
    }

    /// The group after a float has no room of its own, until the float goes.
    @Test func pageHeightIsExactAfterAFloatGoes() async throws {
        let h = try await Harness("<table align=\"right\"><tr><td>a</td></tr></table>\n\n" + (0..<640).map { "Paragraph \($0)\n\n" }.joined())
        defer { h.close() }
        try await h.pageHeightIsExact(after: "load")
        h.select(0, (h.editor.text as NSString).range(of: "\n").location)
        h.type("text")
        try await h.settle()
        try await h.pageHeightIsExact(after: "edit")
    }

    /// An edited block goes into its group at once, often before the page knows the heights around it.
    @Test func panesAgreeRightAfterLocalEdits() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 1_000_000))
        defer { h.close() }
        var r = Corpus.Random(seed: 21), local = 0
        let previous = h.pipeline.onShown
        h.pipeline.onShown = { previous($0); if h.pipeline.confirmedGeneration != $0 { local += 1 } }
        for step in 0..<40 {
            let at = Int.random(in: 0...h.editor.utf16Count, using: &r)
            let end = (h.editor.text as NSString).range(of: "\n\n", range: NSRange(location: at, length: h.editor.utf16Count - at)).location
            guard end != NSNotFound else { continue }
            h.select(end)
            h.type(step % 3 == 0 ? String(repeating: "\n\nnew paragraph", count: 90) : "\n\nnew")
            try await h.until("shown") { h.pipeline.shownGeneration == h.pipeline.generation }
            h.editor.onUserInput()
            h.scrollEditor(to: Double.random(in: 0.05...0.95, using: &r))
            try await h.panesAgree(within: 4)
        }
        #expect(local > 20)
        try await h.settle()
        #expect(try await h.pageMatchesText())
        try await h.pageHeightIsExact(after: "edits")
    }

    /// The new text must reach the page in one step, or the page is too short for a moment and loses its place.
    @Test func aRewriteByAnotherProgramKeepsThePlaceInThePreview() async throws {
        let file = try temporaryFolder().appending(path: "a.md")
        func text(_ s: String) -> Data { Data((0..<2_000).map { "\(s) \($0)\n\n" }.joined().utf8) }
        try text("Old").write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        h.preview.onUserInput()
        _ = try await h.js("scrollTo(0, document.documentElement.scrollHeight * 0.6)")
        try await h.panesAgree()
        let line = h.editor.syncLine
        try text("New").write(to: file)
        try await h.until("reload") { h.editor.text.hasPrefix("New") }
        try await h.settle()
        try await Task.sleep(for: .milliseconds(400))
        try await h.panesAgree()
        // Not exactly the same place, because the heights of the new blocks were guesses at first.
        #expect(abs(h.editor.syncLine - line) < line / 5, "from \(line) to \(h.editor.syncLine)")
    }

    @Test func blocksStayInOrderInGroupsOfLimitedSize() async throws {
        let h = try await Harness((0..<500).map { "Paragraph \($0)\n\n" }.joined())
        defer { h.close() }
        var r = Corpus.Random(seed: 8)
        for step in 0..<60 {
            let n = h.editor.utf16Count, at = Int.random(in: 0...n, using: &r)
            h.select(at, step % 3 == 0 ? min(Int.random(in: 0...3_000, using: &r), n - at) : 0)
            h.type((0..<Int.random(in: 0...(step % 7 == 0 ? 300 : 3), using: &r)).map { "\n\nnew \(step) \($0)\n\n" }.joined())
            try await h.until("shown") { h.pipeline.shownGeneration == h.pipeline.generation }
        }
        h.select(0, h.editor.utf16Count / 2)
        h.type("")
        try await h.settle()
        #expect(try await h.pageMatchesText())
        #expect(try await h.js("""
            const groups = [...document.querySelector('main').children], html = preview.html();
            const inPage = groups.flatMap(g => [...g.children]).map(b => b.innerHTML);
            return groups.every(g => g.childElementCount > 0 && g.childElementCount <= 128)
              && inPage.length === html.length && inPage.every((b, i) => b === html[i]);
            """) as? Bool == true)

        h.select(0, h.editor.utf16Count)
        h.type("")
        try await h.settle()
        #expect(try await h.js("return document.querySelector('main').childElementCount") as? Int == 0)
        h.type("again")
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    /// WebKit lays out a group that is new to the page twice, which takes long for a huge table.
    @Test func editingTheOnlyBlockKeepsItsGroup() async throws {
        let h = try await Harness("| a |\n|---|\n| b |\n")
        defer { h.close() }
        _ = try await h.js("globalThis.group = document.querySelector('main').firstChild")
        h.select(2)
        h.type("x")
        try await h.settle()
        #expect(try await h.pageMatchesText())
        #expect(try await h.js("const all = document.querySelector('main').children; return all.length === 1 && all[0] === group") as? Bool == true)
    }

    @Test func textFlowsAroundAFloatFromTheGroupBefore() async throws {
        let blocks = (0..<63).map { "Paragraph \($0)\n\n" }.joined() + "<table align=\"right\"><tr><td>a<br>b<br>c<br>d<br>e<br>f</td></tr></table>\n\n"
        let h = try await Harness(blocks + (0..<200).map { "After \($0)\n\n" }.joined())
        defer { h.close() }
        #expect(try await h.js("""
            const groups = document.querySelector('main').children, table = document.querySelector('table').getBoundingClientRect();
            const after = groups[1].firstChild.getBoundingClientRect();
            return groups[0].lastChild.contains(document.querySelector('table')) && after.top < table.bottom && after.right <= table.left;
            """) as? Bool == true)
    }

    nonisolated private static let spreading: [String] = [
        "1998. First\n1999. Second", // the numbers reach into the margin of the page
        #"<svg width="1200" height="30"><rect width="1200" height="30"/></svg>"#,
        #"<svg width="50" height="20" overflow="visible"><rect x="-20" y="-90" width="90" height="200"/></svg>"#,
        "<nobr>\(String(repeating: "a line that must not break ", count: 12))</nobr>",
        "Z\u{301}\u{301}\u{301}",
        "Z\(String(repeating: "\u{301}", count: 40))",
        #"<ol dir="rtl" start="1999999"><li>right</li></ol>"#,
        "<dialog open><p>one</p><p>two</p><p>three</p></dialog>",
        #"<table align="right">\#(String(repeating: "<tr><td>row</td></tr>", count: 150))</table>"#, // beside several groups
    ]

    /// WebKit cuts off whatever leaves a group that it may skip. Compares with the same page when it may not.
    @Test(arguments: spreading) func nothingIsCutOff(_ block: String) async throws {
        let filler = (0..<64).map { "Paragraph \($0)\n\n" }.joined() // so that the block starts a group
        let h = try await Harness(filler + (0..<2).map { _ in block + "\n\n" + filler }.joined() + filler + filler)
        defer { h.close() }
        func look() async throws -> (sizes: [[Double]], pictures: [Data]) {
            var sizes: [[Double]] = [], pictures: [Data] = []
            for block in [0, 60, 127, 300] {
                sizes.append(try await h.js("""
                    const page = document.documentElement, block = document.querySelectorAll('.block')[\(block)];
                    scrollTo(0, scrollY + block.getBoundingClientRect().top);
                    await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
                    return [page.scrollWidth, page.scrollHeight, block.offsetWidth];
                    """) as! [Double])
                pictures.append(try await h.preview.takeSnapshot(configuration: nil).tiffRepresentation!)
            }
            return (sizes, pictures)
        }
        try await Task.sleep(for: .milliseconds(600)) // for the heights
        let normal = try await look()
        _ = try await h.js("for (const g of document.querySelector('main').children) g.style.contentVisibility = 'visible'")
        let plain = try await look()
        #expect(normal.sizes == plain.sizes)
        #expect(zip(normal.pictures, plain.pictures).map { $0 == $1 } == [true, true, true, true])
    }

    @Test func aMainElementInTheDocumentIsLeftAlone() async throws {
        let h = try await Harness("<main><div><p>one</p></div><div class=\"loose\"><p>two</p></div></main>\n\ntext\n")
        defer { h.close() }
        #expect(try await h.js("""
            const values = [...document.querySelectorAll('main main > div')].map(e => getComputedStyle(e).contentVisibility + getComputedStyle(e).padding);
            return values.length === 2 && values.every(v => v === 'visible0px');
            """) as? Bool == true)
    }

    /// Off-screen groups must stay skippable, or the page saves nothing.
    @Test func ordinaryGroupsAreSkipped() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 300_000))
        defer { h.close() }
        let share = try await h.js("""
            const groups = [...document.querySelector('main').children];
            return groups.filter(g => !g.firstChild.checkVisibility({ contentVisibilityAuto: true })).length / groups.length;
            """) as! Double
        #expect(share > 0.8, "only \(share) skipped")
    }
}
