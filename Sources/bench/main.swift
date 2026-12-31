import AppKit

// Usage: bench [core] [app] [scroll] [launch] [--json file] [-usesVimKeys YES] [-sendsKeys YES]
// The last two are read as settings of the app, for this run only. With Vim keys the typing rows type in insert mode and
// there are rows for commands. The keys are then real events, which cost a little by themselves; `-sendsKeys` does the
// same without Vim, to compare with.
// Exits with 1 if anything exceeds its budget. Run it through scripts/bench.sh, which builds for release.
setvbuf(stdout, nil, _IOLBF, 0)
var arguments = Array(CommandLine.arguments.dropFirst())
var json: String?
if let i = arguments.firstIndex(of: "--json"), i + 1 < arguments.count {
    json = arguments[i + 1]
    arguments.removeSubrange(i...i + 1)
}
while let i = arguments.firstIndex(where: { $0.hasPrefix("-") }) { arguments.removeSubrange(i..<min(i + 2, arguments.count)) }
let usesVimKeys = UserDefaults.standard.bool(forKey: "usesVimKeys"), sendsKeys = usesVimKeys || UserDefaults.standard.bool(forKey: "sendsKeys")
let groups = arguments.isEmpty ? ["core", "app", "scroll", "launch"] : arguments
#if DEBUG
print("Warning: this is a debug build. Its numbers mean nothing; use scripts/bench.sh.")
#endif

// STING_LINE_NUMBERS=1 measures with line numbers shown, whose setting is off at first. The budgets stay the same.
let lineNumbers = ProcessInfo.processInfo.environment["STING_LINE_NUMBERS"] == "1" ? ["showsLineNumbers"] : []
UserDefaults.standard.register(defaults: Dictionary(uniqueKeysWithValues: lineNumbers.map { ($0, true) }))
if !lineNumbers.isEmpty { print("With line numbers.") }

Task { @MainActor in
    let report = Report()
    Report.header()
    do {
        if groups.contains("core") { runCoreBenchmarks(report) }
        if groups.contains("app") { try await runAppBenchmarks(report) }
        if groups.contains("scroll") { try await runScrollBenchmarks(report) }
        if groups.contains("launch") { try runLaunchBenchmarks(report) }
        if let json { try report.writeJSON(to: json) }
    } catch {
        print("Benchmark failed: \(error)")
        exit(2)
    }
    print(report.failed ? "\nOver budget." : "\nWithin budget.")
    exit(report.failed ? 1 : 0)
}
NSApplication.shared.run()
