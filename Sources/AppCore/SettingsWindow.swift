import AppKit

/// Something the user can turn on or off. Nearly all are on at first, so what is stored says that they are off. For the
/// others it says that they are on. Either way nothing is stored until the user chooses.
@MainActor final class Preference {
    let title: String
    /// One line below the checkbox, for what the title does not say.
    let note: String?
    private let key: String
    let isOnAtFirst: Bool
    /// For what is on screen and has to follow at once.
    private let onChange: () -> Void

    init(_ title: String, note: String? = nil, offKey: String, onChange: @escaping () -> Void = {}) {
        (self.title, self.note, self.key, self.isOnAtFirst, self.onChange) = (title, note, offKey, true, onChange)
    }

    init(_ title: String, note: String? = nil, onKey: String, onChange: @escaping () -> Void = {}) {
        (self.title, self.note, self.key, self.isOnAtFirst, self.onChange) = (title, note, onKey, false, onChange)
    }

    var isOn: Bool {
        get { SourceTextView.defaults.bool(forKey: key) != isOnAtFirst }
        set {
            SourceTextView.defaults.set(newValue != isOnAtFirst, forKey: key)
            onChange()
        }
    }

    static let completion = Preference("Complete lists and pairs while typing", offKey: "typesWithoutCompletion")
    static let formatBar = Preference("Show formatting bar on selection", offKey: "hidesFormatBar", onChange: { eachEditor { $0.hideBar() } })
    static let insertMenu = Preference("Show insert menu after typing /", offKey: "hidesInsertMenu", onChange: { eachEditor { $0.closeInsertMenu() } })
    static let tableButtons = Preference("Show + buttons at tables", offKey: "hidesTableButtons", onChange: { eachEditor { $0.tableButtonsOverlay.hide() } })
    static let doubleClick = Preference("Double-click the preview to edit that place", offKey: "ignoresDoubleClick")
    static let linkTargets = Preference("Suggest headings and files while typing a link", offKey: "hidesLinkTargets", onChange: { eachEditor { $0.closeInsertMenu() } })
    static let emojiNames = Preference("Suggest emoji names after typing :", offKey: "hidesEmojiNames", onChange: { eachEditor { $0.closeInsertMenu() } })
    static let listIndent = Preference("Line up wrapped list items", offKey: "leavesWrappedListItems", onChange: { EditorView.applyListIndent() })
    static let lineNumbers = Preference("Show line numbers", onKey: "showsLineNumbers", onChange: {
        EditorView.applyLineNumbers()
        SettingsWindow.shared?.showStates() // the View menu changes it too
    })
    static let resume: Preference = Preference("Reopen files where you left off", offKey: "opensFilesAtTheTop") {
        if !Preference.resume.isOn { ResumePosition.forgetAll() }
    }
    static let tableBar = Preference("Show table bar", offKey: "hidesTableBar", onChange: { eachEditor { $0.tableBarOverlay.settingChanged() } })
    static let markdownPaste = Preference("Paste web pages and tables as Markdown", offKey: "pastesWithoutMarkdown")

    static let vimKeys: Preference = Preference("Vim keys", onKey: "usesVimKeys") {
        eachEditor { $0.applyVimKeys() }
        if !Preference.vimKeys.isOn { VimEngine.discard() }
    }

    private static func eachEditor(_ change: (SourceTextView) -> Void) {
        for window in NSApplication.shared.windows { (window.windowController as? DocumentWindowController).map { change($0.editor.textView) } }
    }

    /// What the Settings window shows, in order.
    static let groups: [(title: String, preferences: [Preference])] = [
        ("Editing", [completion, formatBar, insertMenu, linkTargets, emojiNames, tableBar, tableButtons, markdownPaste, listIndent, lineNumbers, vimKeys]),
        ("Preview", [doubleClick]),
        ("Files", [resume]),
    ]
}

/// The appearance, the layout that documents open in, where images go, a checkbox for every preference, and a button that opens the guide. Made when it is first opened.
/// The appearance, how the preview and the source look, where images go, a checkbox for every preference, and a button that opens the guide. Made when it is first opened.
final class SettingsWindow: NSWindow {
    private(set) static var shared: SettingsWindow?

    static func show() {
        let window = shared ?? SettingsWindow()
        shared = window
        window.makeKeyAndOrderFront(nil)
    }

    let help = NSButton()
    let appearanceMenu = NSPopUpButton()
    let layoutMenu = NSPopUpButton()
    private(set) var look: PreviewLookSetting!
    let sourceFont = SourceFontSetting()
    private(set) var imageFolder: ImageFolderSetting!
    private(set) var defaultApp: DefaultAppSetting!
    private(set) var checkboxes: [(button: NSButton, preference: Preference)] = []

    init() {
        super.init(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        title = "Settings"
        isReleasedWhenClosed = false
        isRestorable = false
        tabbingMode = .disallowed

        let grid = NSGridView(numberOfColumns: 2, rows: 0)
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        appearanceMenu.addItems(withTitles: Appearance.allCases.map(\.title))
        appearanceMenu.selectItem(at: Appearance.allCases.firstIndex(of: Appearance.current)!)
        appearanceMenu.target = self
        appearanceMenu.action = #selector(changeAppearance)
        appearanceMenu.setAccessibilityLabel("Appearance")
        grid.addRow(with: [NSTextField(labelWithString: "Appearance"), appearanceMenu])
        layoutMenu.addItems(withTitles: OpeningLayout.allCases.map(\.title))
        layoutMenu.selectItem(at: OpeningLayout.allCases.firstIndex(of: OpeningLayout.current)!)
        layoutMenu.target = self
        layoutMenu.action = #selector(changeOpeningLayout)
        layoutMenu.setAccessibilityLabel("Layout that documents open in")
        grid.addRow(with: [NSTextField(labelWithString: "Open documents in"), layoutMenu])
        look = PreviewLookSetting { [unowned self, unowned grid] in
            grid.cell(for: look.note)?.row?.isHidden = look.note.stringValue.isEmpty
            fitContent()
        }
        grid.addRow(with: [NSTextField(labelWithString: "Preview theme"), look.themeMenu])
        grid.addRow(with: [NSTextField(labelWithString: PreviewLookSetting.fileTitle), look.fileMenu])
        Self.style(look.note)
        let noteRow = grid.addRow(with: [NSGridCell.emptyContentView, look.note])
        noteRow.topPadding = -4
        noteRow.isHidden = look.note.stringValue.isEmpty
        grid.addRow(with: [NSTextField(labelWithString: "Source font"), sourceFont.menu])
        for group in Preference.groups {
            for (j, preference) in group.preferences.enumerated() {
                let button = NSButton(checkboxWithTitle: preference.title, target: self, action: #selector(toggle))
                button.state = preference.isOn ? .on : .off
                checkboxes.append((button, preference))
                let row = grid.addRow(with: [j == 0 ? NSTextField(labelWithString: group.title) : NSGridCell.emptyContentView, button])
                if j == 0 { row.topPadding = 12 }
                guard let text = preference.note else { continue }
                let note = NSTextField(wrappingLabelWithString: text)
                Self.style(note)
                let noteRow = grid.addRow(with: [NSGridCell.emptyContentView, note])
                noteRow.topPadding = -4
                noteRow.cell(at: 1).customPlacementConstraints = [note.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 20)]
                button.setAccessibilityHelp(text)
            }
        }
        imageFolder = ImageFolderSetting { [unowned self, unowned grid] in
            for i in 1...2 { grid.row(at: grid.numberOfRows - i).isHidden = !imageFolder.isCustom }
            fitContent()
        }
        defaultApp = DefaultAppSetting { [unowned self] in fitContent() }
        let filesRow = grid.addRow(with: [NSTextField(labelWithString: "Markdown files"), defaultApp.view])
        filesRow.topPadding = 12
        filesRow.cell(at: 1).xPlacement = .fill
        grid.addRow(with: [NSTextField(labelWithString: "Added images"), imageFolder.menu]).topPadding = 12
        grid.addRow(with: [NSGridCell.emptyContentView, imageFolder.field])
        Self.style(imageFolder.note)
        grid.addRow(with: [NSGridCell.emptyContentView, imageFolder.note]).topPadding = -4
        for i in 1...2 { grid.row(at: grid.numberOfRows - i).isHidden = !imageFolder.isCustom }
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline

        let content = NSView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(grid)
        help.bezelStyle = .helpButton
        help.title = ""
        help.action = #selector(AppDelegate.openSettingsGuide) // without a target it goes to the delegate
        help.toolTip = "Read what each setting does"
        help.setAccessibilityLabel("Help")
        help.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(help)
        let helpText = NSTextField(labelWithString: Self.helpText)
        Self.style(helpText)
        helpText.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(helpText)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 30),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -30),
            help.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 12),
            help.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            help.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            helpText.trailingAnchor.constraint(equalTo: help.leadingAnchor, constant: -8),
            helpText.centerYAnchor.constraint(equalTo: help.centerYAnchor),
            helpText.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 20),
        ])
        contentView = content
        setContentSize(content.fittingSize)
        center()
    }

    /// The top of the window stays where it is.
    private func fitContent() {
        guard let contentView else { return }
        let top = frame.maxY
        setContentSize(contentView.fittingSize)
        setFrameTopLeftPoint(NSPoint(x: frame.minX, y: top))
    }

    /// Beside the help button, which opens the guide's page about the settings.
    static let helpText = "Browse the guide to learn about each setting"

    static func style(_ note: NSTextField) {
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.isSelectable = false
        note.preferredMaxLayoutWidth = 320
    }

    @objc private func changeAppearance(_ menu: NSPopUpButton) {
        Appearance.current = Appearance.allCases[menu.indexOfSelectedItem]
    }

    @objc private func changeOpeningLayout(_ menu: NSPopUpButton) {
        OpeningLayout.current = OpeningLayout.allCases[menu.indexOfSelectedItem]
    }

    func showStates() { for (button, preference) in checkboxes { button.state = preference.isOn ? .on : .off } }

    @objc private func toggle(_ button: NSButton) {
        checkboxes.first { $0.button === button }?.preference.isOn = button.state == .on
    }

    /// The default app may have changed in Finder since.
    override func becomeKey() {
        super.becomeKey()
        defaultApp.refresh()
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func close() {
        makeFirstResponder(nil) // ends typing in the field
        super.close()
    }
}
