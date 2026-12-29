import Foundation

/// What the `sting` command asks of the app. It is an extra parameter in the Apple event with which macOS opens files in an
/// app, and which it also delivers to an app that it has to start first. An event of another kind would be neater, but
/// Launch Services drops those without a word. The parameter is needed because the standard one for a line is a single
/// one for all files.
public struct OpenRequest: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public var path: String
        /// Counted from 1.
        public var line: Int?
        public var column: Int?
        public init(path: String, line: Int? = nil, column: Int? = nil) {
            self.path = path
            self.line = line
            self.column = column
        }
    }

    public var files: [File]
    /// The bytes of a new document.
    public var text: Data?
    /// Where a waiting tool listens; see `WaitPipe`.
    public var pipe: String?

    public init(files: [File] = [], text: Data? = nil, pipe: String? = nil) {
        self.files = files
        self.text = text
        self.pipe = pipe
    }

    private static let keyword = AEKeyword(0x5374_6E67) // "Stng"

    /// The files are also where they belong in such an event, because macOS then lets the app read them, even in folders
    /// that it asks the user about. Without any there has to be another, or the app would ignore the event.
    public var eventPaths: [String] {
        var seen: Set<String> = []
        return files.isEmpty ? ["/dev/null"] : files.map(\.path).filter { seen.insert($0).inserted }
    }

    public func event() throws -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenDocuments), targetDescriptor: nil,
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        let list = NSAppleEventDescriptor.list()
        for path in eventPaths { list.insert(NSAppleEventDescriptor(fileURL: URL(filePath: path)), at: 0) } // 0 is the end
        event.setParam(list, forKeyword: keyDirectObject)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = NSAppleEventDescriptor(descriptorType: DescType(typeData), data: try encoder.encode(self)) else { throw CocoaError(.coderInvalidValue) }
        event.setParam(data, forKeyword: Self.keyword)
        return event
    }

    /// Nil for the events that everything else sends.
    public init?(_ event: UnsafePointer<AppleEvent>) {
        var parameter = AEDesc()
        guard AEGetParamDesc(event, Self.keyword, DescType(typeData), &parameter) == noErr else { return nil }
        let data = NSAppleEventDescriptor(aeDescNoCopy: &parameter).data // which also disposes of it
        guard let request = try? PropertyListDecoder().decode(Self.self, from: data) else { return nil }
        self = request
    }
}
