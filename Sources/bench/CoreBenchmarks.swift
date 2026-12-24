import Foundation
import MarkdownCore
import SourceHighlighting
import TestCorpus

/// No windows, so these are the steadiest numbers.
@MainActor func runCoreBenchmarks(_ report: Report) {
    for (label, text, count, budget) in [
        ("100 KB", Corpus.mixed(bytes: 100_000), 200, 3.0),
        ("1 MB", Corpus.mixed(bytes: 1_000_000), 40, 25.0),
        ("1 MB unicode", Corpus.mixed(bytes: 1_000_000, unicode: true), 40, 25.0),
    ] {
        let snapshot = TextSnapshot(copying: text as NSString)
        report.measure("parse and render, \(label)", count: count, budget: budget) { _ = snapshot.withUTF8(GFMDialect().render) }
    }

    let text = Corpus.mixed(bytes: 1_000_000)
    let old = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render)
    let new = TextSnapshot(copying: (text + "x") as NSString).withUTF8(GFMDialect().render)
    report.measure("find changed blocks, 1 MB", count: 100, budget: 1) { _ = BlockSplice(from: old.blocks, to: new.blocks) }

    let source = NSMutableString(string: text)
    let read: LineIndex.Reader = { source.getCharacters($2, range: NSRange(location: $0, length: $1)) }
    var index = LineIndex()
    report.measure("index lines on open, 1 MB", count: 40, budget: 6) { index.rebuild(length: source.length, read: read) }
    let middle = index.start(of: index.count / 2)
    report.measure("index one keystroke, 1 MB", count: 200, budget: 0.3) {
        source.insert("x", at: middle)
        _ = index.edit(location: middle, newLength: 1, delta: 1, read: read)
    }
    var tokens: [Token] = []
    report.measure("colour 60 lines", count: 200, budget: 0.3) { index.tokens(in: 5_000..<5_060, read: read, into: &tokens) }
}
