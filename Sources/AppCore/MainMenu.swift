import AppKit
import SourceEditing

@MainActor enum MainMenu {
    static func make(recents: any NSMenuDelegate, updater: Updater? = nil) -> NSMenu {
        let name = "Sting"
        let main = NSMenu()

        let updates = updater == nil ? [] : [
            item("Check for Updates…", #selector(Updater.checkForUpdates(_:))),
            item("Check for Updates Automatically", #selector(Updater.toggleAutomaticChecks(_:))),
        ]
        for update in updates { update.target = updater }
        add(to: main, name, [item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))] + updates + [
            .separator(),
            item("Settings…", #selector(AppDelegate.showSettings(_:)), ","),
            item("Install Command Line Tool…", #selector(AppDelegate.installCommandLineTool(_:))),
            .separator(),
            item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
        ])

        let openRecent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        openRecent.submenu = NSMenu(title: "Open Recent")
        openRecent.submenu?.delegate = recents
        add(to: main, "File", [
            item("New", #selector(NSDocumentController.newDocument(_:)), "n"),
            item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"),
            item("Quick Open…", #selector(AppDelegate.quickOpen(_:)), "O"),
            openRecent,
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Save…", #selector(NSDocument.save(_:)), "s"),
            item("Duplicate", #selector(NSDocument.duplicate(_:)), "S"),
            item("Rename…", #selector(NSDocument.rename(_:))),
            item("Move To…", #selector(NSDocument.move(_:))),
            item("Revert to Saved", #selector(NSDocument.revertToSaved(_:))),
            .separator(),
            item("Convert to UTF-8", #selector(MarkdownDocument.convertToUTF8(_:))),
            item("Export as PDF…", #selector(NSDocument.saveToPDF(_:))),
            item("Export as HTML…", #selector(MarkdownDocument.exportAsHTML(_:))),
            .separator(),
            item("Page Setup…", #selector(NSDocument.runPageLayout(_:)), "P"),
            item("Print…", #selector(NSDocument.printDocument(_:)), "p"),
        ])

        func find(_ title: String, _ action: NSTextFinder.Action, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = item(title, #selector(NSTextView.performFindPanelAction(_:)), key, modifiers)
            i.tag = action.rawValue
            return i
        }
        let findMenu = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        findMenu.submenu = NSMenu(title: "Find")
        findMenu.submenu?.items = [
            find("Find…", .showFindInterface, "f"),
            find("Find and Replace…", .showReplaceInterface, "f", [.command, .option]),
            find("Find Next", .nextMatch, "g"),
            find("Find Previous", .previousMatch, "G"),
            find("Use Selection for Find", .setSearchString, "e"),
        ]
        add(to: main, "Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "Z"),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Copy as Rich Text", #selector(DocumentWindowController.copyAsRichText(_:)), "c", [.command, .control]),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Paste as Plain Text", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Move Line Up", #selector(SourceTextView.moveLineUp(_:)), "\u{F700}", [.command, .control]), // the arrow keys
            item("Move Line Down", #selector(SourceTextView.moveLineDown(_:)), "\u{F701}", [.command, .control]),
            .separator(),
            findMenu,
            item("Go to Line…", #selector(DocumentWindowController.goToLine(_:)), "l"),
            item("Find in Folder…", #selector(DocumentWindowController.findInFolder(_:)), "F"),
            item("Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:))),
        ])

        func format(_ title: String, _ format: Format, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = item(title, #selector(SourceTextView.applyFormat(_:)), key, modifiers)
            i.tag = format.rawValue
            return i
        }
        let callouts = NSMenuItem(title: "Callout", action: nil, keyEquivalent: "")
        callouts.submenu = NSMenu(title: "Callout")
        for callout in Format.callouts { callouts.submenu?.addItem(format(callout.mark.capitalized, callout.format, "")) }
        let table = NSMenuItem(title: "Table", action: nil, keyEquivalent: "")
        table.submenu = NSMenu(title: "Table")
        table.submenu?.items = TableCommand.menuItems()
        add(to: main, "Format", [
            format("Bold", .bold, "b"),
            format("Italic", .italic, "i"),
            format("Inline Code", .code, "c", [.command, .option]),
            format("Strikethrough", .strikethrough, "x", [.command, .option]),
            format("Link", .link, "k"),
            .separator(),
            format("Heading 1", .heading1, "1", [.command, .option]),
            format("Heading 2", .heading2, "2", [.command, .option]),
            format("Heading 3", .heading3, "3", [.command, .option]),
            format("Heading 4", .heading4, ""),
            format("Heading 5", .heading5, ""),
            format("Heading 6", .heading6, ""),
            format("Body", .body, "0", [.command, .option]),
            .separator(),
            format("Bulleted List", .bulleted, "4", [.command, .option]),
            format("Numbered List", .numbered, "5", [.command, .option]),
            format("Task List", .task, "6", [.command, .option]),
            format("Quote", .quote, "'"),
            callouts,
            format("Code Block", .codeBlock, "c", [.command, .option, .shift]),
            table,
        ]).delegate = LinkShortcut.shared

        // So that Command-+ works without Shift.
        let plus = item("Make Text Bigger", #selector(DocumentWindowController.makeTextBigger(_:)), "=")
        plus.isHidden = true
        plus.allowsKeyEquivalentWhenHidden = true
        add(to: main, "View", DocumentWindowController.Layout.allCases.map { layout in
            let i = item(layout.title, #selector(DocumentWindowController.changeLayout(_:)), "\(layout.rawValue + 1)")
            i.tag = layout.rawValue
            return i
        } + [
            .separator(),
            item("Table of Contents", #selector(DocumentWindowController.toggleOutline(_:)), "s", [.command, .control]),
            item("Line Numbers", #selector(DocumentWindowController.toggleLineNumbers(_:))),
            item("Files", #selector(DocumentWindowController.showFiles(_:)), "E"),
            item("Sync Scrolling", #selector(DocumentWindowController.toggleSyncScrolling(_:))),
            item("Load Remote Images", #selector(DocumentWindowController.toggleRemoteImages(_:))),
            item("Word Count", #selector(DocumentWindowController.toggleWordCount(_:))),
            .separator(),
            item("Next Change", #selector(DocumentWindowController.showNextChange(_:)), "\u{F701}", [.command, .option]), // the arrow keys
            item("Previous Change", #selector(DocumentWindowController.showPreviousChange(_:)), "\u{F700}", [.command, .option]),
            .separator(),
            item("Actual Size", #selector(DocumentWindowController.makeTextActualSize(_:)), "0"),
            item("Make Text Bigger", #selector(DocumentWindowController.makeTextBigger(_:)), "+"),
            plus,
            item("Make Text Smaller", #selector(DocumentWindowController.makeTextSmaller(_:)), "-"),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])

        NSApp.windowsMenu = add(to: main, "Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        // Not `showHelp`: NSApp handles that itself, and looks for a help book.
        NSApp.helpMenu = add(to: main, "Help", [item("\(name) Help", #selector(AppDelegate.openUserGuide(_:)), "?")])
        return main
    }

    @discardableResult private static func add(to main: NSMenu, _ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        menu.items = items
        top.submenu = menu
        main.addItem(top)
        return menu
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = modifiers
        return i
    }
}
