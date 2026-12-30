import Foundation

/// What the `sting` command was asked to do.
public enum ToolArguments: Equatable, Sendable {
    case help, version
    /// `readsInput` is for text on standard input.
    case open([Place], readsInput: Bool, waits: Bool)

    /// A file as it was typed, with the line and column counted from 1.
    public struct Place: Equatable, Sendable {
        public var path: String
        public var line: Int?
        public var column: Int?
        public init(_ path: String, line: Int? = nil, column: Int? = nil) {
            self.path = path
            self.line = line
            self.column = column
        }
    }

    public struct Failure: Error, Equatable {
        public var message: String
    }

    public static let usage = "usage: sting [--wait] [+line] file[:line[:column]] ..."
    public static let helpText = """
        \(usage)
               command | sting [--wait]

        Opens files in Sting. A file that does not exist yet is made when you save it.

          -w, --wait     return only when the files are closed again
          +42            open the next file at line 42, like file:42
          -              open the text on standard input as a new document
          -h, --help     show this help
              --version  show the version
        """

    /// `hasInput` tells whether something is piped in. A file whose own name ends in `:42` wins over the line, which is
    /// what `exists` is for.
    public init(_ arguments: [String], hasInput: Bool, exists: (String) -> Bool) throws(Failure) {
        var places: [Place] = [], readsInput = false, waits = false, takesOptions = true, line: (text: String, number: Int)?
        for argument in arguments {
            if takesOptions, argument.hasPrefix("-") || argument.hasPrefix("+") {
                switch argument {
                case "--": takesOptions = false; continue
                case "-": readsInput = true; continue
                case "-w", "--wait": waits = true; continue
                case "-h", "--help": self = .help; return
                case "--version": self = .version; return
                default:
                    if argument.hasPrefix("-") { throw Failure(message: "unknown option \(argument)") }
                    if let number = Self.number(argument.dropFirst()) {
                        if let line { throw Failure(message: "\(line.text) needs a file after it") }
                        line = (argument, number)
                        continue
                    }
                }
            }
            guard !argument.isEmpty else { throw Failure(message: "a file name is empty") }
            var place = exists(argument) ? Place(argument) : Self.place(argument)
            if place.line == nil { place.line = line?.number }
            line = nil
            places.append(place)
        }
        if let line { throw Failure(message: "\(line.text) needs a file after it") }
        if places.isEmpty, hasInput { readsInput = true }
        guard readsInput || !places.isEmpty else { throw Failure(message: "no file given") }
        self = .open(places, readsInput: readsInput, waits: waits)
    }

    /// Takes `:line` or `:line:column` off the end.
    private static func place(_ argument: String) -> Place {
        guard let (rest, last) = split(argument) else { return Place(argument) }
        guard let (path, line) = split(rest) else { return Place(rest, line: last) }
        return Place(path, line: line, column: last)
    }

    private static func split(_ argument: String) -> (String, Int)? {
        guard let colon = argument.lastIndex(of: ":"), colon > argument.startIndex, let number = number(argument[argument.index(after: colon)...]) else { return nil }
        return (String(argument[..<colon]), number)
    }

    private static func number(_ digits: Substring) -> Int? {
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(digits) ?? .max
    }
}
