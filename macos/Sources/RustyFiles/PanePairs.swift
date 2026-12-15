import AppKit

/// Two folders that open side by side with one shortcut: Home beside Downloads, a project
/// beside its backup. Any number of them, in the sidebar, Go › Pane Pairs and Settings › Keyboard shortcuts.
struct PanePair: Codable, Equatable {
    var id = UUID().uuidString
    var name: String
    /// As typed: "~" is the home folder.
    var left: String
    var right: String
    /// ⌥⌘1…⌥⌘9 until the user gives it another shortcut. Kept, so that removing one pair does
    /// not move the keys of the others.
    var digit: Int?

    /// What Shortcuts files its keys under. Every pair's menu item has the same action.
    var shortcutID: String { PanePairs.prefix + id }
    var folders: String { "\(left)  |  \(right)" }

    static func url(_ path: String) -> URL? {
        let full = (path.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        return full.hasPrefix("/") ? URL(fileURLWithPath: full, isDirectory: true).standardizedFileURL : nil
    }
}

@MainActor
enum PanePairs {
    nonisolated static let prefix = "panePair:"
    private static let key = "panePairs"

    static var all: [PanePair] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([PanePair].self, from: $0) } ?? [] }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: key) }
            NSApp.mainMenu = MainMenu.make()
            NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": key])
        }
    }

    static func add(name: String, left: String, right: String) {
        let pairs = all
        let digit = (1...9).first { n in !pairs.contains { $0.digit == n } }
        all = pairs + [PanePair(name: name, left: left, right: right, digit: digit)]
    }

    static func remove(_ id: String) {
        all.removeAll { $0.id == id }
        if Shortcuts.overrides[prefix + id] != nil { Shortcuts.reset(prefix + id) }
    }

    /// Each pair's keys as they are shown, by shortcutID. One whose keys were cleared has none.
    static func labels() -> [String: String] {
        guard !all.isEmpty else { return [:] }
        return Dictionary(Shortcuts.commands().compactMap { c in
            c.selector.hasPrefix(prefix) ? c.combo.map { (c.selector, $0.label) } : nil
        }, uniquingKeysWith: { a, _ in a })
    }

    static func changeShortcut(_ pair: PanePair) { Shortcuts.change(pair.shortcutID, title: pair.name) }

    static func menu() -> NSMenu {
        let m = NSMenu(title: String(localized: "Pane Pairs"))
        for pair in all {
            let item = NSMenuItem(title: pair.name, action: #selector(BrowserWindowController.openPanePair(_:)), keyEquivalent: pair.digit.map(String.init) ?? "")
            item.keyEquivalentModifierMask = [.command, .option]
            item.representedObject = pair.shortcutID
            item.toolTip = pair.folders
            m.addItem(item)
        }
        if m.numberOfItems > 0 { m.addItem(.separator()) }
        m.addItem(NSMenuItem(title: String(localized: "New Pane Pair…"), action: #selector(BrowserWindowController.newPanePair(_:)), keyEquivalent: ""))
        return m
    }

    /// Asks for the name and the folders of a new pair (filled in with `left` and `right`), or
    /// of the pair `id`.
    static func edit(_ id: String? = nil, left: String = "~", right: String = "~/Downloads") {
        let current = all.first { $0.id == id }
        let alert = NSAlert()
        alert.messageText = current == nil ? String(localized: "New pane pair") : String(localized: "Edit pane pair")
        alert.informativeText = String(localized: "The two folders open side by side. ~ is your home folder.")
        func field(_ value: String, _ width: CGFloat) -> NSTextField {
            let f = NSTextField(string: value)
            f.widthAnchor.constraint(equalToConstant: width).isActive = true
            return f
        }
        func choose(_ target: NSTextField) -> NSButton {
            ClosureButton(title: String(localized: "Choose…"), action: {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.directoryURL = PanePair.url(target.stringValue)
                if panel.runModal() == .OK, let u = panel.url { target.stringValue = (u.path as NSString).abbreviatingWithTildeInPath }
            })
        }
        let name = field(current?.name ?? "", 250)
        name.placeholderString = String(localized: "Name")
        let a = field(current?.left ?? left, 250), b = field(current?.right ?? right, 250)
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Name")), name, NSGridCell.emptyContentView],
            [NSTextField(labelWithString: String(localized: "Left pane")), a, choose(a)],
            [NSTextField(labelWithString: String(localized: "Right pane")), b, choose(b)],
        ])
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        grid.frame.size = grid.fittingSize
        alert.accessoryView = grid
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = name
        while alert.runModal() == .alertFirstButtonReturn {
            let l = a.stringValue.trimmingCharacters(in: .whitespaces), r = b.stringValue.trimmingCharacters(in: .whitespaces)
            guard let lu = PanePair.url(l), let ru = PanePair.url(r) else {
                NSSound.beep()
                alert.informativeText = String(localized: "Give both folders as a full path, or one that begins with ~.")
                continue
            }
            var n = name.stringValue.trimmingCharacters(in: .whitespaces)
            if n.isEmpty { n = "\(lu.lastPathComponent) | \(ru.lastPathComponent)" }
            guard let current else { return add(name: n, left: l, right: r) }
            all = all.map { pair in
                guard pair.id == current.id else { return pair }
                var pair = pair
                (pair.name, pair.left, pair.right) = (n, l, r)
                return pair
            }
            return
        }
    }

    static func settingsRow() -> SettingsRow {
        let pairs = all, keys = labels()
        return .table(
            title: String(localized: "Pane Pairs"),
            detail: String(localized: "Two folders that open side by side with one shortcut. Add as many as you like."),
            icon: "columns-2",
            entries: pairs.map { ("\($0.name)   \(keys[$0.shortcutID] ?? String(localized: "None"))", $0.folders, nil) },
            empty: String(localized: "No pane pairs yet"),
            rowActions: [
                (String(localized: "Edit…"), { edit(pairs[$0].id) }),
                (String(localized: "Shortcut…"), { changeShortcut(pairs[$0]) }),
                (String(localized: "Remove"), { remove(pairs[$0].id) }),
            ],
            buttons: [(String(localized: "Add…"), { edit() })])
    }
}
