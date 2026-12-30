import AppKit

/// Puts a symbolic link to the `sting` command, which is inside the app, where the user's shell finds it. A link goes on
/// working when the app is updated.
struct ToolInstaller {
    enum Outcome: Equatable {
        case installed(URL), alreadyInstalled(URL)
        /// Another program has the name.
        case taken(URL)
        /// No folder can be written to, so the user has to run this.
        case needsCommand(String)
    }

    var tool = Bundle.main.bundleURL.appending(path: "Contents/Helpers/sting")
    /// Best first. Folders that belong to other tools, such as `~/.cargo/bin`, are left alone.
    var folders = ["/usr/local/bin", "/opt/homebrew/bin", NSHomeDirectory() + "/.local/bin", NSHomeDirectory() + "/bin"]

    /// `path` has the folders in which the shell looks for commands, in order.
    func install(path: [String]) throws -> Outcome {
        let manager = FileManager.default
        for folder in path {
            let link = Self.link(in: folder)
            guard (try? manager.attributesOfItem(atPath: link.path(percentEncoded: false))) != nil else { continue } // does not follow links
            if link.resolvingSymlinksInPath() == tool.resolvingSymlinksInPath() { return .alreadyInstalled(link) }
            // A copy of Sting that was moved or deleted may have left its link behind.
            let target = try? manager.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false))
            guard let target, target.hasSuffix(".app/Contents/Helpers/sting") else { return .taken(link) }
            guard manager.isWritableFile(atPath: folder) else { return .needsCommand(command(folder)) }
            try manager.removeItem(at: link)
            return try install(in: folder)
        }
        guard let folder = folders.first(where: { path.contains($0) && manager.isWritableFile(atPath: $0) }) else {
            return .needsCommand(command("/usr/local/bin")) // every Mac's shells look there, even when it does not exist
        }
        return try install(in: folder)
    }

    private func install(in folder: String) throws -> Outcome {
        let link = Self.link(in: folder)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tool)
        return .installed(link)
    }

    private static func link(in folder: String) -> URL { URL(filePath: folder, directoryHint: .isDirectory).appending(path: "sting") }

    private func command(_ folder: String) -> String {
        func quoted(_ path: String) -> String { "'" + path.replacing("'", with: #"'\''"#) + "'" }
        return "sudo mkdir -p \(quoted(folder)) && sudo ln -sf \(quoted(tool.path(percentEncoded: false))) \(quoted(folder + "/sting"))"
    }

    // MARK: The shell's folders

    /// The shell that the system has on record for the user, as Terminal starts it. Not `SHELL`: whatever started the app
    /// chose its environment, and this names a program to run.
    static var loginShell: String {
        guard let user = getpwuid(getuid()), let shell = user.pointee.pw_shell, shell.pointee != 0 else { return "/bin/zsh" }
        return String(cString: shell)
    }

    /// Asks the user's own shell, because an app that was not started from it has another PATH. This runs the user's
    /// startup files, as opening a terminal window does.
    @concurrent static func shellPath(_ shell: String = loginShell) async -> [String] {
        let output = FileManager.default.temporaryDirectory.appending(path: "sting-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        let process = Process()
        process.executableURL = URL(filePath: shell)
        // To a file, because startup files may print something themselves.
        process.arguments = ["-ilc", "/usr/bin/printenv PATH > '\(output.path(percentEncoded: false))'"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let end = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in end.signal() }
        if (try? process.run()) != nil, !waitFor(end) { kill(process.processIdentifier, SIGKILL) } // interactive shells ignore less
        let path = (try? String(contentsOf: output, encoding: .utf8))?.trimmingCharacters(in: .newlines) ?? ""
        // The usual folders, if the shell did not answer.
        return (path.isEmpty ? "/usr/local/bin:/usr/bin:/bin" : path).split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    }

    private static func waitFor(_ end: DispatchSemaphore) -> Bool { end.wait(timeout: .now() + 5) == .success }

    // MARK: Telling the user

    @MainActor static func run() async {
        let installer = ToolInstaller(), alert = NSAlert()
        // Opened from the disk image, or in Downloads, where macOS runs a hidden copy.
        let isReadOnly = (try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
        if !FileManager.default.isExecutableFile(atPath: installer.tool.path(percentEncoded: false)) {
            alert.messageText = "This copy of Sting doesn’t contain the command line tool."
        } else if isReadOnly {
            alert.messageText = "Move Sting to your Applications folder first."
            alert.informativeText = "Then open it from there and install the command line tool."
        } else {
            do {
                let outcome = try installer.install(path: await shellPath())
                (alert.messageText, alert.informativeText) = message(for: outcome)
                if case .needsCommand(let command) = outcome {
                    alert.addButton(withTitle: "Copy Command")
                    alert.addButton(withTitle: "Cancel")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    return
                }
            } catch {
                alert.messageText = "The command line tool couldn’t be installed."
                alert.informativeText = error.localizedDescription
            }
        }
        alert.runModal()
    }

    static func message(for outcome: Outcome) -> (title: String, text: String) {
        func path(_ url: URL) -> String { (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath }
        return switch outcome {
        case .installed(let link):
            ("The command line tool is installed.", "Type “sting notes.md” in a terminal to open a file, or “sting --help” for more.\n\nIt’s a link at \(path(link)). To uninstall it, delete that link.")
        case .alreadyInstalled(let link):
            ("The command line tool is already installed.", "It’s a link at \(path(link)). To uninstall it, delete that link.")
        case .taken(let other):
            ("There is another command named “sting”.", "It’s at \(path(other)), and Sting left it alone. Nothing was installed.")
        case .needsCommand(let command):
            ("Run a command to install the command line tool.", "Sting can’t write to any of the folders where your shell looks for commands. Paste this into a terminal, which will ask for your password:\n\n\(command)")
        }
    }
}
