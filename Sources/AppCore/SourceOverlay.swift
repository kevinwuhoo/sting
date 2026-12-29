import AppKit

/// Something that lives over the source text and reacts to what happens there: a bar, a menu, buttons.
///
/// `EditorView` and `SourceTextView` tell every overlay in `SourceTextView.overlays` about each event and know nothing
/// else about them. A new one is a subclass in a file of its own and a line in that list. It is a class rather than a
/// protocol with defaults, so that the compiler finds a misspelt event.
///
/// All of them are made with the text view, before the first window is drawn, so they make their views when they are
/// first shown. The events for text, selection and scrolling come with every key or frame: do nothing there unless
/// there is something to do.
@MainActor class SourceOverlay {
    /// The text view owns its overlays, so it is there whenever one of them runs. Whatever outlives a call, such as a
    /// task, has to hold the overlay weakly, and a delayed call has to go to the text view, which AppKit then keeps
    /// until it is made. An overlay that outlived its text view would stop here rather than use freed memory.
    unowned let textView: SourceTextView

    init(over textView: SourceTextView) { self.textView = textView }

    var editor: EditorView? { textView.delegate as? EditorView }

    // MARK: Text and selection

    /// `byUser` is false for a change from outside the pane, such as another program's or a click on a task in the preview.
    func textChanged(byUser: Bool) {}
    /// The text may be in the middle of a change, so this must not look at the layout.
    func selectionChanged(byUser: Bool) {}
    /// An input method has changed the text it is composing. AppKit does not always say that the text has changed.
    func compositionChanged() {}

    // MARK: Layout

    func scrolled() {}
    /// The text is about to wrap anew, for another width, text size or indent.
    func layoutWillChange() {}
    /// Whether it is on screen and has to be placed again when the layout changes.
    var followsLayout: Bool { false }
    /// The layout or the size of the pane has changed. Comes a moment later, and only if an overlay follows the layout.
    func layoutChanged() {}

    // MARK: Pointer, keyboard and focus

    /// The user has pressed a key or turned the wheel, which has not done anything yet.
    func userWillAct() {}
    /// Before the text view sees the click.
    func pointerPressed() {}
    /// After the click or drag, with its selection made.
    func pointerReleased() {}
    /// Not while the pointer is over an overlay.
    func pointerMoved(to point: NSPoint) {}
    func pointerLeft() {}
    func contextMenuWillOpen() {}
    func focusLost() {}
    func focusGained() {}

    /// Whether it took the key, which then goes no further. Comes before input methods and shortcuts of the text view.
    func handles(key event: NSEvent) -> Bool { false }
    /// Whether it took what a key stands for, such as `moveDown`.
    func handles(_ command: Selector) -> Bool { false }
    /// Whether it took Escape, which nothing in front of the text wanted.
    func handlesEscape() -> Bool { false }

    /// The views on screen, for VoiceOver and for the shape of the pointer.
    var shown: [NSView] { [] }
}
