import Foundation
import SourceEditing
import SourceHighlighting
import Testing

/// The typing help needs nothing but text: no window, no text view and no main thread. The tests that drive the real
/// editor are in `AssistanceTests`, `TableTests` and `InsertMenuTests`; these are a few of their cases without one.
///
/// `^` is the caret and `‹›` a selection.
@Suite struct SourceEditingTests {
    private func draft(_ marked: String) -> (draft: Draft, text: NSString) {
        var plain = "", selection = NSRange(location: 0, length: 0)
        for c in marked {
            switch c {
            case "^": selection = NSRange(location: plain.utf16.count, length: 0)
            case "‹": selection.location = plain.utf16.count
            case "›": selection.length = plain.utf16.count - selection.location
            default: plain.append(c)
            }
        }
        let text = plain as NSString
        var index = LineIndex()
        index.rebuild(length: text.length) { text.getCharacters($2, range: NSRange(location: $0, length: $1)) }
        return (Draft(text, index, selections: [selection]), text)
    }

    /// Runs a command on marked text and gives the result, marked the same way. Nil when the command leaves the text alone.
    private func run(_ marked: String, _ command: (Draft) -> TextChange?) -> String? {
        let (draft, text) = draft(marked)
        guard let change = command(draft) else { return nil }
        let result = NSMutableString(string: text)
        for edit in change.edits.reversed() { result.replaceCharacters(in: edit.range, with: edit.text) }
        let after = change.selections[0]
        if after.length == 0 { result.insert("^", at: after.location) } else { result.insert("›", at: after.upperBound); result.insert("‹", at: after.location) }
        return result as String
    }

    @Test(arguments: [
        ("- a\n  - ^", "- a\n- ^"), ("1. a\n   - [ ] ^", "1. a\n2. [ ] ^"), ("> - a\n> - ^", "> - a\n>\n> ^"), ("- a ‹b c› d", "- a \n- ^d"),
    ]) func returnContinuesAndEndsLists(before: String, after: String) {
        #expect(run(before) { $0.newline() } == after)
    }

    @Test func returnLeavesOrdinaryTextAlone() {
        #expect(run("plain^") { $0.newline() } == nil)
    }

    @Test(arguments: [
        ("‹- a\n- b\n- c›", false, "‹- a\n  - b\n  - c›"), ("> - a\n> - b^", false, "> - a\n>   - b^"),
        ("1. a\n   1. b^\n   2. c\n   3. d", true, "1. a\n2. b^\n   1. c\n   3. d"),
    ]) func tabNestsListItems(before: String, outward: Bool, after: String) {
        #expect(run(before) { $0.indented(outward: outward) } == after)
    }

    @Test func bracketsAndBackticksComeInPairs() {
        #expect(Draft.reacts(to: 40) && !Draft.reacts(to: 97)) // ( and a
        #expect(run("- ^") { $0.typing(40) } == "- (^)")
        #expect(run("`^`") { $0.deletingPair() } == "^")
    }

    @Test(arguments: [
        ("a ‹b› c", "a **‹b›** c"), ("**a ‹b› c**", "**a** ‹b› **c**"), ("a word^", "a **word**^"),
    ]) func boldGoesOnAndOff(before: String, after: String) {
        #expect(run(before) { $0.toggling(.bold) } == after)
    }

    @Test func tabAndReturnMoveThroughATable() {
        #expect(run("text\n| a^ | b |\n|--:|:--|") { $0.nextCell(backward: false) } == "text\n|   a | ‹b›   |\n| --: | :-- |")
        #expect(run("| a | b |\n|---|---|^") { $0.cellBelow() } == "| a   | b   |\n| --- | --- |\n|     | ^    |")
        #expect(draft("no table^").draft.tableCommands() == nil)
        #expect(draft("| a^ |\n|---|").draft.tableCommands()?.commands.contains(.insertRowBelow) == true)
    }

    @Test func aSlashOffersBlocksOnlyOnAnEmptyLine() {
        #expect(run("/^") { $0.insertions().isEmpty ? nil : $0.inserting(.format(.heading2), from: 0) } == "## ^")
        #expect(run("text /^") { $0.insertions().isEmpty ? nil : $0.inserting(.divider, from: 5) } == nil)
    }
}
