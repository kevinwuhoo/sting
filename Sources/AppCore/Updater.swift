import AppKit

/// Finds and installs new versions with Sparkle, which only apps made by `scripts/build-app.sh --release` contain.
///
/// Sparkle is not linked, because the system would then load it at every launch, before the first window.
/// It is loaded a few seconds later instead, or when a menu item is chosen, and called through the protocols below.
@MainActor final class Updater: NSObject, NSMenuItemValidation {
    /// Nil in an app you built yourself: an update would replace your build.
    static let shared = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil ? nil : Updater(load: loadSparkle)

    private let load: @MainActor () -> (any SparkleController)?
    private lazy var controller = { isLoaded = true; return load() }()
    private var isLoaded = false

    init(load: @escaping @MainActor () -> (any SparkleController)?) { self.load = load }

    /// Starts the daily checks, once opening a document no longer needs the time.
    func startSoon() {
        Task {
            try? await Task.sleep(for: .seconds(5))
            _ = controller
        }
    }

    @objc func checkForUpdates(_ sender: Any?) { controller?.checkForUpdates(sender) }

    @objc func toggleAutomaticChecks(_ sender: Any?) {
        guard let updater = controller?.updater else { return }
        updater.automaticallyChecksForUpdates.toggle()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // The system also asks this during launch, which must not load Sparkle. Until then, read the setting where Sparkle keeps it.
        let updater = isLoaded ? controller?.updater : nil
        if item.action == #selector(toggleAutomaticChecks) {
            let key = "SUEnableAutomaticChecks"
            let saved = UserDefaults.standard.object(forKey: key) ?? Bundle.main.object(forInfoDictionaryKey: key)
            item.state = updater?.automaticallyChecksForUpdates ?? (saved as? Bool ?? false) ? .on : .off
        }
        guard isLoaded else { return true }
        return item.action == #selector(toggleAutomaticChecks) ? updater != nil : updater?.canCheckForUpdates ?? false
    }

    private static func loadSparkle() -> (any SparkleController)? {
        guard let folder = Bundle.main.privateFrameworksURL, let sparkle = Bundle(url: folder.appending(path: "Sparkle.framework")), sparkle.load(),
              let type = NSClassFromString("SPUStandardUpdaterController") else {
            NSLog("Sparkle could not be loaded, so Sting cannot update itself.")
            return nil
        }
        // Sparkle's classes do not declare these protocols, so an ordinary cast would fail.
        return unsafeBitCast(type, to: (any SparkleController.Type).self).init(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }
}

/// The parts of Sparkle's `SPUStandardUpdaterController` that are used here.
@MainActor @objc protocol SparkleController {
    @objc(initWithStartingUpdater:updaterDelegate:userDriverDelegate:)
    init(startingUpdater: Bool, updaterDelegate: AnyObject?, userDriverDelegate: AnyObject?)
    var updater: any SparkleUpdater { get }
    @objc(checkForUpdates:) func checkForUpdates(_ sender: Any?)
}

/// The parts of Sparkle's `SPUUpdater` that are used here.
@MainActor @objc protocol SparkleUpdater: AnyObject {
    var automaticallyChecksForUpdates: Bool { get set }
    var canCheckForUpdates: Bool { get }
}
