import AVFoundation
import AppKit
import ScreenCaptureKit
@testable import AppCore

/// Films a Sting window for the guide: only that window, without the real pointer and without taking the keyboard.
/// The pointer and the names of keys are drawn on top.
@MainActor final class Film {
    let h: Harness
    private let overlay: Overlay
    private var stream: SCStream?, recording: SCRecordingOutput?
    private let watcher = Watcher()
    private var began = ContinuousClock.now
    private let file: URL
    private var view: SourceTextView { h.editor.textView }

    /// Windows draw as they do in the app in front: coloured ticks and buttons. They still do not take the keyboard.
    static let lookActive: Void = {
        let yes: @convention(block) (NSWindow) -> Bool = { _ in true }
        for name in ["_hasActiveAppearance", "_hasKeyAppearance", "hasKeyAppearance", "_hasMainAppearance", "hasMainAppearance", "_hasActiveControls"] {
            guard let method = class_getInstanceMethod(NSWindow.self, Selector(name)) else { continue }
            method_setImplementation(method, imp_implementationWithBlock(yes))
        }
    }()

    /// The part of the window below the toolbar and above its round corners.
    private static let corner = 30.0

    init(_ h: Harness, _ name: String, in folder: URL, isDark: Bool, size: NSSize, layout: DocumentWindowController.Layout) async throws {
        self.h = h
        file = folder.appending(path: name)
        let window = h.controller.window!
        Self.lookActive
        window.minSize = .zero
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        window.ignoresMouseEvents = true // the real pointer may be over it
        h.controller.changeLayout(NSMenuItem.tagged(layout.rawValue))
        let bar = window.frame.height - window.contentLayoutRect.height
        window.setFrame(NSRect(x: 60, y: 120, width: size.width, height: size.height + bar + Self.corner), display: true)
        overlay = Overlay(frame: window.contentView!.superview!.bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.captionBottom = Self.corner
        window.contentView!.superview!.addSubview(overlay)
        try await h.pretendToBeInFront()
        window.makeFirstResponder(nil) // the caret shows when the text gets the keyboard in a window in front
        window.makeFirstResponder(h.editor.textView)
        try await h.settle()
        try await pause(0.6)
    }

    private func configuration() -> SCStreamConfiguration {
        let window = h.controller.window!, bar = window.frame.height - window.contentLayoutRect.height
        let c = SCStreamConfiguration(), area = NSRect(x: 0, y: bar, width: window.frame.width, height: window.frame.height - bar - Self.corner)
        c.sourceRect = area
        (c.width, c.height) = (Int(area.width * 2), Int(area.height * 2))
        c.showsCursor = false
        c.ignoreShadowsSingleWindow = true
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        c.colorSpaceName = CGColorSpace.sRGB
        c.captureResolution = .best
        return c
    }

    private func filter() async throws -> SCContentFilter {
        let number = CGWindowID(h.controller.window!.windowNumber)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return SCContentFilter(desktopIndependentWindow: try need(content.windows.first { $0.windowID == number }))
    }

    func start() async throws {
        let stream = SCStream(filter: try await filter(), configuration: configuration(), delegate: nil)
        let options = SCRecordingOutputConfiguration()
        options.outputURL = file.appendingPathExtension("mov")
        options.outputFileType = .mov
        options.videoCodecType = .hevc
        try? FileManager.default.removeItem(at: options.outputURL)
        let recording = SCRecordingOutput(configuration: options, delegate: watcher)
        try stream.addRecordingOutput(recording)
        (self.stream, self.recording) = (stream, recording)
        try await stream.startCapture()
        try await h.until("filming", .seconds(5)) { self.watcher.hasStarted }
        began = .now
    }

    /// The moment to show before the clip plays.
    func poster() throws {
        let time = (ContinuousClock.now - began) / .seconds(1)
        try Data(String(format: "%.2f", time).utf8).write(to: file.appendingPathExtension("poster"))
    }

    /// The film itself ends with the last change.
    func stop() async throws {
        let time = (ContinuousClock.now - began) / .seconds(1)
        try Data(String(format: "%.2f", time).utf8).write(to: file.appendingPathExtension("length"))
        try await stream?.stopCapture()
        try await h.until("film saved", .seconds(10)) { self.watcher.hasFinished }
    }

    func still() async throws {
        let image = try await SCScreenshotManager.captureImage(contentFilter: try await filter(), configuration: configuration())
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: file.appendingPathExtension("png"))
    }

    /// A whole window with its title bar and round corners.
    static func still(of window: NSWindow, _ name: String, in folder: URL) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let shown = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { throw Missing() }
        let c = SCStreamConfiguration()
        (c.width, c.height) = (Int(window.frame.width * 2), Int(window.frame.height * 2))
        (c.showsCursor, c.ignoreShadowsSingleWindow, c.captureResolution, c.colorSpaceName) = (false, true, .best, CGColorSpace.sRGB)
        c.backgroundColor = .clear
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: shown), configuration: c)
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: folder.appending(path: name + ".png"))
    }

    // MARK: Acting

    func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

    func type(_ text: String, every seconds: Double = 0.075) async throws {
        for character in text {
            h.type(String(character))
            try await pause(seconds)
        }
    }

    func press(_ name: String, _ selector: Selector) async throws {
        overlay.show(name)
        try await pause(0.25)
        view.doCommand(by: selector)
        try await pause(0.75)
    }

    /// For what a key does that is not a text command.
    func press(_ name: String, _ action: () throws -> Void) async throws {
        overlay.show(name)
        try await pause(0.25)
        try action()
        try await pause(0.75)
    }

    /// A note at the same place as the keys, until the next one.
    func say(_ text: String?) { overlay.show(text, stays: true) }

    func location(of text: String, end: Bool = false) -> Int {
        let r = (h.editor.text as NSString).range(of: text)
        precondition(r.location != NSNotFound, text)
        return end ? r.upperBound : r.location
    }

    /// The place of a letter in the window.
    func place(of location: Int) -> NSPoint {
        let window = h.controller.window!
        let r = window.convertFromScreen(view.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil))
        return NSPoint(x: r.minX, y: r.midY)
    }

    func movePointer(to place: NSPoint, _ cursor: NSCursor = .arrow, over seconds: Double = 0.6, whileMoving: ((NSPoint) -> Void)? = nil) async throws {
        overlay.cursor = cursor
        let from = overlay.pointer ?? NSPoint(x: place.x + 90, y: place.y - 70), steps = max(1, Int(seconds * 60))
        for i in 1...steps {
            let t = Double(i) / Double(steps), eased = t * t * (3 - 2 * t)
            let p = NSPoint(x: from.x + (place.x - from.x) * eased, y: from.y + (place.y - from.y) * eased)
            overlay.pointer = p
            whileMoving?(p)
            try await pause(1 / 60)
        }
    }

    func click() async throws {
        overlay.isPressed = true
        try await pause(0.12)
        overlay.isPressed = false
    }

    var cursor: NSCursor { get { overlay.cursor } set { overlay.cursor = newValue } }

    func hidePointer() { overlay.pointer = nil }

    /// Moves over the source, which reacts to it.
    func hover(to place: NSPoint, over seconds: Double = 0.6) async throws {
        try await movePointer(to: place, over: seconds) { self.view.updateTableButtons(at: self.view.convert($0, from: nil)) }
    }

    /// Selects by dragging, as the mouse does.
    func drag(over text: String) async throws {
        let range = (h.editor.text as NSString).range(of: text)
        try await movePointer(to: place(of: range.location), .iBeam)
        try await pause(0.15)
        for length in 1...range.length {
            h.select(range.location, length)
            overlay.pointer = place(of: range.location + length)
            try await pause(0.045)
        }
        view.selectionMade()
    }

    func center(of rect: NSRect, in view: NSView) -> NSPoint { view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil) }

    /// Where the page shows something, in the window. `script` leaves a rectangle in `r`.
    func placeInPreview(_ script: String) async throws -> NSPoint {
        let p = try need(try await h.js(script + "\nreturn [r.x + r.width / 2, r.y + r.height / 2]") as? [Double])
        return h.preview.convert(NSPoint(x: p[0], y: p[1]), to: nil)
    }
    static func word(_ word: String) -> String {
        """
        const walker = document.createTreeWalker(document.querySelector('main'), NodeFilter.SHOW_TEXT);
        let r = null;
        for (let n; !r && (n = walker.nextNode());) {
          const i = n.data.indexOf('\(word)');
          if (i >= 0) { const range = document.createRange(); range.setStart(n, i); range.setEnd(n, i + \(word.utf16.count)); r = range.getBoundingClientRect(); }
        }
        """
    }
    func clickInPreview(at place: NSPoint, clicks: Int = 1) async throws {
        for count in 1...clicks {
            overlay.isPressed = true
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: h.controller.window!.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
                if type == .leftMouseDown { h.preview.mouseDown(with: event) } else { h.preview.mouseUp(with: event) }
            }
            try await pause(0.1)
            overlay.isPressed = false
            if count < clicks { try await pause(0.06) }
        }
    }

    struct Missing: Error {}
    private func need<T>(_ value: T?) throws -> T { if let value { value } else { throw Missing() } }
}

private extension NSMenuItem {
    static func tagged(_ tag: Int) -> NSMenuItem { let item = NSMenuItem(); item.tag = tag; return item }
}

private final class Watcher: NSObject, SCRecordingOutputDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var started = false, finished = false
    var hasStarted: Bool { lock.withLock { started } }
    var hasFinished: Bool { lock.withLock { finished } }
    func recordingOutputDidStartRecording(_ output: SCRecordingOutput) { lock.withLock { started = true } }
    func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) { lock.withLock { finished = true } }
}

/// Lies over the whole window and lets everything through.
private final class Overlay: NSView {
    var pointer: NSPoint? { didSet { needsDisplay = true } }
    var cursor = NSCursor.arrow { didSet { needsDisplay = true } }
    var isPressed = false { didSet { needsDisplay = true } }
    var captionBottom = 0.0
    private var caption: String?, shows = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String?, stays: Bool = false) {
        caption = text
        needsDisplay = true
        shows += 1
        let now = shows
        if !stays { DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { if self.shows == now { self.caption = nil; self.needsDisplay = true } } }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let caption {
            let text = NSAttributedString(string: caption, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white])
            let size = text.size(), box = NSRect(x: ((bounds.width - size.width) / 2 - 14).rounded(), y: captionBottom + 14, width: size.width.rounded(.up) + 28, height: 32)
            NSColor(srgbRed: 0.35, green: 0.21, blue: 0.72, alpha: 0.96).setFill() // the guide's violet
            NSBezierPath(roundedRect: box, xRadius: 9, yRadius: 9).fill()
            text.draw(at: NSPoint(x: box.minX + 14, y: box.midY - size.height / 2))
        }
        if let p = pointer {
            if isPressed {
                NSColor.controlAccentColor.withAlphaComponent(0.35).setFill()
                NSBezierPath(ovalIn: NSRect(x: p.x - 13, y: p.y - 13, width: 26, height: 26)).fill()
            }
            let image = cursor.image, spot = cursor.hotSpot
            image.draw(in: NSRect(x: p.x - spot.x, y: p.y - image.size.height + spot.y, width: image.size.width, height: image.size.height))
        }
    }
}
