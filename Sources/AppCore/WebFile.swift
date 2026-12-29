/// The scripts and style sheets in `Resources/Web`, which run in the preview and in the app's hidden web views.
///
/// SwiftPM compiles them into the app as `PackageResources`, so launch reads no files for them. Keep the text of each in
/// a `static let`, which makes it once, when it is first needed.
enum WebFile {
    /// `values` replace the names in a file that are written `__LIKE_THIS__`. Those are names in JavaScript too, so an
    /// editor can check the file as it is. Two underscores in a row must not stand for anything else there.
    ///
    /// Goes through the bytes, because launch waits for this and searching a `String` takes ten times as long.
    static func text(_ file: [UInt8], _ values: [String: String] = [:]) -> String {
        file.withUnsafeBufferPointer { file in
            let end = file.last == UInt8(ascii: "\n") ? file.count - 1 : file.count // without the last line break
            func piece(_ range: Range<Int>) -> String { String(decoding: UnsafeBufferPointer(rebasing: file[range]), as: UTF8.self) }
            var text = "", start = 0, isName = false, i = 0
            while i + 1 < end {
                guard file[i] == UInt8(ascii: "_"), file[i + 1] == UInt8(ascii: "_") else { i += 1; continue }
                let found = piece(start..<i)
                if isName {
                    guard let value = values[found] else { preconditionFailure("No value for __\(found)__") }
                    text += value
                } else {
                    text += found
                }
                isName.toggle()
                i += 2
                start = i
            }
            precondition(!isName, "A name is not closed with __")
            return text + piece(start..<end)
        }
    }
}
