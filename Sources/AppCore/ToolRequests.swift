import AppKit
import ToolRequest

/// Opens what the `sting` command asks for.
@MainActor enum ToolRequests {
    static var present: (any Error) -> Void = { NSApp.presentError($0) } // replaced by the tests

    // MARK: Noticing a request

    /// AppKit's own way of opening the files in an event.
    private static var openFiles: (handler: AEEventHandlerUPP, context: UnsafeMutableRawPointer?)?
    /// The files that AppKit has yet to open for each request, and the request itself until it opens the first.
    private static var expected: [(files: Set<String>, request: OpenRequest?)] = []
    private static var isOpening = false

    /// Looks at each event that opens files, and then leaves it to AppKit, which first has to bring back the windows of
    /// the last session when this event started the app. By the time it opens the files, the event is gone.
    static func listen() {
        var handler: AEEventHandlerUPP?, context: UnsafeMutableRawPointer?
        guard AEGetEventHandler(AEEventClass(kCoreEventClass), AEEventID(kAEOpenDocuments), &handler, &context, false) == noErr, let handler else { return }
        openFiles = (handler, context)
        AEInstallEventHandler(AEEventClass(kCoreEventClass), AEEventID(kAEOpenDocuments), { event, reply, _ in
            MainActor.assumeIsolated {
                if let event { ToolRequests.note(event) }
                guard let next = ToolRequests.openFiles else { return OSErr(errAEEventNotHandled) }
                return next.handler(event, reply, next.context)
            }
        }, nil, false)
    }

    private static func note(_ event: UnsafePointer<AppleEvent>) {
        if let request = OpenRequest(event) { expected.append((Set(request.eventPaths), request)) }
    }

    /// Whether AppKit opens this file because of a request. The first time, all of the request is taken care of.
    static func take(_ file: URL) -> Bool {
        guard !expected.isEmpty, !isOpening else { return false }
        let path = file.path(percentEncoded: false)
        guard let i = expected.firstIndex(where: { $0.files.contains(path) }) else { return false }
        if let request = expected[i].request { Task { await open(request) } }
        expected[i].request = nil
        expected[i].files.remove(path)
        if expected[i].files.isEmpty { expected.remove(at: i) }
        return true
    }

    // MARK: Opening

    static func open(_ request: OpenRequest) async {
        let tool = request.pipe.flatMap(WaitingTool.init)
        do {
            // One after another, so that the tabs are in the order of the files.
            for file in request.files {
                let document = try await document(at: URL(filePath: file.path).resolvingSymlinksInPath())
                tool?.wait(for: document)
                document.show(line: file.line, column: file.column)
            }
            if let text = request.text {
                let document = try newDocument()
                try document.read(from: text, ofType: MarkdownDocument.typeName)
                tool?.wait(for: document)
                document.show(line: nil, column: nil)
                document.updateChangeCount(.changeDone) // it exists nowhere else, so closing it has to ask
            }
            tool?.oneIsClosed() // the request itself, which it waited for until now
        } catch {
            tool?.giveUp() // before the message, which waits for the user
            present(error)
        }
    }

    private static func document(at url: URL) async throws -> MarkdownDocument {
        let controller = NSDocumentController.shared
        if let document = controller.document(for: url) as? MarkdownDocument { return document }
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            return try await withCheckedThrowingContinuation { opened in
                isOpening = true // not one of AppKit's own calls
                defer { isOpening = false }
                controller.openDocument(withContentsOf: url, display: false) { document, _, error in
                    if let document = document as? MarkdownDocument { opened.resume(returning: document) } else { opened.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                }
            }
        }
        let document = try newDocument()
        document.beNew(at: url)
        return document
    }

    private static func newDocument() throws -> MarkdownDocument {
        let controller = NSDocumentController.shared
        guard let document = try controller.makeUntitledDocument(ofType: MarkdownDocument.typeName) as? MarkdownDocument else { throw CocoaError(.featureUnsupported) }
        controller.addDocument(document)
        return document
    }
}

/// A `sting --wait` that waits for documents to close. It reads from a pipe that this end keeps open, so it also notices
/// when the app crashes.
@MainActor final class WaitingTool {
    private var pipe: Int32
    /// Starts with the request itself, so that a document closed early does not end the wait for the others.
    private var openCount = 1

    /// Nil if the tool is gone. Anything else at that path is left alone, because any program could name one.
    init?(path: String) {
        pipe = open(path, O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_NOCTTY | O_CLOEXEC)
        guard pipe >= 0 else { return nil }
        var info = stat()
        guard fstat(pipe, &info) == 0, info.st_mode & S_IFMT == S_IFIFO, info.st_uid == getuid(),
              fcntl(pipe, F_SETNOSIGPIPE, 1) == 0 else { // the user may stop the tool, which must not stop the app
            close(pipe)
            return nil
        }
        send(WaitSignal.started)
    }

    isolated deinit { giveUp() }

    func wait(for document: MarkdownDocument) {
        openCount += 1
        document.waitingTools.append(self)
    }

    func oneIsClosed() {
        openCount -= 1
        guard openCount == 0 else { return }
        send(WaitSignal.done)
        giveUp()
    }

    /// Without the last signal, the tool reports a failure.
    func giveUp() {
        guard pipe >= 0 else { return }
        close(pipe)
        pipe = -1
    }

    private func send(_ signal: UInt8) {
        guard pipe >= 0 else { return }
        _ = withUnsafeBytes(of: signal) { write(pipe, $0.baseAddress, 1) }
    }
}
