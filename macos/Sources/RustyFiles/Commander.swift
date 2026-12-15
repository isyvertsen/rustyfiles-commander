import AppKit

@MainActor
enum Commander {
    static let key = "commanderMode"
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            NSApp.mainMenu = MainMenu.make()
            NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": key])
        }
    }

    // The start page is not a file list and cannot receive the pane shortcuts.
    static func startFolder(_ url: URL) -> URL {
        enabled && url == BrowserTab.homeURL ? FileManager.default.homeDirectoryForCurrentUser : url
    }

    private typealias W = BrowserWindowController
    static let buttons: [(Selector, String)] = [
        (#selector(W.toggleQuickLook(_:)), String(localized: "View")),
        (#selector(W.editFile(_:)), String(localized: "Edit")),
        (#selector(W.copyToOtherPane(_:)), String(localized: "Copy")),
        (#selector(W.moveToOtherPane(_:)), String(localized: "Move")),
        (#selector(W.newFolder(_:)), String(localized: "New folder")),
        (#selector(W.moveToTrash(_:)), String(localized: "Delete")),
    ]

    // Apply the profile before its own custom shortcuts. The regular profile stays intact.
    static func apply(to menu: NSMenu) {
        for item in Shortcuts.allItems(menu) {
            guard let action = item.action else { continue }
            if let i = buttons.firstIndex(where: { $0.0 == action }) {
                item.keyEquivalent = String(UnicodeScalar(NSF3FunctionKey + i)!)
                item.keyEquivalentModifierMask = []
            } else if action == #selector(W.rename(_:)) {
                item.keyEquivalent = String(UnicodeScalar(NSF6FunctionKey)!)
                item.keyEquivalentModifierMask = .shift
            } else if action == #selector(W.showListStyle(_:)) || action == #selector(W.showDetails(_:)) {
                let brief = action == #selector(W.showListStyle(_:))
                item.keyEquivalent = String(UnicodeScalar(brief ? NSF1FunctionKey : NSF2FunctionKey)!)
                item.keyEquivalentModifierMask = .control
            } else if action == #selector(W.refresh(_:)) {
                item.keyEquivalent = "r"
                item.keyEquivalentModifierMask = .control
            } else if action == #selector(W.switchPane(_:)) {
                // Tab belongs to the lists only, so text fields retain normal focus traversal.
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
            }
        }
    }
}

@MainActor
final class CommanderBar: NSView {
    private var buttons: [NSButton] = []

    func configure(for owner: BrowserWindowController) {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = []
        guard Commander.enabled, let menu = NSApp.mainMenu else { return }
        let items = Shortcuts.allItems(menu)
        for (action, label) in Commander.buttons {
            guard let item = items.first(where: { $0.action == action }) else { continue }
            let hint = CommandPalette.shortcut(item)
            let button = NSButton(title: hint.isEmpty ? label : "\(hint)  \(label)", target: owner, action: action)
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.lineBreakMode = .byTruncatingTail
            button.toolTip = item.title
            button.refusesFirstResponder = true
            addSubview(button)
            buttons.append(button)
        }
        needsLayout = true
    }

    func update(for owner: BrowserWindowController) {
        for button in buttons {
            button.isEnabled = owner.commanderCanPerform(button.action)
        }
    }

    override func layout() {
        super.layout()
        guard !buttons.isEmpty else { return }
        let width = bounds.width / CGFloat(buttons.count)
        for (i, button) in buttons.enumerated() {
            button.frame = NSRect(x: CGFloat(i) * width + 2, y: 3, width: width - 4, height: 24).integral
        }
    }
}

final class CommanderOutline: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        (p.isCommander ? p.accent : NSColor.controlAccentColor).setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
        path.lineWidth = 2
        path.stroke()
    }
}

// Compare the visible level of each pane, leaving the contents of matching directories alone.
struct PaneDifferences: Sendable {
    var rows = IndexSet()
    private var onlyHere = 0
    private var newer = 0
    private var different = 0

    var summary: String {
        if rows.isEmpty { return String(localized: "No differences selected") }
        return String(format: String(localized: "Only here %lld · Newer %lld · Size or type %lld"), onlyHere, newer, different)
    }

    static func compare(_ left: Folder, _ right: Folder) -> (PaneDifferences, PaneDifferences) {
        var a = PaneDifferences(), b = PaneDifferences()
        var remaining = [String: (Int, FileItem)]()
        for row in 0..<left.count() {
            if let item = left.item(row: row) { remaining[item.name] = (Int(row), item) }
        }
        for row in 0..<right.count() {
            guard let item = right.item(row: row) else { continue }
            let j = Int(row)
            guard let (i, other) = remaining.removeValue(forKey: item.name) else {
                b.rows.insert(j)
                b.onlyHere += 1
                continue
            }
            if item.isDir == other.isDir && item.link == other.link {
                if item.isDir { continue }
                // As on Windows, allow two seconds for FAT timestamp precision. Select the
                // newer copy only, so copying the selection doesn't also pick older files.
                if item.modifiedMs > 0 && other.modifiedMs > 0 && abs(item.modifiedMs - other.modifiedMs) > 2000 {
                    if other.modifiedMs > item.modifiedMs {
                        a.rows.insert(i)
                        a.newer += 1
                    } else {
                        b.rows.insert(j)
                        b.newer += 1
                    }
                    continue
                }
                if item.size == other.size { continue }
            }
            a.rows.insert(i)
            b.rows.insert(j)
            a.different += 1
            b.different += 1
        }
        a.onlyHere = remaining.count
        a.rows.formUnion(IndexSet(remaining.values.map { $0.0 }))
        return (a, b)
    }
}

extension Editors {
    // The bundled CLI forwards --diff to an already running Code instance too.
    nonisolated static func diffProcess(_ files: [URL]) throws -> Process {
        guard let app = visualStudioCode() else { throw CocoaError(.fileNoSuchFile) }
        let process = Process()
        process.executableURL = app.appendingPathComponent("Contents/Resources/app/bin/code", isDirectory: false)
        process.arguments = ["--diff"] + files.map(\.path)
        process.standardInput = FileHandle.nullDevice
        return process
    }
}

extension BrowserWindowController {
    var canCompareFolders: Bool {
        isDualPane && [leftList, rightList].allSatisfy {
            $0.folder != nil && $0.url?.isFileURL == true && $0.archiveIsNil && $0.foldedRows.isEmpty
        }
    }

    @objc func comparePaneFolders(_ sender: Any?) {
        guard canCompareFolders, let left = leftList.folder, let right = rightList.folder else { return }
        let a = leftList.comparisonRevision, b = rightList.comparisonRevision
        Task { [weak self] in
            let (lhs, rhs) = await Task.detached(priority: .userInitiated) {
                PaneDifferences.compare(left, right)
            }.value
            guard let self, self.canCompareFolders, self.leftList.folder === left, self.rightList.folder === right,
                  self.leftList.comparisonRevision == a, self.rightList.comparisonRevision == b else { return }
            self.leftList.selectDifferences(lhs)
            self.rightList.selectDifferences(rhs)
        }
    }

    func comparisonFiles(acrossPanes: Bool) -> [URL]? {
        if acrossPanes && !isDualPane { return nil }
        var files: [URL] = []
        for pane in acrossPanes ? [leftList, rightList] : [list] {
            let rows = pane.selectedRows
            guard pane.archiveIsNil, let folder = pane.folder, rows.count == (acrossPanes ? 1 : 2) else { return nil }
            for row in rows {
                guard folder.item(row: UInt32(row))?.isDir == false, let path = folder.childPath(row: UInt32(row)) else { return nil }
                files.append(URL(fileURLWithPath: path, isDirectory: false))
            }
        }
        return files[0] == files[1] ? nil : files
    }

    @objc func compareSelectedFiles(_ sender: Any?) { compareFiles(acrossPanes: false) }
    @objc func comparePaneFiles(_ sender: Any?) { compareFiles(acrossPanes: true) }

    func addComparisons(to menu: MenuBuilder, urls: [URL], index: Int) {
        guard urls.indices.contains(index) else { return }
        // Capture the files at right-click time. The other pane may still have the keyboard.
        if urls.count > 2 {
            let base = urls[index]
            let title = String(format: String(localized: "Compare “%@” in VS Code With"), base.lastPathComponent)
            let names = Dictionary(grouping: urls, by: \.lastPathComponent)
            menu.sub(title, "arrow-left-right") { sub in
                for other in urls where other != base {
                    let name = other.lastPathComponent
                    let label = names[name]?.count == 1 ? name : other.path
                    sub.add(label) { [weak self] in self?.openDiff([base, other]) }
                }
            }
            return
        }
        let across = urls.count == 1
        guard let files = across ? comparisonFiles(acrossPanes: true) : urls, files[0] != files[1] else { return }
        let action = across ? #selector(comparePaneFiles(_:)) : #selector(compareSelectedFiles(_:))
        guard let bar = NSApp.mainMenu, let command = Shortcuts.allItems(bar).first(where: { $0.action == action }) else { return }
        menu.add(command.title, "arrow-left-right", key: command.keyEquivalent, mods: command.keyEquivalentModifierMask) { [weak self] in
            self?.openDiff(files)
        }
    }

    private func compareFiles(acrossPanes: Bool) {
        guard let files = comparisonFiles(acrossPanes: acrossPanes) else { return }
        openDiff(files)
    }

    private func openDiff(_ files: [URL]) {
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    let process = try Editors.diffProcess(files)
                    try process.run()
                    process.waitUntilExit()
                    if process.terminationStatus != 0 { throw CocoaError(.executableLoad) }
                }.value
            } catch {
                self?.showError(String(localized: "Could not open the comparison in VS Code.") + "\n" + error.localizedDescription)
            }
        }
    }
}
