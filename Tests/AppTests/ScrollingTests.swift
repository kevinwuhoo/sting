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
            #expect(h.editor.contentView.bounds.minY == settled, "the follower must not push back")
        }

        h.preview.onUserInput()
        #expect(sync.leader == .preview)
        for fraction in [0.4, 0.9, 1, 0] {
            _ = try await h.js("scrollTo(0, \(fraction) * (document.documentElement.scrollHeight - innerHeight))")
            try await h.until("editor follows to \(fraction)") { try await abs(previewLine() - h.editor.syncLine) < 2.5 }
            #expect(sync.leader == .preview)
            if fraction == 1 { #expect(h.editor.syncLine == Double(h.editor.lineCount)) }
        }
    }

    @Test(arguments: [ScrollSync.Pane.editor, .preview]) func positionSurvivesReloadsAndExternalChanges(leader: ScrollSync.Pane) async throws {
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
}
