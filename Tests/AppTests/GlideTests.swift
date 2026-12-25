import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct GlideTests {
    /// Without overshooting, whatever the time between frames.
    @Test func glidesArriveWithoutOvershooting() {
        for seconds in [1.0 / 120, 1.0 / 60, 0.05] {
            var glide = Glide(from: 0), last = 0.0, steps = 0
            while glide.step(to: 500, seconds: seconds, limit: 700) {
                #expect(glide.position >= last && glide.position <= 500)
                last = glide.position
                steps += 1
                guard steps < 1_000 else { break }
            }
            #expect(glide.position == 500 && Double(steps) * seconds < 1)
            var far = Glide(from: 0)
            _ = far.step(to: 10_000, seconds: seconds, limit: 700)
            #expect(far.position >= 9_300)
        }
    }

    @Test func glidesReachTheirTargetWhateverHappensOnTheWay() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 100_000))
        defer { h.close() }
        let count = h.pipeline.shown.blocks.count
        let top = "const y = () => { const [b, f] = preview.position(); return b + f; };"
        /// Scrolls the page by itself first, as a user would, then lets it follow.
        func glide(_ meanwhile: String) async throws -> [Double] {
            try await h.js("""
                \(top)
                scrollTo(0, 3000);
                await new Promise(r => setTimeout(r, 50));
                const start = y();
                preview.scrollToBlock(\(count), 60, 0.5, true);
                const early = y();
                await new Promise(r => setTimeout(r, 60));
                \(meanwhile)
                await new Promise(r => setTimeout(r, 900));
                return [start, early, y()];
                """) as! [Double]
        }
        let plain = try await glide("")
        #expect(abs(plain[2] - 60.5) < 0.2 && plain[1] == plain[0], "\(plain)")
        // An update takes the glide to its end first, because afterwards its block may be another one.
        let updated = try await glide("preview.splice(\(count), \(count - 1), 1, ['<p>new</p>'], null);")
        #expect(abs(updated[2] - 60.5) < 0.2, "\(updated)")
        // The user takes over.
        let stopped = try await glide("scrollTo(0, 100);")
        #expect(stopped[2] < 10, "\(stopped)")
        let jumped = try await glide("preview.scrollToBlock(\(count), 90, 0.5);")
        #expect(abs(jumped[2] - 90.5) < 0.2, "\(jumped)")
    }

    /// A hidden pane gets no frames, and an unfinished glide would keep the editor of a closed document in memory.
    @Test func hiddenAndClosedEditorsDoNotGlide() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 100_000))
        h.editor.isWindowVisible = { true }
        func setLayout(_ layout: DocumentWindowController.Layout) {
            let item = NSMenuItem()
            item.tag = layout.rawValue
            h.controller.changeLayout(item)
        }
        h.preview.onUserInput()
        h.editor.glide(toSyncLine: 900)
        #expect(h.editor.isGliding)
        setLayout(.preview)
        #expect(!h.editor.isGliding && abs(h.editor.syncLine - 900) < 1.5)
        h.editor.glide(toSyncLine: 300)
        #expect(!h.editor.isGliding && abs(h.editor.syncLine - 300) < 1.5)
        setLayout(.split)
        h.preview.onUserInput()
        h.editor.glide(toSyncLine: 900)
        #expect(h.editor.isGliding)
        let editor = h.editor
        h.close()
        #expect(!editor.isGliding)
    }

    @Test func theUserCanStopTheEditorFromGliding() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 100_000))
        defer { h.close() }
        h.preview.onUserInput()
        _ = try await h.js("scrollTo(0, document.documentElement.scrollHeight * 0.4)")
        try await h.panesAgree()
        try await Task.sleep(for: .milliseconds(500))
        _ = try await h.js("scrollBy(0, 1500)")
        try await Task.sleep(for: .milliseconds(80))
        h.editor.onUserInput()
        h.select(h.editor.textView.selectedRange().location + 1) // the user clicks
        let y = h.editor.contentView.bounds.minY
        try await Task.sleep(for: .milliseconds(300))
        #expect(abs(h.editor.contentView.bounds.minY - y) < 1)
    }
}
