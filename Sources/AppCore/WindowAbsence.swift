import AppKit

/// Tells when the user has had a window put away for a while, as a tab behind another one or in the Dock, and when it
/// is back.
///
/// A window that merely cannot be seen is not away: behind a locked screen or another app that is true of the one in
/// front too, and the user expects to find that as it was.
@MainActor final class WindowAbsence: NSObject {
    /// Long enough that going back and forth between documents does not count. Tests use less, and so can someone who
    /// wants to see it happen: start the app with `-PutAwayAfterSeconds 30`.
    static var limit: Duration = {
        let seconds = UserDefaults.standard.double(forKey: "PutAwayAfterSeconds")
        return .seconds(seconds > 0 ? seconds : 600)
    }()

    private weak var window: NSWindow?
    private let onLongAbsence: () -> Bool
    private let onReturn: () -> Void
    private var tabs: NSKeyValueObservation?
    /// Runs only while the window is away.
    private var timer: Task<Void, any Error>?

    /// `onLongAbsence` returns false if this is a bad moment, and is then called again after the same time.
    /// `onReturn` is called after a short absence too.
    init(of window: NSWindow, onLongAbsence: @escaping () -> Bool, onReturn: @escaping () -> Void) {
        self.window = window
        self.onLongAbsence = onLongAbsence
        self.onReturn = onReturn
        super.init()
        // AppKit promises to tell when another tab is selected. That it also tells when the window moves to another
        // group, or out of one, it does not promise, so a window that the user works in again is looked at as well.
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(check), name: name, object: window)
        }
        // At once, for a window that opens behind another.
        tabs = window.observe(\.tabGroup?.selectedWindow, options: .initial) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    isolated deinit { timer?.cancel() }

    private var isAway: Bool {
        guard let window else { return false }
        return window.isMiniaturized || window.tabGroup?.selectedWindow.map { $0 !== window } == true
    }

    @objc private func check() {
        if isAway {
            guard timer == nil else { return }
            timer = Task { [weak self] in
                repeat {
                    try await Task.sleep(for: Self.limit)
                    try Task.checkCancellation() // it may have come back just now
                } while self?.putAway() == false
            }
        } else if let timer {
            timer.cancel()
            self.timer = nil
            onReturn()
        }
    }

    /// False to try again after the same time.
    private func putAway() -> Bool {
        guard isAway else { // back without a word: what is in plain view stays
            check()
            return true
        }
        return onLongAbsence()
    }
}
