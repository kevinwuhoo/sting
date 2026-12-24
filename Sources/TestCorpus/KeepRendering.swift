import Foundation

extension NSObject {
    /// WebKit pauses a page it believes is hidden, for example behind other windows. Tests and benchmarks need it to
    /// keep going. This uses a private setting, so call it on a web view from those only, never from the app.
    public func keepRenderingWhenHidden() {
        let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard responds(to: selector) else { return }
        typealias Setter = @convention(c) (NSObject, Selector, Bool) -> Void
        unsafeBitCast(method(for: selector), to: Setter.self)(self, selector, false)
    }
}
