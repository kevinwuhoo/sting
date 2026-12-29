import Foundation
import JavaScriptCore
import Testing
@testable import AppCore
@testable import PreviewCore

/// Parses every script of the app without running it, so that a typo names its file and line.
@Suite struct ScriptSyntaxTests {
    private static let folder = URL(filePath: #filePath).appending(path: "../../../Sources/PreviewCore/Resources/Web").standardized
    /// These run as the body of an async function, so they may use `return` and `await` outside of any other.
    private static let bodies: Set = ["drawings.js", "print.js"]

    /// Nil if there is none, or else the message and the line.
    private func syntaxError(in source: String) -> String? {
        let context = JSContext()!
        let script = JSStringCreateWithCFString(source as CFString)
        defer { JSStringRelease(script) }
        var error: JSValueRef?
        if JSCheckScriptSyntax(context.jsGlobalContextRef, script, nil, 1, &error) { return nil }
        let value = JSValue(jsValueRef: error, in: context)
        return "line \(value?.forProperty("line").toInt32() ?? 0): \(value?.toString() ?? "unknown error")"
    }

    @Test func everyFileParses() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "js" }
        #expect(files.count >= 10)
        for file in files {
            let name = file.lastPathComponent, source = try String(contentsOf: file, encoding: .utf8)
            let error = syntaxError(in: Self.bodies.contains(name) ? "(async () => {" + source + "})" : source)
            #expect(error == nil, "\(name), \(error ?? "")")
        }
    }

    /// With the values in place of their names, and the smaller scripts inside the larger ones.
    @Test func wholeScriptsParse() {
        for (name, script) in [("PreviewPage", PreviewPage.script), ("CodeColors", CodeColors.script)] {
            let error = syntaxError(in: script), isFilled = !script.contains("__")
            #expect(error == nil && isFilled, "\(name), \(error ?? "a name has no value")")
        }
    }

    @Test func findsMistakes() {
        #expect(syntaxError(in: "const a = 1;\nfunction f( { return a; }")?.hasPrefix("line 2: SyntaxError") == true)
    }
}
