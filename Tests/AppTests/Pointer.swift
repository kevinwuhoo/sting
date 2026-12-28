import AppKit

/// Moves the pointer in the preview, without the real one. WebKit ignores moves in a window that is not in front, and
/// tests never take the keyboard, so the window only claims to have it.
extension Harness {
    func pretendToBeInFront() async throws { try await controller.window!.pretendToBeInFront() }

    /// In the page's coordinates.
    func movePointer(to point: NSPoint, _ type: NSEvent.EventType = .mouseMoved) async throws {
        let window = controller.window!
        try await pretendToBeInFront()
        let place = preview.convert(point, to: nil), time = ProcessInfo.processInfo.systemUptime
        let event = type == .mouseExited
            ? NSEvent.enterExitEvent(with: type, location: place, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
            : NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        let selector = type == .mouseExited ? #selector(NSResponder.mouseExited) : #selector(NSResponder.mouseMoved)
        // One of the view's tracking areas passes moves on to the page.
        for case let owner as NSObject in preview.trackingAreas.map(\.owner) where owner !== preview && owner.responds(to: selector) {
            owner.perform(selector, with: event)
            return
        }
    }
}

extension NSWindow {
    func pretendToBeInFront() async throws {
        guard !NSWindow.front.contains(self) else { return }
        _ = NSWindow.canPretend
        NSWindow.front.add(self)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: self)
        try await Task.sleep(for: .milliseconds(150)) // until the page knows
    }
}

private extension NSWindow {
    static let front = NSHashTable<NSWindow>.weakObjects()
    static let canPretend: Void = method_exchangeImplementations(class_getInstanceMethod(NSWindow.self, #selector(getter: isKeyWindow))!,
                                                                 class_getInstanceMethod(NSWindow.self, #selector(getter: isFrontOrKey))!)
    /// The two have changed places, so this asks the original.
    @objc var isFrontOrKey: Bool { Self.front.contains(self) || isFrontOrKey }
}
