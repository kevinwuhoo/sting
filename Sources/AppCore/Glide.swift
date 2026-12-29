import Foundation
import PreviewCore

/// The motion of the pane that follows: a spring that never overshoots a target at rest.
///
/// The same lines have different heights in the two panes, so an exact follower changes speed at every heading and
/// code block, and it moves only when a message arrives. This evens out both, and trails by about an eighth of a second.
/// The page has the same in JavaScript, because it has to move in step with its own frames.
struct Glide {
    static let stiffness = PreviewPage.glideStiffness

    private(set) var position: Double
    private var speed = 0.0

    init(from position: Double) { self.position = position }

    /// Returns false once it has arrived. It never trails by more than `limit`.
    mutating func step(to target: Double, seconds: Double, limit: Double) -> Bool {
        let gap = min(max(position - target, -limit), limit), push = (speed + Self.stiffness * gap) * seconds, decay = exp(-Self.stiffness * seconds)
        position = target + (gap + push) * decay
        speed = (speed - Self.stiffness * push) * decay
        guard abs(position - target) < 0.5, abs(speed) < 10 else { return true }
        position = target
        return false
    }
}
