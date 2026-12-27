import Foundation

/// The box of a task in a list: `- [ ] like this`.
///
/// The parser leaves a note in the HTML of each box that says where the box is in the source. The page takes the note
/// out again and sends it back when the box is clicked, so nothing has to be searched for.
public enum TaskBox {
    /// The attribute that holds the note. Raw HTML in a document cannot guess the name, so it cannot pass for a real box.
    public static let attribute = "task-" + (0..<4).map { _ in String(UInt32.random(in: 0 ... .max), radix: 16) }.joined()
    private static var opening: String { attribute + "=\"" }
    fileprivate static let tick = " checked=\"\""

    /// `line` counts from the start of the block, so that the HTML stays the same when the block moves.
    static func html(line: Int, column: Int, isTicked: Bool) -> String {
        "<input type=\"checkbox\" \(opening)\(line).\(column)\"\(isTicked ? tick : "") /> "
    }

    /// The same HTML, in a block that starts so many lines earlier.
    static func move(_ html: String, by lines: Int) -> String {
        let parts = html.components(separatedBy: opening)
        guard lines != 0, parts.count > 1 else { return html }
        return parts[0] + parts.dropFirst().map {
            let number = $0.prefix { $0 != "." }
            return opening + "\(Int(number)! + lines)" + $0.dropFirst(number.count)
        }.joined()
    }

    /// Whether the box is ticked whose `[` is at `column`, or nil if there is no task box there.
    /// Takes UTF-8 as well as UTF-16, which count alike because only ASCII can come before a box.
    public static func state<Unit: UnsignedInteger>(in line: some RandomAccessCollection<Unit>, at column: Int) -> Bool? {
        func unit(_ i: Int) -> Unit? { i >= 0 && i < line.count ? line[line.index(line.startIndex, offsetBy: i)] : nil }
        func isBlank(_ c: Unit?) -> Bool { c == 32 || c == 9 }
        guard unit(column) == 91, unit(column + 2) == 93, let mark = unit(column + 1), mark == 32 || mark | 32 == 120,
              unit(column + 3) == nil || isBlank(unit(column + 3)), isBlank(unit(column - 1)),
              line.prefix(column).allSatisfy({ $0 < 128 }) else { return nil }
        var i = column - 1
        while isBlank(unit(i)) { i -= 1 }
        guard let marker = unit(i) else { return nil }
        let isBullet = marker == 45 || marker == 43 || marker == 42
        let isNumber = (marker == 46 || marker == 41) && unit(i - 1).map { $0 >= 48 && $0 <= 57 } == true
        return isBullet || isNumber ? mark != 32 : nil
    }
}

extension RenderedDocument {
    public struct TaskItem {
        public var line: Int, column: Int, isTicked: Bool
        fileprivate var block: Int, end: String.Index
    }

    /// The box that the page knows by this note.
    public func task(_ note: String, inBlock block: Int) -> TaskItem? {
        let numbers = note.split(separator: ".").compactMap { Int($0) }
        guard numbers.count == 2, blocks.indices.contains(block) else { return nil }
        let html = blocks[block].html
        guard let place = html.range(of: "\(TaskBox.attribute)=\"\(note)\"", options: .literal) else { return nil }
        return TaskItem(line: blocks[block].startLine + numbers[0], column: numbers[1],
                    isTicked: html[place.upperBound...].hasPrefix(TaskBox.tick), block: block, end: place.upperBound)
    }

    /// Gives the HTML that rendering the text would, once the box has been changed there.
    public mutating func toggle(_ task: TaskItem) {
        let tick = TaskBox.tick
        let old = task.isTicked ? blocks[task.block].html.index(task.end, offsetBy: tick.count) : task.end
        blocks[task.block].html.replaceSubrange(task.end..<old, with: task.isTicked ? "" : tick)
        blocks[task.block].html.makeContiguousUTF8()
    }
}
