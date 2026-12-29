import AppCore
import AppKit
import MarkdownCore
import PreviewCore
import TestCorpus
import WebKit

/// Scrolls one pane evenly and looks at how evenly the other one follows, frame by frame.
@MainActor func runScrollBenchmarks(_ report: Report) async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    for (name, text) in [("20 KB", Corpus.mixed(bytes: 20_000)), ("1 MB", Corpus.mixed(bytes: 1_000_000))] {
        let session = try await ScrollSession(text)
        for speed in [150.0, 900] { // points per second: reading along, and a flick
            for leader in ["editor", "preview"] {
                let run = try await session.follow(leader: leader, speed: speed)
                run.report(to: report, "\(name), \(leader) leads at \(Int(speed))")
            }
        }
        session.close()
    }
}

/// Where a pane was at each frame.
private struct Trace {
    var times: [Double], positions: [Double]
    var steps: [Double] { zip(positions.dropFirst(), positions).map { $0 - $1 } }
    /// How much the speed changes from one frame to the next, as a share of the average speed. 0 is perfectly even.
    var unevenness: Double {
        let s = steps, mean = abs(s.reduce(0, +)) / Double(max(s.count, 1))
        guard mean > 0, s.count > 1 else { return .nan }
        return zip(s.dropFirst(), s).map { abs($0 - $1) }.reduce(0, +) / Double(s.count - 1) / mean
    }
    var stalled: Double { Double(steps.count { $0 == 0 }) / Double(max(steps.count, 1)) }
    var backwards: Int { steps.count { $0 < -0.01 } }
    var largest: Double { let s = steps, mean = s.reduce(0, +) / Double(max(s.count, 1)); return (s.max() ?? 0) / mean }
    var rate: Double { Double(times.count - 1) / ((times.last ?? 0) - (times.first ?? 0)) * 1000 }
    var middle: Trace { let n = times.count / 6; return Trace(times: Array(times.dropFirst(n).dropLast(n)), positions: Array(positions.dropFirst(n).dropLast(n))) }
}

private struct FollowRun {
    var leader: Trace, follower: Trace
    @MainActor func report(to r: Report, _ name: String) {
        let l = leader.middle, f = follower.middle
        r.add("follower: largest step / average, \(name)", [f.largest.isNaN ? .infinity : f.largest], budget: 3.5)
        r.add("follower: frames without movement, %, \(name)", [f.stalled * 100], budget: 15)
        r.note(String(format: "%@: lead %.0f Hz uneven %.2f | follower %.0f Hz uneven %.2f, stalled %.0f%%, biggest step %.1fx, back %d, moved %.0f",
                      name.padding(toLength: 34, withPad: " ", startingAt: 0), l.rate, l.unevenness, f.rate, f.unevenness, f.stalled * 100, f.largest, f.backwards,
                      (f.positions.last ?? 0) - (f.positions.first ?? 0)))
    }
}

@MainActor private final class ScrollSession: NSObject {
    private let document = MarkdownDocument()
    private let controller: DocumentWindowController
    private var preview: PreviewView { controller.preview! }
    private var clip: NSClipView { controller.editor.contentView }
    private var link: CADisplayLink?
    private var editor = Trace(times: [], positions: [])
    private var speed = 0.0

    init(_ text: String) async throws {
        try document.read(from: Data(text.utf8), ofType: MarkdownDocument.typeName)
        document.makeWindowControllers()
        controller = document.windowController!
        super.init()
        controller.window!.setFrame(NSRect(x: 60, y: 60, width: 1200, height: 800), display: true)
        controller.showWindow(nil)
        controller.window!.orderFrontRegardless()
        while controller.pipeline == nil { await Task.yield() }
        preview.keepRenderingWhenHidden()
        while controller.pipeline!.confirmedGeneration != controller.pipeline!.generation { try await Task.sleep(for: .milliseconds(1)) }
        try await Task.sleep(for: .milliseconds(1_000)) // for the heights
    }

    @discardableResult private func js(_ s: String) async throws -> Any? {
        try await preview.callAsyncJavaScript(s, arguments: [:], in: nil, contentWorld: .world(name: "app"))
    }

    /// A wheel event that moves nothing makes a pane the leader.
    private func touch(_ view: NSView) {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)!
        view.scrollWheel(with: NSEvent(cgEvent: e)!)
    }

    @objc private func tick(_ link: CADisplayLink) {
        if speed > 0 { clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + speed * link.duration)) }
        editor.times.append(link.timestamp * 1000)
        editor.positions.append(clip.bounds.minY)
    }

    func follow(leader: String, speed: Double) async throws -> FollowRun {
        touch(controller.editor)
        clip.scroll(to: NSPoint(x: 0, y: 400))
        try await Task.sleep(for: .milliseconds(700))
        touch(leader == "editor" ? controller.editor : preview)
        editor = Trace(times: [], positions: [])
        self.speed = leader == "editor" ? speed : 0
        try await js("""
            globalThis.trace = [[], []]; let last = 0, y = scrollY;
            const step = t => {
              if (!trace) return;
              if (\(leader == "preview")) { if (last) scrollTo(0, y += \(speed) * (t - last) / 1000); last = t; }
              trace[0].push(t); trace[1].push(scrollY);
              requestAnimationFrame(step);
            };
            requestAnimationFrame(step);
            """)
        let link = controller.editor.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        try await Task.sleep(for: .milliseconds(3_000))
        link.invalidate()
        let t = try await js("const t = trace; trace = null; return t") as! [[Double]]
        let page = Trace(times: t[0], positions: t[1])
        return leader == "editor" ? FollowRun(leader: editor, follower: page) : FollowRun(leader: page, follower: editor)
    }

    func close() { document.updateChangeCount(.changeCleared); document.close() }
}
