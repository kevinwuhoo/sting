import Foundation
import SourceEditing
import SourceHighlighting
import Testing

/// `‹›` is the selection.
@Suite struct RichSelectionTests {
    private func markdown(_ marked: String) -> String {
        let start = (marked as NSString).range(of: "‹").location, end = (marked as NSString).range(of: "›").location - 1
        let text = marked.replacing(#/[‹›]/#, with: "") as NSString
        var index = LineIndex()
        index.rebuild(length: text.length) { text.getCharacters($2, range: NSRange(location: $0, length: $1)) }
        return RichSelection(text, index, range: NSRange(location: start, length: end - start)).markdown(in: text as String)
    }

    @Test(arguments: [
        // What is selected and no more
        ("a ‹*b* c› d", "*b* c"), ("# ‹Title›", "Title"), ("- ‹one›", "one"), ("a\n‹# T\n\nx›\ny", "# T\n\nx"), ("‹# T›", "# T"),
        // Over several lines, the first one keeps what it is
        ("x\n\n- ‹one\n- two›", "- one\n- two"), ("x\n# ‹T\nb›", "# T\nb"), ("x\n> ‹a\n> b›", "> a\n> b"), ("x\n- [ ] ‹a\n- [x] b›", "- [ ] a\n- [x] b"), ("x\n- o‹ne\n- two›", "ne\n- two"),
        // Nested items are not code
        ("- a\n‹    - b\n    - c\n- d›", "- b\n- c\n- d"), ("- a\n    ‹- b›", "- b"), ("- a\n    - ‹b\n        - c›", "- b\n    - c"),
        // Code stays code
        ("x\n```js\n‹a *b*›\nc\n```", "```js\na *b*"), ("x\n```js\na\nb ‹c\n```\nd›", "```js\nc\n```\nd"), ("x\n```js\na\n‹```\nd›", "d"), ("x\n‹```js\na›", "```js\na"),
        ("> ```js\n> x ‹a\n> b›", "> ```js\n> x a\n> b"), ("- a\n\n  ```js\n  b ‹*c*›\n  ```", "```js\n*c*"), ("- a\n  - b\n\n    ```js\n    c ‹*d*›\n    ```", "```js\n*d*"), ("x\n\n    a ‹*b*›", "    a *b*"),
        // Not frontmatter
        ("x\n\n‹---\na: b\n---›", "\n---\na: b\n---"), ("‹---\na: b\n---\nx›", "---\na: b\n---\nx"),
        // Links find their addresses
        ("a ‹[b] c›\n\n[b]: https://x.com\n[^1]: note", "[b]: https://x.com\n\n[b] c"), ("‹---\na: b\n---\n[b]›\n\n[b]: /u", "---\na: b\n---\n[b]: /u\n\n[b]"), ("a ‹b› c\n\n[b]: /u", "b"),
    ]) func rendersWhatIsSelected(marked: String, expected: String) { #expect(markdown(marked) == expected) }
}
