import AppKit
import ToolRequest

// The `sting` command. It passes the request on to the app that it is part of, and with --wait stays until the app says
// that the documents are closed.

func fail(_ message: String, status: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("sting: \(message)\n".utf8))
    exit(status)
}

/// The app around this program, found through the symbolic link that started it.
func findApp() -> Bundle {
    let app = Bundle.main.executableURL?.resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard let app, app.pathExtension == "app", let bundle = Bundle(url: app) else { fail("this program only works inside Sting.app") }
    return bundle
}

/// Whether text is piped or redirected in. A program that runs this one often passes on something else, such as /dev/null.
func hasInput() -> Bool {
    var info = stat()
    return fstat(STDIN_FILENO, &info) == 0 && [S_IFIFO, S_IFREG, S_IFSOCK].contains(info.st_mode & S_IFMT)
}

func realPath(_ path: String) -> String? {
    guard let real = realpath(path, nil) else { return nil }
    defer { free(real) }
    return String(cString: real)
}

func file(_ place: ToolArguments.Place) -> OpenRequest.File {
    var isFolder: ObjCBool = false
    if FileManager.default.fileExists(atPath: place.path, isDirectory: &isFolder), isFolder.boolValue {
        fail("\(place.path) is a folder, and this command opens files only")
    }
    if let path = realPath(place.path) { return OpenRequest.File(path: path, line: place.line, column: place.column) }
    // A new file, so only its folder exists.
    let path = place.path as NSString, folder = path.deletingLastPathComponent
    guard errno == ENOENT, !place.path.hasSuffix("/"), let folder = realPath(folder.isEmpty ? "." : folder) else {
        fail("\(place.path) cannot be opened or made: \(String(cString: strerror(errno)))")
    }
    return OpenRequest.File(path: (folder as NSString).appendingPathComponent(path.lastPathComponent), line: place.line, column: place.column)
}

let arguments: ToolArguments
do {
    arguments = try ToolArguments(Array(CommandLine.arguments.dropFirst()), hasInput: hasInput()) { FileManager.default.fileExists(atPath: $0) }
} catch {
    fail("\(error.message)\n\(ToolArguments.usage)", status: 2)
}

switch arguments {
case .help:
    print(ToolArguments.helpText)
case .version:
    print("Sting \(findApp().object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
case .open(let places, let readsInput, let waits):
    let app = findApp()
    var request = OpenRequest(files: places.map(file))
    if readsInput {
        do { request.text = try FileHandle.standardInput.readToEnd() ?? Data() } catch { fail("the input could not be read") }
    }
    var pipe: WaitPipe?
    if waits {
        do { pipe = try WaitPipe() } catch { fail("there is no way to wait: \(error.localizedDescription)") }
    }
    request.pipe = pipe?.path

    let configuration = NSWorkspace.OpenConfiguration()
    do { configuration.appleEvent = try request.event() } catch { fail("the request could not be made") }
    // Another copy that is running would get the request instead.
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleIdentifier ?? "").map { $0.bundleURL?.resolvingSymlinksInPath() }
    configuration.createsNewApplicationInstance = !running.isEmpty && !running.contains(app.bundleURL.resolvingSymlinksInPath())
    let isSent = DispatchSemaphore(value: 0)
    NSWorkspace.shared.openApplication(at: app.bundleURL, configuration: configuration) { [pipe] _, error in
        if let error {
            pipe?.remove()
            fail("Sting could not be opened: \(error.localizedDescription)")
        }
        isSent.signal()
    }
    isSent.wait()
    if let pipe, !pipe.wait() { fail("Sting could not open every file, or it stopped before they were closed") }
}
