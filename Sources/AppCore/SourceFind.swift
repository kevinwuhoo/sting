import AppKit
import PreviewCore
import DocumentIO

/// Find in the source. The bar is the scroll view's own find bar, which AppKit places above the text.
extension EditorView: FindHost {
    var findBar: FindBar? {
        get { findBarView as? FindBar }
        set { findBarView = newValue }
    }
    var canReplace: Bool { true }
    var drawsLineBelowFindBar: Bool { true } // the scroll view does
    var canFind: Bool { true }
    var hasSelection: Bool { textView.selectedRange().length > 0 }

    func showFindBar() {
        guard !isFindBarVisible else { return }
        isFindBarVisible = true
        noteFoundMatch()
        textView.needsDisplay = true
    }

    func hideFindBar() {
        guard isFindBarVisible else { return }
        findBar?.stop()
        window?.makeFirstResponder(textView)
        isFindBarVisible = false
        found = nil
        noteFoundMatch()
        highlightMatches()
    }

    func findBarHeightChanged() {
        if isFindBarVisible { findBarViewDidChangeHeight() }
        textView.needsDisplay = true
    }

    func searchChanged() {
        noteFoundMatch()
        textView.needsDisplay = true // for the marks
    }

    func willFind() { onUserInput() }

    // MARK: Going to matches

    func selectFirst(_ rules: FindRules?) async {
        searchChanged()
        guard let rules else { return collapseSelection() }
        guard let matches = await matches(rules) else { return }
        let start = textView.selectedRange().location
        await select(first(matches, rules, from: start))
    }

    func selectNext(_ rules: FindRules, backwards: Bool) async {
        guard let matches = await matches(rules) else { return }
        let selected = textView.selectedRange()
        await select(backwards ? last(matches, rules, before: selected.location) : first(matches, rules, from: selected.upperBound))
    }

    /// The first match from `start` on, or else the first of all. Looks further if `matches` does not list them all.
    private func first(_ matches: [NSRange], _ rules: FindRules, from start: Int) async -> NSRange? {
        if let match = matches.first(where: { $0.location >= start }) { return match }
        guard matches.count > FindCount.most else { return matches.first }
        let more = await SourceMatches.find(rules, in: text, range: NSRange(location: start, length: utf16Count - start), most: 1)
        return more.first ?? matches.first
    }

    private func last(_ matches: [NSRange], _ rules: FindRules, before end: Int) async -> NSRange? {
        let match = matches.last { $0.upperBound <= end }
        guard matches.count > FindCount.most, match == nil || match == matches.last else { return match ?? matches.last }
        let text = text
        if let match = await SourceMatches.last(rules, in: text, before: end) { return match }
        return await SourceMatches.last(rules, in: text, before: text.utf16.count)
    }

    /// Unless the text has changed since the match was looked for.
    private func select(_ match: NSRange?) {
        guard found?.version == version, !Task.isCancelled else { return }
        guard let match else { return collapseSelection() }
        textView.setSelectedRange(match)
        textView.scrollRangeToVisible(match)
        noteFoundMatch() // the same selection can be a match now
        if window?.isVisible == true { textView.showFindIndicator(for: match) }
    }

    private func collapseSelection() {
        let start = textView.selectedRange().location
        if hasSelection { textView.setSelectedRange(NSRange(location: start, length: 0)) }
        noteFoundMatch()
    }

    // MARK: Counting

    /// Off the main thread, unless they are known. Nil if the text changed meanwhile. One more than `FindCount.most`
    /// means that there are more.
    private func matches(_ rules: FindRules) async -> [NSRange]? {
        if let found, found.rules == rules, found.version == version { return found.matches }
        let before = version, matches = await SourceMatches.find(rules, in: text)
        guard before == version, !Task.isCancelled else { return nil }
        found = (rules, before, matches)
        return matches
    }

    func count(_ rules: FindRules) async -> FindCount? {
        guard let matches = await matches(rules) else { return nil }
        return FindCount(index: matches.firstIndex(of: textView.selectedRange()).map { $0 + 1 }, total: matches.count)
    }

    func shareSelection() { FindRules.share(selection: textView.textStorage!.mutableString.substring(with: textView.selectedRange())) }

    // MARK: Replacing

    func replaceSelected(_ rules: FindRules, with replacement: String) async -> Bool {
        guard await matches(rules) != nil else { return false }
        let selected = textView.selectedRange(), replacement = TextFile.normalizingLineEndings(replacement)
        let isDone = isMatch(selected, rules) && change(selected, to: replacement, name: "Replace")
        if isDone { textView.setSelectedRange(NSRange(location: selected.location + replacement.utf16.count, length: 0)) }
        await selectNext(rules, backwards: false)
        return isDone
    }

    /// One edit from the first match to the last, and so one step to undo. The caret and what is in view stay with their text.
    func replaceAll(_ rules: FindRules, with replacement: String) async -> Int? {
        let before = version, old = text, matches = await SourceMatches.find(rules, in: old, most: .max)
        guard before == version, !isComposing, !isLocked, !Task.isCancelled else { return nil }
        guard let first = matches.first, let last = matches.last else { return 0 }
        let replacement = TextFile.normalizingLineEndings(replacement), length = replacement.utf16.count
        let source = old as NSString, new = NSMutableString()
        let line = visibleLines().lowerBound, place = Place(selection: textView.selectedRange(), line: line, offset: offset(ofLine: line))
        let caret = place.selection.location, top = index.start(of: line)
        var end = first.location, newCaret = caret, newTop = top
        for match in matches {
            new.append(source.substring(with: NSRange(location: end, length: match.location - end)))
            new.append(replacement)
            end = match.upperBound
            if match.upperBound <= caret { newCaret += length - match.length } else if match.location < caret { newCaret += match.location + length - caret }
            if match.upperBound <= top { newTop += length - match.length } else if match.location < top { newTop += match.location - top }
        }
        // An undo leaves everything it changed selected, so the place is put back after it. The last one registered runs
        // first, hence one on each side of the change.
        let undo = documentUndoManager
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping() }
        putBack(place, whenUndoing: true)
        guard change(NSRange(location: first.location, length: last.upperBound - first.location), to: new as String, name: "Replace All") else { return nil }
        let newPlace = Place(selection: NSRange(location: newCaret, length: 0), line: index.line(at: newTop), offset: place.offset)
        show(newPlace)
        putBack(newPlace, whenUndoing: false)
        return matches.count
    }

    /// The selection, and which line is at the top.
    private struct Place { var selection: NSRange, line: Int, offset: CGFloat }

    private func show(_ place: Place) {
        textView.setSelectedRange(NSIntersectionRange(place.selection, NSRange(location: 0, length: utf16Count)).length == place.selection.length ? place.selection : NSRange(location: 0, length: 0))
        scroll(line: Double(min(place.line, lineCount - 1)), toOffset: place.offset)
    }

    /// Goes from undo to redo and back.
    private func putBack(_ place: Place, whenUndoing: Bool) {
        documentUndoManager?.registerUndo(withTarget: self) { editor in
            if editor.documentUndoManager?.isUndoing == whenUndoing { editor.show(place) }
            editor.putBack(place, whenUndoing: whenUndoing)
        }
    }

    private func change(_ range: NSRange, to text: String, name: String) -> Bool {
        guard !isComposing else { return false }
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: range, replacementString: text) else { return false }
        textView.textStorage!.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: SyntaxTheme.base))
        textView.didChangeText()
        documentUndoManager?.setActionName(name)
        textView.breakUndoCoalescing()
        return true
    }

    // MARK: Marks

    private func isMatch(_ range: NSRange, _ rules: FindRules) -> Bool {
        guard range.length > 0 else { return false }
        return SourceMatches.find(rules, in: textView.textStorage!.mutableString, range: NSRange(location: range.location, length: 1), most: 1).first == range
    }

    /// Call when the selection or what is searched for has changed.
    func noteFoundMatch() {
        let selected = textView.selectedRange(), rules = isFindBarVisible ? findBar?.rules : nil
        let match = rules.map { isMatch(selected, $0) } == true ? selected : nil
        showFoundMatch(match)
        textView.selectedTextAttributes = match == nil ? usualSelection : [.backgroundColor: NSColor.findHighlightColor, .foregroundColor: NSColor.black]
    }

    /// Marks the matches in view. Called before every drawing, so it only looks at text that it has not seen yet.
    func highlightMatches() {
        let all = NSRange(location: 0, length: utf16Count)
        guard isFindBarVisible, let rules = findBar?.rules else {
            if marked != nil { textView.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all) }
            return marked = nil
        }
        let lines = visibleLines(), start = index.start(of: lines.lowerBound)
        let range = NSRange(location: start, length: index.start(of: lines.upperBound) - start)
        if let marked, marked.rules == rules, marked.version == version {
            if marked.range.intersection(range) == range { return }
        } else if marked != nil {
            textView.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
        }
        marked = (rules, version, range)
        guard range.length < 200_000 else { return } // a very long line
        for match in SourceMatches.find(rules, in: textView.textStorage!.mutableString, range: range, most: 2000, tries: 5000) {
            textView.layoutManager?.addTemporaryAttribute(.backgroundColor, value: SourceLayoutManager.mark, forCharacterRange: match)
        }
    }
}

/// Selections are grey while the keyboard is elsewhere, such as in the find bar. The match that Find is at is not.
final class SourceLayoutManager: NSLayoutManager {
    var foundMatch: NSRange?

    static let mark = NSColor.findHighlightColor.withAlphaComponent(0.3)

    /// Called for the marks too, which come first and lie below.
    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
        guard let foundMatch, range.length > 0, foundMatch.intersection(range) == range, color != Self.mark else {
            return super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color)
        }
        NSColor.findHighlightColor.setFill()
        for i in 0..<count { rects[i].fill() }
        color.setFill()
    }
}
