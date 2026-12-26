// Tests of driver.swift with drawn pictures and made-up frames: no window, no program. test_compare.py builds and runs it.
import AppKit

nonisolated(unsafe) var failures = 0
func expect<T: Equatable>(_ got: T, _ wanted: T, _ what: String) {
    if got != wanted { failures += 1; print("\(what): got \(got), not \(wanted)") }
}

/// A window with a line of text every 20 points wherever `text` says so, by left edge and width.
func window(_ text: (x: Int, width: Int)..., dark: Bool = false) -> Panes {
    let c = CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(dark ? .black : .white)
    c.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
    c.setFillColor(dark ? .white : .black)
    for t in text { for y in stride(from: 40, to: 700, by: 20) { c.fill(CGRect(x: t.x, y: y, width: t.width - y * 7 % 100, height: 7)) } }
    return ink(c.makeImage()!)
}

func readiness() {
    let source = (x: 30, width: 480), preview = (x: 660, width: 400)
    for dark in [false, true] {
        let finished = window(source, preview, dark: dark), empty = window(dark: dark)
        /// Watches a window whose states begin at the given times.
        func watch(_ states: (Double, Panes)..., until end: Double = 12_000) -> [Double?] {
            readyTimes(stride(from: 200.0, to: end, by: 50).map { t in (t, states.last { $0.0 <= t }!.1) }, like: finished[1])
        }
        let text = window(source, dark: dark)
        expect(watch((0, empty), (400, text), (1500, finished)), [400, 1500], "both panes appear")
        expect(watch((0, finished)), [200, 200], "ready in the first picture")
        expect(watch((0, empty), (400, text)), [400, nil], "the preview never appears")
        expect(watch((0, empty)), [nil, nil], "nothing appears")
        expect(watch((0, empty), (1000, text), (31_000, finished), until: 30_000), [1000, nil], "the preview needs longer than the watch")
        expect(watch((0, empty), (400, text), (11_500, finished)), [400, nil], "the preview still changes at the end")
        expect(watch((0, empty), (400, window((x: 30, width: 1140), dark: dark))), [400, nil], "the source fills the window")
        expect(watch((0, empty), (400, window(source, (x: 850, width: 20), dark: dark))), [400, nil], "only a spinner")
    }
    expect(readyTimes([], like: nil), [nil, nil], "no window")
    expect(showing(window(source, preview), like: nil), [true, true], "both panes filled")
    expect(showing(window((x: 72, width: 104)), like: nil), [false, false], "only line numbers")
}

/// An editor that shows key number n after the delay that each pane has for it, where the preview then changes `flicker`
/// times, 100 ms apart. Returns the times and how many keys it was sent.
func typing(panes: [Int] = [0, 1], flicker: Int = 1, source: (Int) -> Double?, preview: (Int) -> Double?) async throws -> (times: [[Double?]], keys: Int) {
    let recorder = Recorder()
    nonisolated(unsafe) var shown: [[UInt8]] = [[UInt8](repeating: 0, count: 1000), [UInt8](repeating: 0, count: 1000)] // used on recorder.queue
    recorder.queue.sync { recorder.frame(shown, at: now()) }
    var keys = 0
    let times = try await timeKeys(4, panes: panes, limit: 400, recorder: recorder) {
        keys += 1
        for (pane, delay) in [source(keys), preview(keys)].enumerated() {
            guard let delay else { continue }
            for n in 0..<(pane == 1 ? flicker : 1) {
                recorder.queue.asyncAfter(deadline: .now() + delay / 1000 + Double(n) / 10) {
                    shown[pane] = shown[pane].map { $0 ^ 255 }
                    recorder.frame(shown, at: now())
                }
            }
        }
    }
    return (times, keys)
}

func keys() async throws {
    let none = [Double?](repeating: nil, count: 4)
    func within(_ times: [Double?], _ range: Range<Double>) -> Bool { times.allSatisfy { $0.map(range.contains) ?? false } }

    let quick = try await typing(source: { _ in 20 }, preview: { _ in 100 })
    expect(quick.keys, 6, "two keys to warm up and four to time")
    expect(within(quick.times[0], 20..<90), true, "source times \(quick.times[0])")
    expect(within(quick.times[1], 100..<170), true, "preview times \(quick.times[1])")

    // The frame comes 100 ms after the limit. It must not count as a very fast one for the next key.
    let late = try await typing(source: { _ in 20 }, preview: { $0 == 4 ? 500 : 100 })
    expect(late.times[1].map { $0 == nil }, [false, true, true, true], "a late frame counts for no key")
    expect(within(late.times[0], 20..<90), true, "a slow preview does not condemn the source: \(late.times[0])")
    let mirrored = try await typing(source: { $0 == 4 ? nil : 20 }, preview: { _ in 100 })
    expect(mirrored.times[0].map { $0 == nil }, [false, true, true, true], "a source that stops")
    expect(within(mirrored.times[1], 100..<170), true, "a slow source does not condemn the preview: \(mirrored.times[1])")
    let both = try await typing(source: { _ in 500 }, preview: { _ in nil })
    expect(both.times, [none, none], "nothing shows in time")
    expect(both.keys, 1, "no key follows when no pane is left")

    let restless = try await typing(flicker: 40, source: { _ in 20 }, preview: { _ in 20 })
    expect(restless.times[1], none, "a preview that never rests is not timed by its own changes")
    expect(within(restless.times[0], 20..<90), true, "the source beside it: \(restless.times[0])")

    let hidden = try await typing(panes: [1], source: { _ in nil }, preview: { _ in 20 })
    expect(hidden.times[0], none, "a missing pane is slow")
    expect(within(hidden.times[1], 20..<90), true, "the other pane is timed without it")
    expect(try await typing(panes: [], source: { _ in 20 }, preview: { _ in 20 }).times, [none, none], "an empty window is slow")
}

@main struct Tests {
    static func main() async throws {
        if CommandLine.arguments.count > 1 { try await prepare(Options(Array(CommandLine.arguments.dropFirst()))) }
        readiness()
        try await keys()
        exit(failures == 0 ? 0 : 1)
    }
}
