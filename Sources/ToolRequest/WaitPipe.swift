import Foundation

/// What the app writes into the pipe of a waiting tool.
public enum WaitSignal {
    /// The app has the request, so from now on the end of the pipe means that it is gone.
    public static let started = UInt8(ascii: "s")
    /// Every document is closed.
    public static let done = UInt8(ascii: "d")
}

/// The end of `sting --wait`: a pipe whose name nobody can guess, in a folder that only this user can enter. It needs no
/// clean-up in the app, because the system closes the app's end when that quits or crashes.
public struct WaitPipe: Sendable {
    public let path: String
    private let reader: Int32
    /// Keeps the pipe from ending before the app has opened it.
    private let placeholder: Int32

    public init() throws {
        func check(_ result: Int32) throws -> Int32 {
            if result < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return result
        }
        var folder = Array(FileManager.default.temporaryDirectory.appending(path: "sting-wait-XXXXXXXXXXXX").path(percentEncoded: false).utf8CString)
        _ = try check(mkdtemp(&folder) == nil ? -1 : 0)
        path = folder.withUnsafeBufferPointer { String(cString: $0.baseAddress!) } + "/pipe"
        _ = try check(mkfifo(path, 0o600))
        reader = try check(open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)) // otherwise this waits for the other end
        placeholder = try check(open(path, O_WRONLY | O_CLOEXEC))
        _ = try check(fcntl(reader, F_SETFL, 0))
    }

    public func remove() {
        unlink(path)
        rmdir((path as NSString).deletingLastPathComponent)
    }

    /// Blocks until every document is closed. False if the app stopped before that, or could not open one. Call it once.
    public func wait() -> Bool {
        defer { close(reader) }
        let hasStarted = next() == WaitSignal.started
        close(placeholder)
        remove() // both ends are open, so nothing is left behind however this ends
        return hasStarted && next() == WaitSignal.done
    }

    private func next() -> UInt8? {
        var byte: UInt8 = 0
        while true {
            let count = read(reader, &byte, 1)
            if count == 1 { return byte }
            if count == 0 || errno != EINTR { return nil }
        }
    }
}
