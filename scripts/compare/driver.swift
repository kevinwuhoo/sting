// Starts one editor, watches its window, types into it, and prints one JSON object. compare.py builds and runs it.
//
//   driver check                                       are the needed permissions there? (never asks for them)
//   driver evict <path>...                             drop files from the page cache and count what stayed
//   driver prime|launch|type [options] -- <program> [argument]...
//     --seconds n    how long to watch (launch), or how long the window may take (prime, type: half of it always passes)
//     --keys n       keys to type and time               --single       one pane: source only
//     --like file    the picture that prime saved, to recognise the preview (launch, type)
//     --setup list   steps before typing: key codes such as 105 or cmd+126, or focus, which puts the caret in the text
//     --shot file    save a picture of the window        --env K=V      extra variable for the program
//
// A time is null if it did not come within the limit; "missing" names panes that did not show the document at the end.
// An editor too slow to be typed into gives "ok" with only nulls and a reason, so that it stays in the statistics.
// Status is ok, skipped (the user was busy), aborted (the user pressed a key, or focus went elsewhere) or failed.
// This is a measuring tool, never part of the app: it uses one private call pair (`responsibility_…`), because
// launchd starts WebKit's helpers and nothing public says which app they belong to.
import AppKit
import ScreenCaptureKit

func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6 }

// MARK: Arguments and output

struct Options {
    var mode = "", command: [String] = [], paths: [String] = []
    var seconds = 12.0, keys = 20, setup: [String] = [], single = false, shot: String?, like: String?, environment: [String] = []

    init(_ arguments: [String]) {
        let cut = arguments.firstIndex(of: "--") ?? arguments.count
        command = Array(arguments.dropFirst(cut + 1))
        var rest = Array(arguments.prefix(cut).reversed())
        func value(_ name: String) -> String {
            guard let v = rest.popLast() else { usage("\(name) needs a value") }
            return v
        }
        func number(_ name: String) -> Double {
            guard let n = Double(value(name)), n >= 0, n < 10_000 else { usage("\(name) needs a number") }
            return n
        }
        mode = rest.popLast() ?? ""
        while let a = rest.popLast() {
            switch a {
            case "--seconds": seconds = number(a)
            case "--keys": keys = Int(number(a))
            case "--setup": setup = value(a).split(separator: ",").map(String.init)
            case "--single": single = true
            case "--shot": shot = value(a)
            case "--like": like = value(a)
            case "--env": environment.append(value(a))
            default: if a.hasPrefix("--") { usage("unknown option \(a)") } else { paths.append(a) }
            }
        }
        for step in setup where step != "focus" && keyCode(step) == nil { usage("unknown setup step \(step)") }
    }
}

func usage(_ problem: String) -> Never { FileHandle.standardError.write(Data("driver: \(problem)\n".utf8)); exit(64) }
func keyCode(_ step: String) -> CGKeyCode? { CGKeyCode(step.replacingOccurrences(of: "cmd+", with: "")) }

func output(_ result: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
    print(String(decoding: data, as: UTF8.self))
    fflush(stdout)
}

// MARK: The program under test

nonisolated(unsafe) let everything = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT, which Swift does not import
let responsible = unsafeBitCast(dlsym(everything, "responsibility_get_pid_responsible_for_pid"), to: (@convention(c) (pid_t) -> pid_t).self)
let disclaim = unsafeBitCast(dlsym(everything, "responsibility_spawnattrs_setdisclaim"),
                             to: (@convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32).self)
nonisolated(unsafe) var pid: pid_t = 0
let ending = NSLock()

/// The program and every helper that macOS started on its behalf.
func processes() -> [pid_t] {
    var all = [pid_t](repeating: 0, count: 8192)
    let count = Int(proc_listallpids(&all, Int32(all.count * MemoryLayout<pid_t>.size)))
    return all.prefix(max(0, count)).filter { $0 > 0 && ($0 == pid || responsible($0) == pid) }
}

/// Physical footprint per process, the number Activity Monitor shows.
func memory() -> [[String: Any]] {
    processes().compactMap { p in
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(p, RUSAGE_INFO_V4, $0) }
        }
        guard result == 0 else { return nil }
        var name = [UInt8](repeating: 0, count: 256)
        let length = Int(proc_name(p, &name, 256))
        return ["name": String(decoding: name.prefix(max(0, length)), as: UTF8.self), "mb": (Double(info.ri_phys_footprint) / 1_048_576 * 10).rounded() / 10]
    }
}

func start(_ command: [String], environment extra: [String]) {
    var attributes: posix_spawnattr_t?, files: posix_spawn_file_actions_t?
    posix_spawnattr_init(&attributes)
    _ = disclaim(&attributes, 1) // so that the program, not this driver or the terminal, is responsible for its helpers
    posix_spawn_file_actions_init(&files)
    for f in [Int32(1), 2] { posix_spawn_file_actions_addopen(&files, f, "/dev/null", O_WRONLY, 0) }
    let argv = command.map { strdup($0) } + [nil]
    let envp = (ProcessInfo.processInfo.environment.map { "\($0)=\($1)" } + extra).map { strdup($0) } + [nil]
    ending.lock() // an interruption either comes before the start or finds the program to stop
    let error = posix_spawn(&pid, command[0], &files, &attributes, argv, envp)
    ending.unlock()
    if error != 0 { pid = 0; finish("failed", ["reason": "cannot start: \(String(cString: strerror(error)))"]) }
}

/// Quits the program with all its helpers, prints the result and exits. Whichever thread comes first wins.
func finish(_ status: String, _ result: [String: Any] = [:], patience: Double = 1.5) -> Never {
    ending.lock()
    if pid > 0 {
        let family = processes()
        kill(pid, SIGTERM)
        let t = now()
        while now() - t < patience * 1000, waitpid(pid, nil, WNOHANG) == 0 { usleep(20_000) }
        for p in family where p == pid || responsible(p) == pid { kill(p, SIGKILL) }
    }
    output(result.merging(["status": status]) { $1 })
    exit(0)
}

/// Ends a run in which the editor was too slow to be measured. In a typing session all its keys count as slow.
func tooSlow(_ o: Options, _ reason: String) -> Never {
    let late = [Double?](repeating: nil, count: o.keys)
    finish(o.mode == "type" ? "ok" : "failed", typed([late, late], shows: [false, false], o).merging(["reason": reason]) { $1 })
}

func failIfItQuit() {
    if waitpid(pid, nil, WNOHANG) != 0 { pid = 0; finish("failed", ["reason": "it quit by itself"]) }
}

// MARK: Staying out of the user's way

func userIdle() -> Double { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) }

/// Waits for 8 quiet seconds, then keeps watch on another thread. Keys that this driver sends do not count as the user's.
func waitForUser(_ o: Options) {
    let t = now()
    while userIdle() < 8 {
        if now() - t > 90_000 { finish("skipped", ["reason": "the user is typing"]) }
        usleep(200_000)
    }
    let begun = now(), parent = getppid(), limit = o.seconds + 60 + Double(o.keys + 2) * (keyLimit / 1000 + 1)
    for s in [SIGINT, SIGTERM, SIGHUP] { signal(s) { _ in interrupted = 1 } }
    Thread.detachNewThread {
        while true {
            usleep(20_000)
            if userIdle() * 1000 < now() - begun - 50 { finish("aborted", ["reason": "the user pressed a key"]) }
            if interrupted != 0 || getppid() != parent { finish("aborted", ["reason": "interrupted"]) }
            if now() - begun > limit * 1000 { tooSlow(o, "took over \(Int(limit)) s") }
        }
    }
}
nonisolated(unsafe) var interrupted: sig_atomic_t = 0

// MARK: The window

func windows() -> [[String: Any]] {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]] ?? []).filter { $0["kCGWindowLayer"] as? Int == 0 }
}
func isInFront() -> Bool { windows().first?["kCGWindowOwnerPID"] as? pid_t == pid }

/// The widest real window of the program.
func windowID() -> CGWindowID? {
    func size(_ w: [String: Any], _ key: String) -> Double { (w["kCGWindowBounds"] as? [String: Any])?[key] as? Double ?? 0 }
    return windows().filter { $0["kCGWindowOwnerPID"] as? pid_t == pid && size($0, "Height") > 200 }
        .max { size($0, "Width") < size($1, "Width") }?["kCGWindowNumber"] as? CGWindowID
}

/// ScreenCaptureKit needs an existing window and starts slowly, so launches are watched with the older call.
let createImage = unsafeBitCast(dlsym(everything, "CGWindowListCreateImage"),
                                to: (@convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?).self)
func image() -> CGImage? {
    let options = CGWindowListOption.optionIncludingWindow.rawValue
    let imageOptions = CGWindowImageOption([.boundsIgnoreFraming, .nominalResolution]).rawValue
    return windowID().flatMap { createImage(.null, options, $0, imageOptions)?.takeRetainedValue() }
}

func save(_ path: String?) {
    guard let path, let i = image() else { return }
    try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
}

// MARK: Launching

typealias Panes = [[Double]]

/// How much is drawn in each of 12 x 8 cells of the upper left and the upper right pane: the mean difference from the
/// pane's commonest grey. An empty pane is all zeros, whatever its colour.
func ink(_ i: CGImage) -> Panes {
    let w = i.width, h = i.height
    var grey = [UInt8](repeating: 0, count: w * h)
    grey.withUnsafeMutableBytes {
        CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?
            .draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    let cellWidth = w * 39 / 800, cellHeight = h / 24
    return [w * 6 / 100, w * 56 / 100].map { left in
        let rows = h / 10..<h / 10 + 12 * cellHeight, columns = left..<left + 8 * cellWidth
        var often = [Int](repeating: 0, count: 256), sums = [Int](repeating: 0, count: 96)
        for y in rows { for x in columns { often[Int(grey[y * w + x])] += 1 } }
        let paper = often.firstIndex(of: often.max()!)!
        for y in rows { for x in columns {
            sums[(y - rows.lowerBound) / cellHeight * 8 + (x - left) / cellWidth] += abs(Int(grey[y * w + x]) - paper)
        } }
        return sums.map { Double($0) / Double(max(1, cellWidth * cellHeight)) }
    }
}

func distance(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } }

/// Which panes show the document. Text covers many cells; a spinner, a message or bare line numbers do not. The preview
/// must also look like it did in the checked window, because without a preview the source may fill the whole window.
/// In real windows a preview differed by 0% between 20 KB and 1 MB, and the source in its place by at least 23%.
func showing(_ panes: Panes, like finished: [Double]?) -> [Bool] {
    let filled = panes.map { $0.count { $0 > 1 } >= 24 }
    guard let finished else { return filled }
    return [filled[0], filled[1] && distance(panes[1], finished) < finished.reduce(0, +) * 0.15]
}

/// The preview as it looked when the layout was checked.
func finishedPreview(_ o: Options) -> [Double]? {
    guard let path = o.like else { return nil }
    guard let data = FileManager.default.contents(atPath: path), let i = NSBitmapImageRep(data: data)?.cgImage else { usage("cannot read \(path)") }
    return ink(i)[1]
}

/// When each pane was ready: at the first picture from which on it looks like the last one. Nil if the last picture does
/// not show the document, or if the pane was still changing in the last second.
func readyTimes(_ pictures: [(time: Double, panes: Panes)], like finished: [Double]?) -> [Double?] {
    guard let last = pictures.last else { return [nil, nil] }
    return zip(0..., showing(last.panes, like: finished)).map { pane, shows in
        let time = pictures.reversed().prefix { distance($0.panes[pane], last.panes[pane]) / 96 <= 1.5 }.last!.time
        return shows && last.time - time >= 1000 ? time : nil
    }
}

func json(_ times: [Double?]) -> [Any] { times.map { $0 ?? NSNull() as Any } }
func names(_ shows: [Bool], _ o: Options) -> [String] { zip(["source", "preview"], shows).filter { !$1 && !(o.single && $0 == "preview") }.map(\.0) }

/// Watches the window for a fixed time.
func launch(_ o: Options) -> Never {
    let finished = finishedPreview(o), t0 = now()
    start(o.command, environment: o.environment)
    var pictures: [(time: Double, panes: Panes)] = [], front: Double?
    while now() - t0 < o.seconds * 1000 {
        let t = now()
        // Finder brings a program to the front when it opens it. Started like this, only some do that by themselves.
        if front == nil {
            NSRunningApplication(processIdentifier: pid)?.activate()
            if isInFront() { front = t - t0 }
        }
        if let i = image() { pictures.append((t - t0, ink(i))) } else { usleep(1000) }
    }
    let used = memory()
    failIfItQuit()
    save(o.shot)
    let ready = json(readyTimes(pictures, like: finished)), shows = pictures.last.map { showing($0.panes, like: finished) } ?? [false, false]
    finish("ok", ["window": json([pictures.first?.time])[0], "source": ready[0], "preview": o.single ? NSNull() : ready[1],
                  "missing": names(shows, o), "memory": used, "pictures": pictures.count, "front": json([front])[0]])
}

// MARK: Typing

func press(_ code: CGKeyCode, command: Bool = false) {
    let source = CGEventSource(stateID: .privateState)
    for down in [true, false] {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
        e.flags = command ? .maskCommand : []
        e.postToPid(pid) // only ever to the program under test
    }
}

/// The program's windows, to change them. Nil if the program does not answer.
func accessibleWindows() -> [AXUIElement]? {
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &value)
    return error == .cannotComplete ? nil : value as? [AXUIElement] ?? []
}

/// Puts the caret in the widest text area, for programs that open with it elsewhere.
func focusText() {
    func value(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    var queue = accessibleWindows() ?? [], best: (width: Double, area: AXUIElement)?, seen = 0
    while seen < queue.count, seen < 2000 {
        let e = queue[seen]
        seen += 1
        if value(e, kAXRoleAttribute) as? String == kAXTextAreaRole {
            var size = CGSize.zero
            if let v = value(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &size) }
            if size.width > best?.width ?? 0 { best = (size.width, e) }
        } else {
            queue += value(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
    }
    if let best { AXUIElementSetAttributeValue(best.area, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
}

func requireFront(_ o: Options) {
    if isInFront() { return }
    failIfItQuit()
    if accessibleWindows() == nil { tooSlow(o, "it hangs") }
    finish("aborted", ["reason": "the editor is not in front"])
}

func wait(until deadline: Double, for condition: () -> Bool) async throws {
    while !condition(), now() < deadline { try await Task.sleep(for: .milliseconds(4)) }
}

/// Starts the program, gives its window a standard size and carries out the setup steps. Returns when its time is up.
@discardableResult func prepare(_ o: Options) async throws -> Double {
    let deadline = now() + o.seconds * 1000
    start(o.command, environment: o.environment)
    try await Task.sleep(for: .seconds(o.seconds / 2))
    try await wait(until: deadline) { windowID() != nil }
    failIfItQuit()
    if windowID() == nil { tooSlow(o, "no window appeared") }
    NSRunningApplication(processIdentifier: pid)?.activate()
    try await wait(until: deadline, for: isInFront)
    for w in accessibleWindows() ?? [] {
        var size = CGSize(width: 1200, height: 800)
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    }
    try await Task.sleep(for: .milliseconds(700))
    for step in o.setup {
        requireFront(o)
        if step == "focus" { focusText() } else { press(keyCode(step)!, command: step.hasPrefix("cmd+")) }
        try await Task.sleep(for: .milliseconds(400))
    }
    try await Task.sleep(for: .milliseconds(1500))
    requireFront(o)
    return deadline
}

/// Receives every new frame of the window and notes when each pane first differs from how it was before the key.
final class Recorder: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "frames", qos: .userInteractive)
    /// Where the text begins, below the title bar, which may change too. TextEdit has no toolbar, so its text begins higher.
    let top: Double
    init(top: Double = 0.065) { self.top = top }
    // Only used on `queue`.
    private var last: [[UInt8]] = [], base: [[UInt8]] = [], pressed = Double.infinity
    private var hits: [Double?] = [nil, nil], changed = [0.0, 0.0]
    private let timebase: Double = { var t = mach_timebase_info(); mach_timebase_info(&t); return Double(t.numer) / Double(t.denom) / 1e6 }()

    func arm() { queue.sync { base = last; hits = [nil, nil]; pressed = now() } }
    var state: (hits: [Double?], changed: [Double]) { queue.sync { (hits, changed) } }

    /// Takes one frame: the pixels of both panes and when it was shown. Runs on `queue`.
    func frame(_ panes: [[UInt8]], at time: Double) {
        for pane in 0..<2 {
            if differ(panes[pane], last, pane) { changed[pane] = time }
            if hits[pane] == nil, time > pressed, differ(panes[pane], base, pane) { hits[pane] = time - pressed }
        }
        last = panes
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue, let shown = info[.displayTime] as? UInt64,
              let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { return }
        let time = Double(shown) * timebase, row = CVPixelBufferGetBytesPerRow(pixels)
        let w = Double(CVPixelBufferGetWidth(pixels)), h = Double(CVPixelBufferGetHeight(pixels))
        let panes = [(0.02, 0.48), (0.54, 0.97)].map { left, right in
            var green: [UInt8] = []
            for y in Int(top * h)..<Int(0.6 * h) { for x in Int(left * w)..<Int(right * w) { green.append(bytes[y * row + x * 4 + 1]) } }
            return green
        }
        frame(panes, at: time)
    }

    /// More than 150 clearly different pixels: more than a blinking caret, less than one letter pushing a line along.
    private func differ(_ a: [UInt8], _ panes: [[UInt8]], _ pane: Int) -> Bool {
        guard panes.count == 2, panes[pane].count == a.count else { return false }
        return zip(a, panes[pane]).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 40 ? 1 : 0) } > 150
    }
}

/// Types one key at a time and times each in every one of `panes`, from the event to the frame that shows it.
/// It waits for a slow key, so that a late frame is never taken for the next key. A pane that does not show a key within
/// `limit`, or does not come to rest after it, is not timed any further: its remaining keys are nil, which counts as
/// slow. The other pane goes on, so neither is judged by the other.
func timeKeys(_ count: Int, panes: [Int], limit: Double, recorder: Recorder, press: () -> Void) async throws -> [[Double?]] {
    let warmUp = 2
    var times = [[Double?]](repeating: [], count: 2), timed = panes
    for key in 0..<count + warmUp where !timed.isEmpty {
        recorder.arm()
        press()
        let t = now()
        try await wait(until: t + limit) { let hits = recorder.state.hits; return timed.allSatisfy { hits[$0] != nil } }
        let hits = recorder.state.hits
        if key >= warmUp { for pane in timed { times[pane].append(hits[pane]) } }
        timed.removeAll { hits[$0] == nil }
        // Let the panes rest for 250 ms, then start the next key at a random point of the display's cycle.
        func moves(_ pane: Int) -> Bool { now() - max(t, recorder.state.changed[pane]) < 250 }
        try await wait(until: t + limit + 1000) { !timed.contains(where: moves) }
        timed.removeAll(where: moves)
        try await Task.sleep(for: .microseconds(Int.random(in: 0..<16_000)))
    }
    return times.map { $0 + [Double?](repeating: nil, count: count - $0.count) }
}

let keyLimit = 15_000.0

/// Types "a" at the start of the document.
func type(_ o: Options) async throws -> Never {
    let finished = finishedPreview(o), deadline = try await prepare(o)
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true), id = windowID()
    guard let window = content.windows.first(where: { $0.windowID == id }) else { finish("failed", ["reason": "no window to record"]) }
    let configuration = SCStreamConfiguration()
    configuration.width = Int(window.frame.width)
    configuration.height = Int(window.frame.height)
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
    configuration.showsCursor = false
    configuration.queueDepth = 8
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    let recorder = Recorder(top: o.single ? 0.04 : 0.065), stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration, delegate: nil)
    try stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: recorder.queue)
    try await stream.startCapture()
    try await Task.sleep(for: .milliseconds(800))

    // A pane that does not show the document is not timed: whatever changes there is not the key.
    var shows = [false, false]
    try await wait(until: deadline) {
        shows = image().map { showing(ink($0), like: finished) } ?? shows
        return names(shows, o).isEmpty
    }
    let panes = [0, 1].filter { shows[$0] && !(o.single && $0 == 1) }
    let times = try await timeKeys(o.keys, panes: panes, limit: keyLimit, recorder: recorder) { requireFront(o); press(0) }
    failIfItQuit()
    save(o.shot)
    finish("ok", typed(times, shows: shows, o))
}

/// The result of a typing session.
func typed(_ times: [[Double?]], shows: [Bool], _ o: Options) -> [String: Any] {
    ["source": json(times[0]), "preview": o.single ? [] : json(times[1]), "missing": names(shows, o)]
}

/// Lets the program save its own window layout: set up, then quit the polite way.
func prime(_ o: Options) async throws -> Never {
    try await prepare(o)
    try await Task.sleep(for: .seconds(2))
    save(o.shot)
    let empty = names(image().map { showing(ink($0), like: nil) } ?? [false, false], o)
    if !empty.isEmpty { finish("failed", ["reason": "its \(empty.joined(separator: " and ")) stayed empty"]) }
    NSRunningApplication(processIdentifier: pid)?.terminate()
    let t = now()
    while now() - t < 10_000 {
        if waitpid(pid, nil, WNOHANG) != 0 { pid = 0; finish("ok") }
        try await Task.sleep(for: .milliseconds(50))
    }
    finish("ok", ["note": "had to be killed"], patience: 5)
}

// MARK: Page cache

/// Drops the files under `paths` from the page cache, which needs no special rights, and counts the pages that stayed.
func evict(_ paths: [String]) {
    var files = 0, pages = 0, before = 0, after = 0
    let page = Int(getpagesize())
    for path in paths {
        let below = FileManager.default.enumerator(atPath: path)?.compactMap { $0 as? String } ?? []
        for file in below.isEmpty ? [path] : below.map({ path + "/" + $0 }) {
            var info = stat()
            guard lstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { continue }
            let size = Int(info.st_size), fd = open(file, O_RDONLY)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            guard let map = mmap(nil, size, PROT_READ, MAP_SHARED, fd, 0), map != MAP_FAILED else { continue }
            defer { munmap(map, size) }
            var resident = [CChar](repeating: 0, count: (size + page - 1) / page)
            func count() -> Int { mincore(map, size, &resident) == 0 ? resident.count { $0 & 1 != 0 } : resident.count }
            files += 1; pages += resident.count
            before += count()
            msync(map, size, MS_INVALIDATE)
            after += count()
        }
    }
    output(["status": "ok", "files": files, "pages": pages, "before": before, "after": after])
}

#if !TESTING // test_driver.swift brings its own
@main struct Driver {
    static func main() async throws {
        let o = Options(Array(CommandLine.arguments.dropFirst()))
        switch o.mode {
        case "check":
            output(["status": "ok", "screenRecording": CGPreflightScreenCaptureAccess(), "accessibility": AXIsProcessTrusted()])
        case "evict":
            if o.paths.isEmpty { usage("evict needs a path") }
            evict(o.paths)
        case "launch", "type", "prime":
            if o.command.isEmpty { usage("nothing to start after --") }
            _ = await MainActor.run { NSApplication.shared }
            waitForUser(o)
            do {
                if o.mode == "launch" { launch(o) }
                if o.mode == "type" { try await type(o) }
                try await prime(o)
            } catch { finish("failed", ["reason": "\(error)"]) }
        default: usage("say check, evict, prime, launch or type")
        }
    }
}
#endif
