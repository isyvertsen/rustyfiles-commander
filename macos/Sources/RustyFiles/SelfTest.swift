import AppKit
import Quartz

/// Development aid (RF_SELFTEST): the file operation engine and its undo, run for real in a
/// scratch folder, each step checked; prints PASS or FAIL lines and quits.
@MainActor
enum SelfTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ what: String) {
        print((ok ? "PASS " : "FAIL ") + what)
        if !ok { failures += 1 }
    }

    private static func finish(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    private static func commander(_ root: URL, folder: URL) {
        let defaults = UserDefaults.standard
        let saved = [Commander.key, "shortcuts", "commanderShortcuts", "theme"].map { ($0, defaults.object(forKey: $0)) }
        Commander.enabled = false
        let home = BrowserTab.fresh(BrowserTab.homeURL)
        check(home.isHome && home.right?.url == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL,
              "Home starts beside the home folder even without Commander shortcuts")
        let original = Shortcuts.commands().map { $0.combo }
        let material = AppSettings.material, accent = AppSettings.accent
        let previousTheme = AppSettings.theme
        AppSettings.theme = .commander
        let classic = Palette.of(NSView())
        check(!Commander.enabled && classic.isCommander && !classic.dark && AppSettings.material == .solid,
            "the Commander theme is opaque and independent of the shortcut profile")
        check(Palette.contrastRatio(classic.accentText, over: classic.accent) >= 7 &&
              Palette.contrastRatio(classic.textSecondary, over: classic.divider) >= 4.5,
              "both pane paths have readable text")
        check(Palette.contrastRatio(classic.fileName(selected: true), over: classic.selection) >= 4.5,
              "marked names contrast with the row highlight")
        Commander.enabled = true
        Shortcuts.overrides = [:]
        let commands = Shortcuts.commands()
        typealias W = BrowserWindowController
        func binding(_ action: Selector) -> String? {
            commands.first { $0.selector == NSStringFromSelector(action) }?.combo?.label
        }
        check(Commander.buttons.map { binding($0.0) } == ["F3", "F4", "F5", "F6", "F7", "F8"], "F3 through F8")
        check(binding(#selector(W.rename(_:))) == "⇧F6" && binding(#selector(W.refresh(_:))) == "⌃R", "rename and refresh")
        let order: [Selector] = [#selector(W.showListStyle(_:)), #selector(W.showDetails(_:)), #selector(W.commanderName(_:)),
            #selector(W.commanderExtension(_:)), #selector(W.commanderDate(_:)), #selector(W.commanderSize(_:)), #selector(W.commanderUnsorted(_:))]
        check(order.map(binding) == (1...7).map { "⌃F\($0)" }, "Ctrl+F1 through Ctrl+F7 change the view and order")
        check(binding(#selector(W.refreshActivePane(_:))) == "F2" && binding(#selector(W.directoryHotlist(_:))) == "⌃D", "refresh and directory hotlist")
        check(binding(#selector(W.compareSelectedFiles(_:))) == "⌃⌘F3" && binding(#selector(W.comparePaneFiles(_:))) == "⌃⇧⌘F3"
            && binding(#selector(W.comparePaneFolders(_:))) == "⇧F2", "file and folder comparison shortcuts")
        let wc = W(url: folder)
        // The self-test can run in the background without a key window. Route menu events
        // to the scratch window only, independently of the foreground application.
        let actions = order + [#selector(W.copyToOtherPane(_:)), #selector(W.moveToOtherPane(_:))]
        for item in Shortcuts.allItems(NSApp.mainMenu!) {
            if let action = item.action, actions.contains(action) { item.target = wc }
        }
        wc.showWindow(nil)
        Task { @MainActor in
            check(wc.isDualPane && wc.list === wc.leftList, "a new window starts with two panes and the left one active")
            for _ in 0..<100 {
                if wc.leftList.folder != nil && wc.rightList.folder != nil { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            check(wc.leftList.folder != nil && wc.rightList.folder != nil && wc.leftList.url == folder.standardizedFileURL &&
                  wc.rightList.url == wc.leftList.url && wc.list === wc.leftList, "both panes load the starting folder independently")
            @MainActor func press(_ key: String, _ code: UInt16) {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: wc.window!.windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
                wc.window?.sendEvent(event)
            }
            @MainActor func checkBorder(_ active: FileListController, _ inactive: FileListController, _ label: String) {
                check(active.card.isActivePane && !inactive.card.isActivePane, "the active border follows \(label) immediately")
                let accent = Palette.of(active.card).accent.withAlphaComponent(0.7).cgColor
                check(active.card.layer?.borderColor == accent && inactive.card.layer?.borderColor != accent, "only the active pane has the accent colour after \(label)")
            }
            wc.window?.contentView?.layoutSubtreeIfNeeded()
            wc.window?.displayIfNeeded()
            // Run the list's own empty-space click handling, even without a key window.
            @MainActor func clickList(_ list: FileListController) {
                let table = list.table
                let point = table.convert(NSPoint(x: 70, y: table.rect(ofRow: table.numberOfRows - 1).maxY + 10), to: nil)
                @MainActor func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: wc.window!.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                }
                NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
                table.mouseDown(with: mouse(.leftMouseDown))
            }
            clickList(wc.rightList)
            check(wc.window?.firstResponder === wc.rightList.table && wc.list === wc.rightList, "clicking the right list puts the keyboard there")
            checkBorder(wc.rightList, wc.leftList, "clicking the right list")
            clickList(wc.leftList)
            check(wc.window?.firstResponder === wc.leftList.table && wc.list === wc.leftList, "clicking the left list puts the keyboard there")
            checkBorder(wc.leftList, wc.rightList, "clicking the left list")
            wc.leftList.selectNoItems()
            press(" ", 49)
            check(wc.leftList.selectedRows == [0], "Space marks the first item")
            let table = wc.leftList.table
            let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NameCellView
            check(cell?.textField?.textColor == classic.danger, "the marked file name turns red")
            let tile = TileView(frame: .zero)
            tile.isSelected = true
            check(tile.label.textColor == classic.danger, "tiles use the same marked name colour")
            tile.isSelected = false
            check(tile.label.textColor == classic.text, "unmarking a tile restores the normal text colour")
            press("\u{F727}", 114)
            check(wc.leftList.selectedRows == [0, 1], "Insert marks the next item without dropping the first")
            press(" ", 49)
            check(wc.leftList.selectedRows == [0], "Space toggles the last mark")
            press("\t", 48)
            check(wc.list === wc.rightList, "Tab goes to the right pane")
            checkBorder(wc.rightList, wc.leftList, "Tab to the right")
            press("\t", 48)
            check(wc.list === wc.leftList && wc.leftList.selectedRows == [0], "Tab returns with marks intact")
            checkBorder(wc.leftList, wc.rightList, "Tab to the left")
            let dest = root.appendingPathComponent("b")
            wc.switchPane(nil)
            wc.navigate(to: dest)
            @MainActor func waitFor(_ condition: () -> Bool) async -> Bool {
                for _ in 0..<100 {
                    if condition() { return true }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                return false
            }
            @MainActor func sendFunction(_ number: Int, code: UInt16, mods: NSEvent.ModifierFlags = []) -> Bool {
                let key = String(UnicodeScalar(NSF1FunctionKey + number - 1)!)
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods.union(.function), timestamp: 0,
                    windowNumber: wc.window!.windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
                return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
            }
            if await waitFor({ wc.rightList.url == dest.standardizedFileURL && wc.rightList.folder != nil }) {
                wc.switchPane(nil)
                let copy = wc.list.selectedNames.first
                check(sendFunction(5, code: 96), "the menu accepts F5")
                check(await waitFor { wc.rightList.folder?.rowOf(name: copy ?? "") != nil }, "F5 copies to the opposite folder")
                wc.list.invertSelection()
                let move = wc.list.selectedNames.first
                check(sendFunction(6, code: 97), "the menu accepts F6")
                check(await waitFor {
                    guard let move, let left = wc.leftList.folder, let right = wc.rightList.folder else { return false }
                    return left.rowOf(name: move) == nil && right.rowOf(name: move) != nil
                }, "F6 moves to the opposite folder")
            } else { check(false, "load the destination pane") }
            do { try await testComparison(wc, root: root) }
            catch { check(false, "comparison: \(error)") }
            wc.rightList.focus()
            let pane = wc.rightList
            let marked: Set<String> = ["second.txt", "size.txt"]
            check(Set(pane.selectedNames) == marked, "two files marked before sorting")
            check(sendFunction(4, code: 118, mods: .control) && pane.sortKey == .type && wc.leftList.sortKey == .name, "Ctrl+F4 sorts only the active pane by extension")
            check(sendFunction(5, code: 96, mods: .control) && pane.sortKey == .modified && !pane.ascending, "Ctrl+F5 shows newest first")
            check(sendFunction(6, code: 97, mods: .control) && pane.sortKey == .size && !pane.ascending, "Ctrl+F6 shows largest first")
            check(sendFunction(7, code: 98, mods: .control) && pane.sortKey == .unsorted, "Ctrl+F7 restores directory order")
            if let folder = pane.folder {
                let ids = folder.itemsAt(rows: Array(0..<folder.count()))
                check(ids == ids.sorted(), "unsorted rows follow the original directory listing")
            }
            check(sendFunction(3, code: 99, mods: .control) && pane.sortKey == .name && pane.ascending, "Ctrl+F3 orders by name")
            check(sendFunction(3, code: 99, mods: .control) && !pane.ascending, "repeating the sort reverses it")
            check(Set(pane.selectedNames) == marked, "the same files stay marked after sorting \(pane.selectedNames)")
            do {
                try testPreview(root)
                try await testDocuments(root)
            } catch { check(false, "preview fixture: \(error)") }
            await testPanePairs(wc, root)
            await testSession(wc, root)
            wc.toggleDualPane(nil)
            wc.refresh(nil)
            check(!wc.isDualPane, "a refresh honours a manually closed pane")
            wc.restore(wc.sessionWindow)
            check(!wc.isDualPane, "a restored tab keeps a manually closed pane closed")
            wc.newTab(nil)
            check(wc.isDualPane && wc.list === wc.leftList, "a fresh tab starts with two panes")
            AppSettings.theme = previousTheme
            check(AppSettings.material == material && AppSettings.accent == accent && Commander.enabled,
                  "switching back restores the previous appearance and keeps the shortcuts")
            wc.close()
            Commander.enabled = false
            check(Shortcuts.commands().map { $0.combo } == original, "the previous shortcuts survive the profile")
            for (key, value) in saved { defaults.set(value, forKey: key) }
            finish(root)
        }
    }

    /// What the app saves when it closes opens again as it was.
    private static func testSession(_ wc: BrowserWindowController, _ root: URL) async {
        let preview = UserDefaults.standard.object(forKey: "previewShown")
        let left = root.appendingPathComponent("left"), right = root.appendingPathComponent("right")
        wc.leftList.focus()
        wc.navigate(to: root)
        wc.navigate(to: left)
        wc.rightList.focus()
        wc.navigate(to: root)
        wc.navigate(to: right)
        wc.leftList.previewShown = false
        wc.rightList.previewShown = true
        guard let data = try? JSONEncoder().encode([wc.sessionWindow]), let saved = try? JSONDecoder().decode([Sessions.Window].self, from: data)
        else { return check(false, "a session is saved") }
        let again = BrowserWindowController(url: root)
        again.restore(saved[0])
        @MainActor func path(_ l: FileListController) -> String? { l.url?.path }
        for _ in 0..<100 {
            if again.leftList.folder != nil, again.rightList.folder != nil, path(again.leftList) == left.standardizedFileURL.path { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        check(again.isDualPane && path(again.leftList) == left.standardizedFileURL.path && path(again.rightList) == right.standardizedFileURL.path, "both panes open where they were")
        check(again.list === again.rightList, "the same pane is active")
        check(!again.leftList.previewShown && again.rightList.previewShown, "each pane's preview is as it was")
        again.goBack(nil)
        for _ in 0..<100 {
            if path(again.rightList) == root.standardizedFileURL.path { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        check(path(again.rightList) == root.standardizedFileURL.path, "Back still goes where the pane had been")
        let old = Data(#"[{"tabs":["/"],"active":0}]"#.utf8)
        check((try? JSONDecoder().decode([Sessions.Window].self, from: old))?.first?.details == nil, "a session of an earlier version still opens")
        again.restore(.init(tabs: ["/nowhere/at/all", left.path], active: 1))
        check(!again.isDualPane && again.tabAddresses == [left.standardizedFileURL.path] && again.activeTab == 0, "a folder that is gone is left out")
        again.close()
        wc.leftList.previewShown = false
        wc.rightList.previewShown = false
        UserDefaults.standard.set(preview, forKey: "previewShown")
    }

    private static func testPanePairs(_ wc: BrowserWindowController, _ root: URL) async {
        let saved = UserDefaults.standard.object(forKey: "panePairs"), keys = Shortcuts.overrides
        PanePairs.all = []
        let a = root.appendingPathComponent("left"), b = root.appendingPathComponent("right")
        PanePairs.add(name: "One", left: "~", right: a.path)
        PanePairs.add(name: "Two", left: b.path, right: a.path)
        PanePairs.add(name: "Three", left: a.path, right: b.path)
        let pairs = PanePairs.all
        func label(_ p: PanePair) -> String? { Shortcuts.commands().first { $0.selector == p.shortcutID }?.combo?.label }
        check(pairs.map(label) == ["⌥⌘1", "⌥⌘2", "⌥⌘3"], "each pane pair gets keys of its own")
        check(Shortcuts.commands().filter { $0.combo?.label.hasPrefix("⌥⌘") == true && (1...9).contains(Int($0.combo!.key) ?? 0) }.count == 3, "no other command has those keys")
        Shortcuts.overrides[pairs[1].shortcutID] = Shortcuts.Combo(key: "j", mods: NSEvent.ModifierFlags([.control, .command]).rawValue)
        check(pairs.map(label) == ["⌥⌘1", "⌃⌘J", "⌥⌘3"], "changing one pair's keys leaves the others")
        @MainActor func press(_ key: String, _ mods: NSEvent.ModifierFlags) -> Bool {
            for item in Shortcuts.allItems(NSApp.mainMenu!) where item.action == #selector(BrowserWindowController.openPanePair(_:)) { item.target = wc }
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: wc.window!.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!
            return NSApp.mainMenu!.performKeyEquivalent(with: event)
        }
        @MainActor func shows(_ l: URL, _ r: URL) async -> Bool {
            for _ in 0..<100 {
                if wc.isDualPane, wc.list === wc.leftList, wc.leftList.url?.path == l.standardizedFileURL.path, wc.rightList.url?.path == r.standardizedFileURL.path { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        wc.toggleDualPane(nil)
        check(press("1", [.command, .option]), "the menu accepts a pair's keys")
        check(await shows(home, a), "a pair splits a single pane: home left, the other folder right")
        check(press("j", [.control, .command]), "the menu accepts changed keys")
        check(await shows(b, a), "another pair replaces both folders")
        let second = wc.activeTab
        wc.openSettings(nil)
        check(!wc.isDualPane, "Settings still opens in one pane")
        let settings = wc.activeTab
        _ = press("3", [.command, .option])
        check(await shows(a, b), "a pair opens from Settings in a split tab")
        let third = wc.activeTab, count = wc.tabAddresses.count
        check(third != second, "the same folders in reverse order are a different pair")
        PanePairs.remove(pairs[0].id)
        check(PanePairs.all.map(label) == ["⌃⌘J", "⌥⌘3"], "removing a pair keeps the keys of the rest")
        PanePairs.add(name: "Four", left: "~", right: "~")
        check(PanePairs.all.last.flatMap(label) == "⌥⌘1", "a new pair takes the free keys")
        check(PanePair.url("Downloads") == nil && PanePair.url("~")?.path == home.standardizedFileURL.path, "folders are full paths or begin with ~")
        // the sidebar
        @MainActor func lists(_ v: NSView) -> [SidebarListView] { v.subviews.flatMap { ($0 as? SidebarListView).map { [$0] } ?? lists($0) } }
        if let side = lists(wc.window!.contentView!).first(where: { $0.items.contains { $0.kind == .home } }) {
            let rows = side.items.filter { $0.kind == .panePair }
            check(rows.map(\.title) == ["Two", "Three", "Four"] && rows.map(\.keys) == ["⌃⌘J", "⌥⌘3", "⌥⌘1"], "the sidebar lists the pairs with their keys")
            side.owner?.clicked(rows[0])
            check(await shows(b, a), "a click in the sidebar opens the pair")
            check(wc.activeTab == second && wc.tabAddresses.count == count, "the sidebar returns to the tab already showing the pair")
            check(wc.tabAddresses[third] == a.standardizedFileURL.path && wc.sessionWindow.details?[third].right == b.standardizedFileURL.path,
                  "switching pairs leaves both folders of the previous tab intact")
            wc.openSettings(nil)
            check(wc.activeTab == settings, "the original Settings tab is still available")
            check(press("3", [.command, .option]) && wc.activeTab == third && wc.tabAddresses.count == count,
                  "a pair shortcut from Settings reuses the matching tab")
            check(await shows(a, b), "the matching tab focuses the left pane")
            let before = PanePairs.all
            PanePairs.all = []
            check(!side.items.contains { $0.kind == .panePair || $0.section == .panePairs }, "without pairs the sidebar has no heading for them")
            PanePairs.all = before
        } else { check(false, "the sidebar's list") }
        UserDefaults.standard.set(saved, forKey: "panePairs")
        Shortcuts.overrides = keys
    }

    private static func testPreview(_ root: URL) throws {
        let pdf = root.appendingPathComponent("portrait.pdf")
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 595, height: 842))
        try page.dataWithPDF(inside: page.bounds).write(to: pdf)
        let pane = PreviewPane(frame: NSRect(x: 0, y: 0, width: 660, height: 1180))
        pane.show(pdf)
        pane.layoutSubtreeIfNeeded()
        guard let scroll = pane.subviews.compactMap({ $0 as? NSScrollView }).first,
              let content = scroll.documentView, let box = content.subviews.first,
              let zoom = box.subviews.compactMap({ $0 as? NSScrollView }).first,
              let preview = zoom.documentView as? QLPreviewView else {
            check(false, "Quick Look opens the test PDF")
            return
        }
        let tall = preview.frame.height
        check(tall > 900 && content.frame.height <= 1181, "a large pane fits a portrait PDF above its details (\(tall) pt)")
        pane.setFrameSize(NSSize(width: 660, height: 360))
        pane.layoutSubtreeIfNeeded()
        check(preview.frame.height == 232 && content.frame.height > 360, "a short pane scrolls the details below the preview")
        pane.setFrameSize(NSSize(width: 660, height: 1180))
        pane.layoutSubtreeIfNeeded()
        check(preview.frame.height == tall, "resizing back expands the same PDF again")
        // Quick Look still draws workbooks, magnified as a picture
        let workbook = root.appendingPathComponent("sales.xlsx")
        try Data("x".utf8).write(to: workbook)
        pane.show(workbook)
        pane.layoutSubtreeIfNeeded()
        let buttons = box.subviews.compactMap { $0 as? NSButton }
        guard let plus = buttons.first(where: { $0.title == "+" }),
              let minus = buttons.first(where: { $0.title == "−" }),
              let reset = buttons.first(where: { $0.title == "100%" }) else {
            check(false, "preview zoom buttons")
            return
        }
        let original = zoom.frame
        let sheet = preview.convert(preview.bounds, to: box)
        for _ in 0..<4 { plus.performClick(nil) }
        check(reset.title == "200%" && zoom.frame == original, "200% keeps the preview pane and metadata in place")
        let enlarged = preview.convert(preview.bounds, to: box)
        check(abs(enlarged.width - 2 * sheet.width) < 1 && abs(enlarged.height - 2 * sheet.height) < 1,
              "the Quick Look document grows inside a fixed viewport")
        let clip = zoom.contentView
        let top = clip.isFlipped ? clip.bounds.minY : clip.documentRect.maxY - clip.bounds.maxY
        check(abs(clip.bounds.minX) < 1 && abs(top) < 1, "the first rows of a workbook stay visible at 200%")
        let start = clip.bounds.origin
        clip.scroll(to: NSPoint(x: 40, y: clip.documentRect.midY / 2))
        check(clip.bounds.minX != start.x && clip.bounds.minY != start.y, "the enlarged sheet can scroll in both directions")
        let beforeDrag = clip.bounds.origin
        func dragEvent(_ type: NSEvent.EventType, _ at: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0,
                windowNumber: pane.window?.windowNumber ?? 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        let end = NSPoint(x: 80, y: 120)
        zoom.mouseDown(with: dragEvent(.leftMouseDown, NSPoint(x: 100, y: 100)))
        zoom.mouseDragged(with: dragEvent(.leftMouseDragged, end))
        zoom.mouseUp(with: dragEvent(.leftMouseUp, end))
        check(clip.bounds.minX > beforeDrag.x && clip.bounds.minY != beforeDrag.y, "dragging pans the magnified sheet")
        minus.performClick(nil)
        check(reset.title == "175%", "minus zooms out one step")
        reset.performClick(nil)
        check(zoom.magnification == 1 && !minus.isEnabled && reset.title == "100%", "the percentage resets to fit")
        zoom.magnification = 6
        check(!plus.isEnabled && reset.title == "600%", "zoom stops at 600%")
        pane.show(pdf)
        pane.layoutSubtreeIfNeeded()
        check(zoom.magnification == 1 && reset.title == "100%", "a new document starts at 100%")
        pane.show(root)
        pane.layoutSubtreeIfNeeded()
        check(box.frame.height == 232 && buttons.allSatisfy(\.isHidden), "folders keep a compact area without zoom controls")
        pane.show(nil)
    }

    /// Markdown, HTML and CSV: formatted, safe to select, and zoomed by the size of their text.
    private static func testDocuments(_ root: URL) async throws {
        let saved = UserDefaults.standard.object(forKey: "previewTextScale")
        defer { UserDefaults.standard.set(saved, forKey: "previewTextScale") }
        DocumentPreview.textScale = 1
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try png.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("pic ø.png"))
        try "h1 { color: rgb(1, 2, 3) }".write(to: root.appendingPathComponent("style.css"), atomically: true, encoding: .utf8)
        let words = String(repeating: "Blåbærsyltetøy på brødskiva. ", count: 40)
        let md = root.appendingPathComponent("read me.md"), html = root.appendingPathComponent("page.html"), csv = root.appendingPathComponent("varer.csv")
        try "# Tittel\n\n\(words)\n\n![p](<pic ø.png>)\n\n- [x] ferdig\n\n| a | b |\n|---|---|\n| 1 | 2 |\n".write(to: md, atomically: true, encoding: .utf8)
        try "<link rel=stylesheet href=style.css><h1>Side</h1><p>\(words)</p><img src='pic ø.png'><script>document.title='ran'</script><img id=far onerror=\"document.title='ran'\" src='https://example.invalid/x.png'>".write(to: html, atomically: true, encoding: .utf8)
        try "Vare;Pris\nPapir;12,50\nBlyant;3,00\n".write(to: csv, atomically: true, encoding: .utf8)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let pane = PreviewPane(frame: NSRect(x: 0, y: 0, width: 420, height: 900))
        window.contentView = pane
        @MainActor func all<T: NSView>(_ type: T.Type, _ v: NSView) -> [T] { v.subviews.flatMap { ($0 as? T).map { [$0] } ?? all(type, $0) } }
        @MainActor func open(_ url: URL, _ ready: String) async -> DocumentPreview? {
            pane.show(url)
            pane.layoutSubtreeIfNeeded()
            guard let view = all(DocumentPreview.self, pane).first else { return nil }
            for _ in 0..<100 {
                if (try? await view.web.evaluateJavaScript("document.readyState == 'complete' && !!(\(ready))")) as? Bool == true { return view }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return nil
        }
        @MainActor func number(_ view: DocumentPreview, _ js: String) async -> Double {
            ((try? await view.web.evaluateJavaScript(js)) as? NSNumber)?.doubleValue ?? -1
        }
        guard let view = await open(md, "document.querySelector('h1')?.textContent == 'Tittel'") else { return check(false, "Markdown opens formatted") }
        check(await number(view, "document.querySelectorAll('td, input[type=checkbox]').length") == 3, "Markdown shows tables and tasks")
        check(await number(view, "document.images[0].naturalWidth") == 40, "a picture beside the Markdown file shows")
        let buttons = all(NSButton.self, pane)
        guard let plus = buttons.first(where: { $0.title == "+" }), let reset = buttons.first(where: { $0.title == "100%" }) else { return check(false, "zoom buttons") }
        let before = await number(view, "document.documentElement.scrollHeight * \(view.web.pageZoom)")
        while DocumentPreview.textScale < 2 { plus.performClick(nil) }
        try await Task.sleep(for: .milliseconds(200))
        check(reset.title == "200%" && view.web.pageZoom == 2, "plus makes the text larger")
        check(await number(view, "document.documentElement.scrollWidth - document.documentElement.clientWidth") <= 0, "larger text wraps to the pane")
        check(await number(view, "document.documentElement.scrollHeight * 2") > before * 1.5, "wrapped text takes more lines")

        guard await open(html, "document.querySelector('h1')?.textContent == 'Side'") != nil else { return check(false, "HTML opens") }
        check(view.web.pageZoom == 2 && reset.title == "200%", "the next document keeps the text size")
        check(await number(view, "getComputedStyle(document.querySelector('h1')).color == 'rgb(1, 2, 3)'") == 1, "HTML uses the style sheet beside it")
        check(await number(view, "document.images[0].naturalWidth") == 40, "HTML shows the picture beside it")
        check(await number(view, "document.title == ''") == 1, "a previewed page runs no scripts")

        guard await open(csv, "document.querySelector('td')?.textContent == 'Papir'") != nil else { return check(false, "CSV opens as a table") }
        check(await number(view, "document.querySelectorAll('th').length") == 2, "CSV finds the semicolon")
        reset.performClick(nil)
        check(view.web.pageZoom == 1 && reset.title == "100%", "the percentage resets the text size")
        let sql = root.appendingPathComponent("slett.sql")
        try "-- rydd\ndelete from [Sak] where Nr = 1;\n".write(to: sql, atomically: true, encoding: .utf8)
        check(await open(sql, "document.querySelectorAll('.l').length == 2 && document.querySelector('.k')?.textContent == 'delete'") != nil, "SQL opens coloured, line by line")
        for format in [ArchiveFormat.zip, .sevenZ, .tarGz] {
            let file = root.appendingPathComponent("pakke." + archiveExtension(format: format))
            try compress(sources: [md.path, root.appendingPathComponent("a").path], dest: file.path, format: format)
            check(await open(file, "[...document.querySelectorAll('.file')].some(e => e.textContent.includes('read me.md')) && document.querySelector('summary')?.textContent == 'a'") != nil,
                  "\(file.lastPathComponent) lists its files and folders")
        }
        pane.show(root)
        pane.layoutSubtreeIfNeeded()
        check(view.isHidden, "a folder hides the document")
        window.close()
    }

    private static func testComparison(_ wc: BrowserWindowController, root: URL) async throws {
        let a = root.appendingPathComponent("left"), b = root.appendingPathComponent("right")
        let fm = FileManager.default
        for dir in [a, b] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        func file(_ dir: URL, _ name: String, _ seconds: Int, _ text: String = "x") throws {
            let url = dir.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1700000000 + seconds))], ofItemAtPath: url.path)
        }
        try file(a, "only left.txt", 0)
        try file(b, "only right.txt", 0)
        try file(a, "first.txt", 4)
        try file(b, "first.txt", 0)
        try file(a, "second.txt", 0)
        try file(b, "second.txt", 4)
        try file(a, "size.txt", 0)
        try file(b, "size.txt", 0, "longer")
        try file(a, "same.txt", 0)
        try file(b, "same.txt", 2)
        try file(a, "type", 0)
        try fm.createDirectory(at: b.appendingPathComponent("type"), withIntermediateDirectories: true)
        // Navigate both tabs so a delayed watch event from F5/F6 cannot reload the
        // old copy destination while the comparison or a context menu is running.
        wc.leftList.focus()
        wc.navigate(to: a)
        wc.rightList.focus()
        wc.navigate(to: b)
        for _ in 0..<100 {
            if wc.leftList.folder?.rowOf(name: "only left.txt") != nil &&
               wc.rightList.folder?.rowOf(name: "only right.txt") != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let left = wc.leftList.folder, let right = wc.rightList.folder,
              left.rowOf(name: "only left.txt") != nil, right.rowOf(name: "only right.txt") != nil else {
            check(false, "load both comparison folders")
            return
        }
        wc.leftList.show(left, at: a, selecting: ["only left.txt", "first.txt"])
        wc.rightList.show(right, at: b, selecting: ["only right.txt"])
        wc.leftList.focus()
        let files = wc.comparisonFiles(acrossPanes: false)
        check(files?.map(\.lastPathComponent) == ["first.txt", "only left.txt"], "same-pane comparison follows list order")
        check(wc.comparisonFiles(acrossPanes: true) == nil, "cross-pane comparison needs exactly one file per side")
        let two = String(localized: "Compare Selected Files in VS Code")
        let across = String(localized: "Compare One File from Each Pane in VS Code")
        let menu = wc.leftList.contextMenu()
        check(menu.item(withTitle: two)?.isEnabled == true && menu.item(withTitle: across) == nil,
              "two marked files offer a direct comparison")
        wc.leftList.show(left, at: a, selecting: ["only left.txt", "first.txt", "size.txt"])
        let table = wc.leftList.table
        let row = Int(left.rowOf(name: "only left.txt")!)
        let point = table.convert(NSPoint(x: 24, y: table.rect(ofRow: row).midY), to: nil)
        let click = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: wc.window!.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        let title = String(format: String(localized: "Compare “%@” in VS Code With"), "only left.txt")
        let choices = table.menu(for: click)?.item(withTitle: title)?.submenu
        check(choices?.items.map(\.title) == ["first.txt", "size.txt"] && wc.leftList.selectedRows.count == 3,
              "right-clicking one of three files keeps all marks and offers the other two")
        wc.leftList.show(left, at: a, selecting: ["only left.txt"])
        wc.rightList.focus()
        check(wc.rightList.contextMenu().item(withTitle: across)?.isEnabled == true,
              "one file on each side offers a cross-pane comparison")
        let pair = wc.comparisonFiles(acrossPanes: true)
        check(pair?.map(\.lastPathComponent) == ["only left.txt", "only right.txt"], "left and right stay in order when the right pane is active")
        if let pair, let code = Editors.visualStudioCode() {
            let command = try Editors.diffProcess(pair)
            check(command.arguments == ["--diff", pair[0].path, pair[1].path] && fm.isExecutableFile(atPath: command.executableURL!.path),
                "VS Code receives two separate paths with spaces")
            check(Editors.resolve("") == code, "automatic editor prefers VS Code")
        }
        check(Editors.resolve(a.path)?.path == a.path, "a manually selected editor takes priority")
        let same = PaneDifferences.compare(left, left)
        check(same.0.rows.isEmpty && same.1.rows.isEmpty, "matching folders have no differences")
        wc.rightList.show(left, at: a, selecting: ["only left.txt"])
        check(wc.comparisonFiles(acrossPanes: true) == nil, "the same file in both panes cannot be compared to itself")
        wc.rightList.show(right, at: b, selecting: ["type"])
        wc.rightList.sort(by: .name, ascending: false)
        check(wc.comparisonFiles(acrossPanes: true) == nil, "a directory cannot be passed to VS Code as a file")
        check(wc.rightList.contextMenu().item(withTitle: across) == nil, "folders have no file comparison command")
        wc.comparePaneFolders(nil)
        for _ in 0..<100 {
            if wc.leftList.selectedRows.count == 4 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        check(Set(wc.leftList.selectedNames) == ["only left.txt", "first.txt", "size.txt", "type"], "left differences and FAT timestamp tolerance")
        check(Set(wc.rightList.selectedNames) == ["only right.txt", "second.txt", "size.txt", "type"], "right differences with reversed sort order")
        wc.comparePaneFolders(nil)
        wc.leftList.selectNoItems()
        try await Task.sleep(for: .milliseconds(60))
        check(wc.leftList.selectedRows.isEmpty, "a pending comparison does not overwrite a new selection")
        wc.rightList.show(right, at: b, selecting: ["second.txt", "size.txt"])
    }

    static func run() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rf-selftest-\(UUID().uuidString)")
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        try? fm.createDirectory(at: a.appendingPathComponent("folder/inner"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: b, withIntermediateDirectories: true)
        try? Data(repeating: 7, count: 3_000_000).write(to: a.appendingPathComponent("big.bin"))
        try? "hello".write(to: a.appendingPathComponent("folder/inner/note.txt"), atomically: true, encoding: .utf8)
        if ProcessInfo.processInfo.environment["RF_SELFTEST"] == "commander" {
            return commander(root, folder: a)
        }
        let um = FileUndo.shared.manager

        let sidebarOrder = AppSettings.defaultSidebarSectionOrder
        check(AppSettings.normalizedSidebarSectionOrder([]) == sidebarOrder,
              "a missing sidebar order keeps the original layout")
        check(AppSettings.normalizedSidebarSectionOrder(["drives", "unknown", "drives"]) == [.drives, .libraries, .pinned, .panePairs, .cloud, .tree, .tags],
              "the saved sidebar order skips duplicates and unknown sections and appends missing ones")
        check(SidebarSectionOrderView.moving(sidebarOrder, from: 0, before: sidebarOrder.count) == Array(sidebarOrder.dropFirst()) + [.libraries]
                && SidebarSectionOrderView.moving(sidebarOrder, from: 1, before: 0).first == .pinned
                && SidebarSectionOrderView.moving(sidebarOrder, from: 1, before: 2) == sidebarOrder,
              "a sidebar drop can move a section to either end or leave it in place")

        do {
            let folder = try Folder.open(path: a.path, column: .name, ascending: true, foldersFirst: true, showHidden: false)
            let tab = BrowserTab(url: a)
            tab.folder = folder
            tab.error = ("old error", false)
            let list = FileListController()
            list.show(folder, at: tab.url, selecting: ["big.bin"])
            tab.url = b
            check(tab.folder == nil && tab.error == nil, "changing a tab's URL discards the previous listing and error")
            list.holdWhileLoading()
            check(list.numberOfRows(in: list.table) > 0 && list.card.blocksFileInteraction,
                  "the grace period keeps drawing the previous rows without mouse interaction")
            check(list.url == nil && list.folder == nil && list.selectedURLs.isEmpty && list.contextMenu().items.isEmpty,
                  "the previous directory is not actionable during the grace period")
            let next = try Folder.open(path: b.path, column: .name, ascending: true, foldersFirst: true, showHidden: false)
            list.show(next, at: b, selecting: [])
            check(list.url == b && !list.card.blocksFileInteraction,
                  "a quick result replaces the held rows and restores interaction")
            list.show(folder, at: a, selecting: ["big.bin"])
            list.holdWhileLoading()
            list.showLoading()
            check(list.numberOfRows(in: list.table) == 0 && list.selectedURLs.isEmpty,
                  "the loading state clears the held rows")
        } catch {
            check(false, "directory loading regression fixture opens: \(error)")
        }

        let permissionList = FileListController()
        let permissionHost = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        permissionList.card.frame = permissionHost.bounds
        permissionHost.addSubview(permissionList.card)
        permissionList.show(error: "Test permission error", at: a, needsAccess: true)
        permissionList.card.needsLayout = true
        permissionList.card.layoutSubtreeIfNeeded()
        let privacyButton = permissionList.card.subviews.compactMap { $0 as? ClosureButton }
            .first { $0.title == String(localized: "Open Privacy Settings") }
        let buttonHit = privacyButton.map { button in
            let center = NSPoint(x: button.frame.midX, y: button.frame.midY)
            return permissionList.card.hitTest(permissionHost.convert(center, from: permissionList.card)) === button
        }
        check(buttonHit == true, "the privacy settings button receives hits above the file view")

        check(AppSettings.normalizedPackageExtension(" .APP ") == "app" && AppSettings.normalizedPackageExtension("xcodeproj") == "xcodeproj",
              "package extension entries normalize case and accept an optional leading dot")
        check([" ", ".", "..app", "bad/path", "app, bundle"].allSatisfy { AppSettings.normalizedPackageExtension($0) == nil },
              "package extension entries reject empty input, paths and multiple extensions")
        check(Set(["app", "framework", "xcodeproj"]).isSubset(of: Set(AppSettings.defaultPackageExtensions)),
              "default package extensions cover apps, frameworks and Xcode projects")
        check(ItemDisplay.isPackageDirectory(named: "Demo.app", extraExtensions: []),
              "system package types are recognized with an empty extra list")
        let custom = "Demo.RFSELFTESTBUNDLE"
        check(!ItemDisplay.isPackageDirectory(named: custom, extraExtensions: [])
                  && ItemDisplay.isPackageDirectory(named: custom, extraExtensions: ["rfselftestbundle"])
                  && !ItemDisplay.isPackageDirectory(named: custom, extraExtensions: []),
              "custom extensions supplement rather than alter the cached system result")

        let tileItem = TileItem()
        tileItem.tile.hoverPoint = NSPoint(x: 10, y: 10)
        tileItem.tile.hovered = true
        tileItem.prepareForReuse()
        check(!tileItem.tile.hovered && tileItem.tile.hoverPoint == nil, "a reused grid tile forgets the old item's hover")

        var crc = CRC32()
        crc.update(Data("123456789".utf8))
        check(crc.value == 0xCBF4_3926, "CRC32 gives the standard check value")
        check(PropertiesWindow.normalizedHash(" 0xAB-CD:ef 12 ") == "abcdef12", "a pasted hash is compared without spaces, dashes and 0x")
        let sample = """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <DL><p>
                <DT><H3 ADD_DATE="1" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
                <DL><p>
                    <DT><A HREF="file:///Users/me/My%20Folder" ICON="data:x">My Folder</A>
                    <DT><H3>More</H3>
                    <DL><p>
                        <DT><A HREF="https://example.com/a?b=1&amp;c=2">Web &amp; more</A>
                    </DL><p>
                </DL><p>
                <DT><A HREF="file:///Applications">Apps</A>
            </DL><p>
            """
        let marks = Bookmarks.parse(sample)
        check(marks == [
            .link(name: "My Folder", target: "/Users/me/My Folder"),
            .folder(name: "More", children: [.link(name: "Web & more", target: "https://example.com/a?b=1&c=2")]),
            .link(name: "Apps", target: "/Applications"),
        ], "a browser's bookmark file is read, its toolbar folder first")
        check(Bookmarks.parse(Bookmarks.toHTML(marks)) == marks, "the bookmarks bar is written as a bookmark file that reads back the same")
        check(GitRepo.isValidBranchName("feature/new-look") && !GitRepo.isValidBranchName("bad name")
              && !GitRepo.isValidBranchName("a..b") && !GitRepo.isValidBranchName("-x") && !GitRepo.isValidBranchName("x.lock"),
              "a branch name is checked as git does")
        let tagged: [String: Set<String>] = ["red": ["/a", "/b"], "work": ["/b", "/c"], "done": ["/c"]]
        let tq = { (q: String) in TagQuery.eval(TagQuery.parse(TagQuery.expression(q) ?? ""), with: { tagged[$0] ?? [] }, all: { ["/a", "/b", "/c"] }) }
        check(tq("tag:red AND work") == ["/b"] && tq("tag:red OR work NOT done") == ["/a", "/b"] && tq("etiket:değil done") == ["/a", "/b"],
              "tag searches with AND, OR and NOT read left to right")
        let held = root.appendingPathComponent("held.txt")
        try? "x".write(to: held, atomically: true, encoding: .utf8)
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        holder.arguments = ["-f", held.path]
        holder.standardOutput = FileHandle.nullDevice
        try? holder.run()
        Thread.sleep(forTimeInterval: 0.3)
        check(Lockers.holders([held]).contains { $0.pid == holder.processIdentifier }, "\"Programs using it\" finds a program that has the file open")
        holder.terminate()
        let qa = QuickCommands.arguments("--open \"two words\" {selection} -C {folder}", folder: URL(fileURLWithPath: "/tmp/d"),
                                         selection: [URL(fileURLWithPath: "/a b"), URL(fileURLWithPath: "/c")])
        check((try? qa.get()) == ["--open", "two words", "/a b", "/c", "-C", "/tmp/d"], "a command's arguments get the folder and the selection")
        if case .failure(.noSelection) = QuickCommands.arguments("{selection}", folder: nil, selection: []) {
            check(true, "a command that needs a selection says so when there is none")
        } else { check(false, "a command that needs a selection says so when there is none") }

        // 0. the Git look-up ends at the disk's root and finds a repository from inside it (issue 429)
        check(GitRepo.repoRoot(URL(fileURLWithPath: "/")) == nil, "no repository above the root")
        check(GitRepo.repoRoot(URL(string: "file:///../")!) == nil, "a URL above the root ends too")
        let repo = root.appendingPathComponent("repo")
        try? fm.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: repo.appendingPathComponent("src/deep"), withIntermediateDirectories: true)
        check(GitRepo.repoRoot(repo.appendingPathComponent("src/deep"))?.standardizedFileURL.path == repo.standardizedFileURL.path,
              "a folder in a repository finds its root")

        // 0-. Settings in categories (as on Windows since 2026-12-07): every setting the long pages
        // had is on exactly one sub-page, none twice, none lost; each category has a sub-page
        do {
            let before = SettingsContent.everyRow().compactMap(\.title).sorted()
            let after = SettingsPage.allCases.flatMap { SettingsContent.rows($0).compactMap(\.title) }.sorted()
            if before != after {
                let diff = Set(before + after).filter { t in before.filter { $0 == t }.count != after.filter { $0 == t }.count }
                print("settings not on exactly one sub-page: \(diff.sorted())")
            }
            check(before == after, "every setting is on exactly one sub-page of Settings")
            check(SettingsCategory.allCases.allSatisfy { !$0.pages.isEmpty }, "every Settings category has a sub-page")
        }

        // 0a. browsing a repository someone else made runs nothing its own settings name (a private
        // security report): its file monitor and its filters are programs git would start by itself
        if FileManager.default.isExecutableFile(atPath: AppSettings.gitProgram) {
            let evil = root.appendingPathComponent("evil-repo")
            let ran1 = root.appendingPathComponent("fsmonitor-ran"), ran2 = root.appendingPathComponent("filter-ran")
            try? fm.createDirectory(at: evil, withIntermediateDirectories: true)
            func git(_ a: [String]) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: AppSettings.gitProgram)
                p.arguments = a
                p.currentDirectoryURL = evil
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
            }
            git(["init", "-q"])
            try? "a\n".write(to: evil.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            git(["-c", "user.name=t", "-c", "user.email=t@t", "add", "a.txt"])
            git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "a"])
            try? "a changed\n".write(to: evil.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            try? "* filter=evil\n".write(to: evil.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
            git(["config", "core.fsmonitor", "touch '\(ran1.path)'; false"])
            git(["config", "filter.evil.clean", "touch '\(ran2.path)'; cat"])
            let info = GitRepo.info(evil), states = GitStatus.read(evil)
            check(!fm.fileExists(atPath: ran1.path) && !fm.fileExists(atPath: ran2.path),
                  "browsing a repository runs neither its file monitor nor its filters")
            check(info != nil && states?["a.txt"] == String(localized: "Modified"), "its branch and its changes are still read")
            let listed = { (s: String) in Data(s.replacingOccurrences(of: "|", with: "\0").utf8) }
            if case .success(let o) = GitRepo.overrides(from: listed("global|filter.lfs.clean|local|filter.x.smudge|command|core.untrackedcache|")) {
                check(o.contains("filter.x.clean=") && !o.contains("filter.lfs.clean="), "the repository's filters are switched off, the user's own are kept")
            } else { check(false, "the repository's filters are switched off, the user's own are kept") }
            if case .failure = GitRepo.overrides(from: listed("local|filter.a=b.clean|command|core.untrackedcache|")),
               case .failure = GitRepo.overrides(from: listed("local|filter.x.clean|")) {
                check(true, "a filter name that cannot be passed safely, or a cut listing, stops git")
            } else { check(false, "a filter name that cannot be passed safely, or a cut listing, stops git") }
        }

        // 0b. a two-finger swipe as macOS 26 sends it: a .began with no movement, movement on
        // .changed, the end as .cancelled (issue 430); and a vertical scroll that is not one
        func scroll(_ v: SwipeScrollView, _ phase: Int64, dx: Int32, dy: Int32 = 0) {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            if let e = NSEvent(cgEvent: cg) { v.scrollWheel(with: e) }
        }
        let sv = SwipeScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        sv.documentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 2000))
        var swiped: [Bool] = []
        sv.onSwipe = { swiped.append($0) }
        sv.canSwipe = { _ in true }
        let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4, cancelled: Int64 = 8
        scroll(sv, began, dx: 0)
        for _ in 0..<5 { scroll(sv, changed, dx: 30) }
        scroll(sv, cancelled, dx: 0)
        check(swiped.count == 1, "a swipe that starts still and ends cancelled counts (\(swiped))")
        swiped = []
        scroll(sv, began, dx: 0)
        for _ in 0..<5 { scroll(sv, changed, dx: 4, dy: -40) }
        scroll(sv, ended, dx: 0)
        check(swiped.isEmpty, "a vertical scroll is not a swipe")
        scroll(sv, began, dx: 0)
        for _ in 0..<2 { scroll(sv, changed, dx: 20) }
        scroll(sv, ended, dx: 0)
        check(swiped.isEmpty, "a short sideways nudge is not a swipe")

        // 0c. a full folder keeps room under its last row whose right click opens the
        // folder's own menu (Open in Terminal…): the inset below the document
        let room = SwipeScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        room.documentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 2000))
        room.automaticallyAdjustsContentInsets = false
        room.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4 + FileListController.tailRoom, right: 0)
        let roomWin = NSWindow(contentRect: room.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        roomWin.contentView = room
        room.contentView.scroll(to: NSPoint(x: 0, y: 2000 - 300 + 4 + FileListController.tailRoom))
        room.reflectScrolledClipView(room.contentView)
        let below = room.hitTest(NSPoint(x: 200, y: 20))
        check(below != nil && below !== room.documentView, "the room under the last row is not a row (\(String(describing: below)))")
        let marker = NSMenu(title: "folder")
        room.emptyMenu = { marker }
        let click = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 200, y: 20), modifierFlags: [], timestamp: 0,
            windowNumber: roomWin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        check(click.map { room.menu(for: $0) === marker } ?? false, "a right click there opens the folder's menu")
        // 0d. light mode contrast and glass appearance (issue 682): active tabs, lenses and option
        // labels stay readable in light mode across Liquid Glass, Translucent and Solid materials
        do {
            let d = UserDefaults.standard
            let savedMaterial = d.object(forKey: "material")
            let savedWash = d.object(forKey: "surfaceWash")
            let savedAccent = d.object(forKey: "accent")
            // The Total Commander theme has one palette of its own, light under any appearance,
            // so these checks of the standard palettes run under the system theme.
            let savedTheme = d.object(forKey: "theme")
            defer {
                if let savedTheme { d.set(savedTheme, forKey: "theme") } else { d.removeObject(forKey: "theme") }
                if let savedMaterial { d.set(savedMaterial, forKey: "material") } else { d.removeObject(forKey: "material") }
                if let savedWash { d.set(savedWash, forKey: "surfaceWash") } else { d.removeObject(forKey: "surfaceWash") }
                if let savedAccent { d.set(savedAccent, forKey: "accent") } else { d.removeObject(forKey: "accent") }
                Palette.invalidate()
            }
            d.set("system", forKey: "theme")
            d.set(50, forKey: "surfaceWash")
            d.set("", forKey: "accent")
            let lightHost = NSView()
            lightHost.appearance = NSAppearance(named: .aqua)
            let darkHost = NSView()
            darkHost.appearance = NSAppearance(named: .darkAqua)
            let darkWallpaper = Palette.hex(0x1E1E1E)
            let whiteBg = Palette.hex(0xFFFFFF)

            for mat in AppSettings.Material.allCases {
                d.set(mat.rawValue, forKey: "material")
                Palette.invalidate()
                let p = Palette.of(lightHost)
                check(!p.dark, "aqua view resolves light palette (\(mat.rawValue))")
                let baseBg: NSColor
                switch mat {
                case .glass:
                    baseBg = Palette.composite(p.windowBg, over: darkWallpaper)
                case .finder:
                    baseBg = Palette.hex(0xE6E6E6)
                case .solid:
                    baseBg = Palette.composite(p.windowBg, over: darkWallpaper)
                }
                let contentSurface = Palette.composite(p.contentBg, over: baseBg)
                let tabSurface = Palette.composite(mat == .glass ? p.tabActive.withAlphaComponent(0.65) : p.tabActive, over: baseBg)
                check(Palette.contrastRatio(p.text, over: tabSurface) >= 7.0, "light active tab text contrast (\(mat.rawValue))")
                check(Palette.contrastRatio(p.text, over: contentSurface) >= 7.0, "light option title contrast (\(mat.rawValue))")
                check(Palette.contrastRatio(p.textSecondary, over: contentSurface) >= 4.5, "light option detail contrast (\(mat.rawValue))")
                check(Palette.contrastRatio(p.textTertiary, over: whiteBg) >= 4.5, "light tertiary label contrast on white (\(mat.rawValue))")
            }

            d.set("glass", forKey: "material")
            Palette.invalidate()
            for hex in AppSettings.swatches {
                d.set(String(format: "#%06X", hex), forKey: "accent")
                Palette.invalidate()
                let p = Palette.of(lightHost)
                check(Palette.contrastRatio(p.accentText, over: p.accent) >= 4.5, String(format: "light accentText contrast on #%06X", hex))
            }

            let lightLens = LensView(cornerRadius: 8)
            lightLens.appearance = NSAppearance(named: .aqua)
            lightLens.applyAppearance()
            let darkLens = LensView(cornerRadius: 8)
            darkLens.appearance = NSAppearance(named: .darkAqua)
            darkLens.applyAppearance()
            check(lightLens.style == .regular, "light lens uses frosted regular glass")
            check(darkLens.style == .clear, "dark lens keeps clear glass")
            check(Palette.of(darkHost).dark, "darkAqua view resolves dark palette")
        }

        // 1. copy a file and a folder: both arrive whole
        Transfer(.copy, [a.appendingPathComponent("big.bin"), a.appendingPathComponent("folder")], into: b).start(window: nil) { made in
            check(made.count == 2, "copy reports two new items")
            check((try? Data(contentsOf: b.appendingPathComponent("big.bin")).count) == 3_000_000, "copied file is whole")
            check(fm.fileExists(atPath: b.appendingPathComponent("folder/inner/note.txt").path), "copied folder keeps its inside")
            // 2. undo the copy: the copies go to the Trash, the originals stay
            um.undo()
            check(!fm.fileExists(atPath: b.appendingPathComponent("big.bin").path), "undo copy removes the copy")
            check(fm.fileExists(atPath: a.appendingPathComponent("big.bin").path), "undo copy keeps the original")
            // 3. redo: they come back
            um.redo()
            check(fm.fileExists(atPath: b.appendingPathComponent("folder/inner/note.txt").path), "redo copy brings the copies back")
            // 4. a copy into its own folder is "name - Copy"
            Transfer(.copy, [a.appendingPathComponent("big.bin")], into: a).start(window: nil) { made in
                check(made.first?.lastPathComponent == "big - Copy.bin", "copy into its own folder is named “- Copy”")
                // 5. move within the volume, then undo it
                let note = b.appendingPathComponent("folder/inner/note.txt")
                Transfer(.move, [note], into: b).start(window: nil) { made in
                    check(fm.fileExists(atPath: b.appendingPathComponent("note.txt").path) && !fm.fileExists(atPath: note.path), "move puts it in its new place")
                    um.undo()
                    check(fm.fileExists(atPath: note.path) && !fm.fileExists(atPath: b.appendingPathComponent("note.txt").path), "undo move puts it back")
                    // 6. Trash and back
                    let pairs = (try? FileOps.trash([b.appendingPathComponent("big.bin")])) ?? []
                    FileUndo.shared.record(.moves(pairs), title: "Move to Trash")
                    check(!fm.fileExists(atPath: b.appendingPathComponent("big.bin").path), "trash takes it away")
                    um.undo()
                    check(fm.fileExists(atPath: b.appendingPathComponent("big.bin").path), "undo trash brings it back")
                    // 7. rename and back
                    let renamed = try? FileOps.rename(b.appendingPathComponent("big.bin"), to: "huge.bin")
                    if let renamed { FileUndo.shared.record(.moves([(from: renamed, to: b.appendingPathComponent("big.bin"))]), title: "Rename") }
                    check(um.undoMenuItemTitle.contains("Rename"), "Edit says what undo does (\(um.undoMenuItemTitle))")
                    um.undo()
                    check(fm.fileExists(atPath: b.appendingPathComponent("big.bin").path), "undo rename gives the old name back")
                    // 8. the Trash remembers where things came from, and puts them back
                    let pb = (try? FileOps.trash([b.appendingPathComponent("big.bin")])) ?? []
                    check(pb.count == 1 && TrashBin.origin(of: pb[0].from) == b.appendingPathComponent("big.bin"), "Trash remembers the origin")
                    if let t = pb.first { _ = try? TrashBin.putBack([(trashed: t.from, origin: t.to)]) }
                    check(fm.fileExists(atPath: b.appendingPathComponent("big.bin").path), "Put Back returns it")
                    // 9. the organizer: pictures into Pictures/, then ⌘Z brings them back
                    let inbox = root.appendingPathComponent("inbox")
                    try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
                    for n in ["one.jpg", "two.png", "note.txt"] { fm.createFile(atPath: inbox.appendingPathComponent(n).path, contents: Data("x".utf8)) }
                    let rule = Organizer.Rule(id: 1, name: "Pictures", enabled: true, folder: inbox.path, subfolders: false, join: "all",
                                              conditions: [.init(type: "kind", kinds: ["image"])], action: .init(type: "move_to", folder: "Pictures"), auto: false)
                    let plan = Organizer.plan(Organizer.json([rule]), only: nil)
                    check(plan?.steps.count == 2, "organizer plans the two pictures (\(plan?.steps.count ?? -1))")
                    if let plan { Organizer.execute(plan, quiet: true) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        check(fm.fileExists(atPath: inbox.appendingPathComponent("Pictures/one.jpg").path), "organizer moved the pictures")
                        check(fm.fileExists(atPath: inbox.appendingPathComponent("note.txt").path), "organizer left the text file")
                        um.undo()
                        check(fm.fileExists(atPath: inbox.appendingPathComponent("one.jpg").path), "undo puts the pictures back")
                        // 10. a paused copy writes nothing until it is resumed (issue 322)
                        let c = root.appendingPathComponent("c")
                        try? fm.createDirectory(at: c, withIntermediateDirectories: true)
                        let paused = Transfer(.copy, [a.appendingPathComponent("big.bin")], into: c)
                        paused.paused = true
                        paused.start(window: nil) { made in
                            check(made.count == 1 && fm.fileExists(atPath: c.appendingPathComponent("big.bin").path), "a resumed copy finishes")
                            // 11. dragged out of an archive: to another app (a promise) and within the app
                            let zip = root.appendingPathComponent("drag.zip")
                            let p = Process()
                            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                            p.arguments = ["-c", "-k", a.appendingPathComponent("folder").path, zip.path]
                            try? p.run()
                            p.waitUntilExit()
                            guard let arc = try? Archive.open(path: zip.path, password: nil) else {
                                check(false, "a test archive opens")
                                return finish(root)
                            }
                            let out = root.appendingPathComponent("out"), d = root.appendingPathComponent("d")
                            try? fm.createDirectory(at: out, withIntermediateDirectories: true)
                            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
                            let promise = ArchiveDrag.provider(arc, inner: "inner/note.txt", isDir: false)
                            var promiseError: Error? = CocoaError(.fileWriteUnknown)
                            ArchivePromises.shared.filePromiseProvider(promise, writePromiseTo: out.appendingPathComponent("note.txt")) { promiseError = $0 }
                            check(promiseError == nil && (try? String(contentsOf: out.appendingPathComponent("note.txt"), encoding: .utf8)) == "hello",
                                  "a member dragged to another app is written there")
                            ArchiveDrag.current = .init(archive: arc, inner: ["inner"])
                            ArchiveDrag.drop(into: d, window: nil)
                            ArchiveDrag.current = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                check(fm.fileExists(atPath: d.appendingPathComponent("inner/note.txt").path), "a folder dragged out of an archive arrives whole")
                                unreadable(root) { links(root) { inside(root) { dualPaneMove(root) { closedWindowFreed(root) { besideName(root) { replacedPicture(root) { folderAlias(root) { ownFolderIcon(root) { listWheel(root) { finish(root) } } } } } } } } } }
                            }
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            check(!fm.fileExists(atPath: c.appendingPathComponent("big.bin").path), "a paused copy writes nothing")
                            paused.paused = false
                        }
                    }
                }
            }
        }
    }

    /// Runs hdiutil (a test disk image: another volume, so moves copy and then delete).
    private static func hdiutil(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// 12. what can't be copied stops the copy, and a move to another disk keeps its source
    /// (issue 712): a folder holding a file nobody may read, copied, then moved onto an exFAT
    /// disk image; readable again, the move goes through.
    private static func unreadable(_ root: URL, then done: @escaping () -> Void) {
        let fm = FileManager.default
        let src = root.appendingPathComponent("locked"), to = root.appendingPathComponent("e")
        let secret = src.appendingPathComponent("sub/secret.txt")
        try? fm.createDirectory(at: secret.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.createDirectory(at: to, withIntermediateDirectories: true)
        fm.createFile(atPath: src.appendingPathComponent("a.txt").path, contents: Data("a".utf8))
        fm.createFile(atPath: secret.path, contents: Data("s".utf8), attributes: [.posixPermissions: 0])
        func readable() { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: secret.path) }
        var copied = false
        Transfer(.copy, [src], into: to).start(window: nil) { _ in copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            check(!copied, "a copy that can't read a file does not finish as done")
            let image = root.appendingPathComponent("disk.dmg"), volume = root.appendingPathComponent("volume")
            guard hdiutil(["create", "-size", "8m", "-fs", "ExFAT", "-volname", "RFTEST", image.path]),
                  hdiutil(["attach", "-nobrowse", "-mountpoint", volume.path, image.path]) else {
                check(false, "a test disk image mounts")
                readable()
                return done()
            }
            var moved = false
            Transfer(.move, [src], into: volume).start(window: nil) { _ in moved = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                check(!moved && fm.fileExists(atPath: secret.path), "a move to another disk that can't copy a file keeps its source")
                readable()
                try? fm.removeItem(at: volume.appendingPathComponent("locked"))
                var made: [URL] = []
                Transfer(.move, [src], into: volume).start(window: nil) { made = $0 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    check(made.count == 1 && !fm.fileExists(atPath: src.path)
                          && (try? String(contentsOf: volume.appendingPathComponent("locked/sub/secret.txt"), encoding: .utf8)) == "s",
                          "a move to another disk that copied everything deletes its source")
                    _ = hdiutil(["detach", volume.path])
                    done()
                }
            }
        }
    }

    /// 13. links are checked as links: a folder holding a link to nothing arrives whole on an
    /// APFS image, so its move removes the source, and a copy of it back passes Check copies.
    private static func links(_ root: URL, then done: @escaping () -> Void) {
        let fm = FileManager.default
        let src = root.appendingPathComponent("links")
        try? fm.createDirectory(at: src, withIntermediateDirectories: true)
        fm.createFile(atPath: src.appendingPathComponent("f.txt").path, contents: Data("f".utf8))
        try? fm.createSymbolicLink(atPath: src.appendingPathComponent("to-f").path, withDestinationPath: "f.txt")
        try? fm.createSymbolicLink(atPath: src.appendingPathComponent("to-nothing").path, withDestinationPath: "/nonexistent")
        let image = root.appendingPathComponent("apfs.dmg"), volume = root.appendingPathComponent("apfs")
        guard hdiutil(["create", "-size", "20m", "-fs", "APFS", "-volname", "RFTEST2", image.path]),
              hdiutil(["attach", "-nobrowse", "-mountpoint", volume.path, image.path]) else {
            check(false, "a test APFS image mounts")
            return done()
        }
        var made: [URL] = []
        Transfer(.move, [src], into: volume).start(window: nil) { made = $0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let link = try? fm.destinationOfSymbolicLink(atPath: volume.appendingPathComponent("links/to-nothing").path)
            check(made.count == 1 && !fm.fileExists(atPath: src.path) && link == "/nonexistent",
                  "a move to another disk of a folder holding a link to nothing goes through")
            // Check copies (full) on for this one copy back: the copy is read through, the links compared as links
            let d = UserDefaults.standard, was = d.object(forKey: "verifyCopies")
            d.set("full", forKey: "verifyCopies")
            var back: [URL] = []
            Transfer(.copy, [volume.appendingPathComponent("links")], into: root).start(window: nil) { back = $0 }
            if let was { d.set(was, forKey: "verifyCopies") } else { d.removeObject(forKey: "verifyCopies") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                check(back.count == 1 && fm.fileExists(atPath: src.appendingPathComponent("f.txt").path),
                      "a checked copy of a folder holding a link to nothing goes through")
                _ = hdiutil(["detach", volume.path])
                done()
            }
        }
    }

    /// 14. a folder can't be put inside itself by another spelling of the way in (issue 759):
    /// through a link to its own subfolder, or in other letter case on a disk that ignores it.
    private static func inside(_ root: URL, then done: @escaping () -> Void) {
        let fm = FileManager.default
        let box = root.appendingPathComponent("Box"), sub = box.appendingPathComponent("sub")
        let link = root.appendingPathComponent("to-sub"), other = root.appendingPathComponent("box/sub")
        try? fm.createDirectory(at: sub, withIntermediateDirectories: true)
        fm.createFile(atPath: box.appendingPathComponent("f.txt").path, contents: Data("f".utf8))
        try? fm.createSymbolicLink(at: link, withDestinationURL: sub)
        let caseless = fm.fileExists(atPath: other.path)
        var done1 = false, done2 = false
        Transfer(.copy, [box], into: link).start(window: nil) { _ in done1 = true }
        if caseless { Transfer(.copy, [box], into: other).start(window: nil) { _ in done2 = true } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            check(!done1 && !fm.fileExists(atPath: sub.appendingPathComponent("Box").path),
                  "a copy into a link to its own subfolder is refused")
            if caseless {
                check(!done2 && !fm.fileExists(atPath: sub.appendingPathComponent("Box").path),
                      "a copy into its own subfolder in other letter case is refused")
            }
            check((try? FileOps.paste([box], into: link, move: false)) == nil
                  && !fm.fileExists(atPath: sub.appendingPathComponent("Box").path),
                  "a paste into a link to its own subfolder is refused")
            if caseless {
                check((try? FileOps.paste([box], into: other, move: false)) == nil
                      && !fm.fileExists(atPath: sub.appendingPathComponent("Box").path),
                      "a paste into its own subfolder in other letter case is refused")
            }
            let toBox = root.appendingPathComponent("to-box")
            try? fm.createSymbolicLink(at: toBox, withDestinationURL: box)
            let pasted = (try? FileOps.paste([toBox], into: sub, move: false))?.first
            check(pasted.flatMap { try? fm.destinationOfSymbolicLink(atPath: $0.path) } != nil,
                  "a link to a folder pastes into that folder as a link")
            // the same two ways in on exFAT, a disk without APFS's file identities of its own
            let image = root.appendingPathComponent("inside.dmg"), volume = root.appendingPathComponent("inside")
            guard hdiutil(["create", "-size", "8m", "-fs", "ExFAT", "-volname", "RFTEST3", image.path]),
                  hdiutil(["attach", "-nobrowse", "-mountpoint", volume.path, image.path]) else {
                check(false, "a test exFAT image mounts")
                return done()
            }
            let xbox = volume.appendingPathComponent("Box"), xsub = xbox.appendingPathComponent("sub")
            let xlink = volume.appendingPathComponent("to-sub")
            try? fm.createDirectory(at: xsub, withIntermediateDirectories: true)
            fm.createFile(atPath: xbox.appendingPathComponent("f.txt").path, contents: Data("f".utf8))
            try? fm.createSymbolicLink(at: xlink, withDestinationURL: xsub)
            var xdone1 = false, xdone2 = false
            Transfer(.copy, [xbox], into: xlink).start(window: nil) { _ in xdone1 = true }
            Transfer(.copy, [xbox], into: volume.appendingPathComponent("box/sub")).start(window: nil) { _ in xdone2 = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                check(!xdone1 && !xdone2 && !fm.fileExists(atPath: xsub.appendingPathComponent("Box").path),
                      "on exFAT a copy into its own subfolder by a link or other letter case is refused")
                let vol = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
                check(vol.map { HomeView.freeBytes($0) > 0 } ?? false, "an exFAT disk's free space is not 0 (issue 758)")
                _ = hdiutil(["detach", volume.path])
                done()
            }
        }
    }

    /// 15. moving a file between the two panes updates both panes at once (issue 1357):
    /// dragging from the active or inactive pane, moving to the other pane, and undoing a move.
    private static func dualPaneMove(_ root: URL, then done: @escaping () -> Void) {
        let fm = FileManager.default
        let leftDir = root.appendingPathComponent("pane-left")
        let rightDir = root.appendingPathComponent("pane-right")
        try? fm.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: rightDir, withIntermediateDirectories: true)
        let first = leftDir.appendingPathComponent("first.txt")
        let second = leftDir.appendingPathComponent("second.txt")
        fm.createFile(atPath: first.path, contents: Data("1".utf8))
        fm.createFile(atPath: second.path, contents: Data("2".utf8))

        let wc = BrowserWindowController(url: leftDir)
        wc.rightList.onFocus?()
        wc.navigate(to: rightDir)

        func waitUntil(timeout: TimeInterval = 5, _ ready: @escaping () -> Bool, then next: @escaping (Bool) -> Void) {
            let deadline = Date().addingTimeInterval(timeout)
            func poll() {
                if ready() { return next(true) }
                if Date() >= deadline { return next(false) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { poll() } }
            }
            poll()
        }

        waitUntil({ wc.leftList.folder?.rowOf(name: "first.txt") != nil && wc.rightList.url == rightDir.standardizedFileURL && wc.rightList.folder != nil }) { ok in
            check(ok && wc.rightList.folder?.rowOf(name: "first.txt") == nil,
                  "dual pane starts with files listed in the left pane only")
            // 15a. drag from active left pane to inactive right pane
            wc.leftList.onFocus?()
            wc.rightList.transfer([first], into: rightDir, kind: .move, selectHere: true)
            waitUntil({ wc.leftList.folder?.rowOf(name: "first.txt") == nil && wc.rightList.folder?.rowOf(name: "first.txt") != nil }) { ok in
                check(ok, "moving from the active left pane to the right pane removes it from the left pane at once")
                // 15b. drag from now-inactive left pane to active right pane
                wc.rightList.transfer([second], into: rightDir, kind: .move, selectHere: true)
                waitUntil({ wc.leftList.folder?.rowOf(name: "second.txt") == nil && wc.rightList.folder?.rowOf(name: "second.txt") != nil }) { ok in
                    check(ok, "moving from the inactive left pane to the active right pane removes it from the left pane at once")
                    // 15c. Move to Other Pane (⇧F6) from right pane back to inactive left pane
                    wc.moveToOtherPane(nil)
                    waitUntil({ wc.rightList.folder?.rowOf(name: "second.txt") == nil && wc.leftList.folder?.rowOf(name: "second.txt") != nil }) { ok in
                        check(ok, "Move to Other Pane updates both the source and destination panes")
                        // 15d. Undo (⌘Z) brings it back to the right pane and removes it from the left pane
                        FileUndo.shared.manager.undo()
                        waitUntil({ wc.leftList.folder?.rowOf(name: "second.txt") == nil && wc.rightList.folder?.rowOf(name: "second.txt") != nil }) { ok in
                            check(ok, "undoing a dual-pane move updates both panes")
                            wc.close()
                            done()
                        }
                    }
                }
            }
        }
    }

    /// 16. a closed window goes from memory with both its panes (issue 1791): closures that
    /// held the window or a pane kept every closed window and its views alive.
    private static func closedWindowFreed(_ root: URL, then done: @escaping () -> Void) {
        final class Weak { weak var window: BrowserWindowController?; weak var left: FileListController?; weak var right: FileListController? }
        let w = Weak()
        do {
            let wc = AppDelegate.shared.openWindow(at: root)
            wc.openTab(root)
            wc.toggleShelf(nil)
            w.window = wc; w.left = wc.leftList; w.right = wc.rightList
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated { w.window?.window?.performClose(nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated {
                    check(w.window == nil, "a closed window goes from memory")
                    check(w.left == nil && w.right == nil, "a closed window's two panes go from memory")
                    done()
                }
            }
        }
    }

    /// 17. a right-click in the Name column past the end of a name opens the folder's menu, as
    /// on empty space; on the name itself, the item's menu.
    private static func besideName(_ root: URL, then done: @escaping () -> Void) {
        let dir = root.appendingPathComponent("beside-name")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("a.txt").path, contents: Data("a".utf8))
        let wc = AppDelegate.shared.openWindow(at: dir)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated {
                let t = wc.list.table
                @MainActor func menu(atX x: CGFloat) -> [String] {
                    let row = t.rect(ofRow: 0)
                    let p = t.convert(NSPoint(x: x, y: row.midY), to: nil)
                    guard let e = NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: wc.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return [] }
                    return t.menu(for: e)?.items.map(\.title) ?? []
                }
                let name = t.tableColumns.firstIndex { $0.identifier.rawValue == ListColumn.name.rawValue } ?? 0
                let col = t.rect(ofColumn: name)
                check(t.numberOfRows == 1 && menu(atX: col.maxX - 10).contains(String(localized: "Disk usage")),
                      "a right-click beside a name opens the folder's menu")
                check(!menu(atX: col.minX + 40).contains(String(localized: "Disk usage")),
                      "a right-click on a name opens the item's menu")
                wc.close()
                done()
            }
        }
    }

    /// 18. a picture replaced in place (Finder's Replace) shows its new thumbnail in Tiles
    /// without leaving the folder (issue 1976): the cache was keyed by path alone.
    private static func replacedPicture(_ root: URL, then done: @escaping () -> Void) {
        let dir = root.appendingPathComponent("replaced-picture")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("proof.png")
        func png(_ color: NSColor, side: Int) -> Data {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            color.setFill()
            NSRect(x: 0, y: 0, width: side, height: side).fill()
            NSGraphicsContext.restoreGraphicsState()
            return rep.representation(using: .png, properties: [:])!
        }
        try? png(.red, side: 64).write(to: file)
        let wc = AppDelegate.shared.openWindow(at: dir)
        // with one layout everywhere Tiles become the default view: put the setting back after
        let d = UserDefaults.standard, was = d.object(forKey: "viewMode")
        wc.list.setViewMode(.tiles)
        if let was { d.set(was, forKey: "viewMode") } else { d.removeObject(forKey: "viewMode") }
        @MainActor func blueness() -> CGFloat? {
            guard let item = wc.list.tiles.item(at: IndexPath(item: 0, section: 0)) as? TileItem, item.tile.isThumbnail,
                  let cg = item.tile.picture.image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            let c = NSBitmapImageRep(cgImage: cg).colorAt(x: cg.width / 2, y: cg.height / 2)?.usingColorSpace(.deviceRGB)
            return c.map { $0.blueComponent - $0.redComponent }
        }
        func waitUntil(_ ready: @escaping () -> Bool, then next: @escaping (Bool) -> Void) {
            let deadline = Date().addingTimeInterval(6)
            func poll() {
                if ready() { return next(true) }
                if Date() >= deadline { return next(false) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { poll() } }
            }
            poll()
        }
        waitUntil({ (blueness() ?? 0) < -0.5 }) { red in
            check(red, "Tiles show a picture's thumbnail")
            try? png(.blue, side: 96).write(to: file, options: .atomic)
            waitUntil({ (blueness() ?? 0) > 0.5 }) { blue in
                check(blue, "a picture replaced in place shows its new thumbnail (issue 1976)")
                wc.close()
                done()
            }
        }
    }

    /// 19. a Finder alias of a folder opens that folder here, not in Finder (issue 2344): an alias is
    /// a file of its own, so it was handed to NSWorkspace like any document.
    private static func folderAlias(_ root: URL, then done: @escaping () -> Void) {
        let dir = root.appendingPathComponent("folder-alias")
        let target = dir.appendingPathComponent("target")
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        guard let alias = try? FileOps.makeAlias(target, in: dir) else {
            check(false, "an alias of a folder can be made")
            return done()
        }
        check(FinderAlias.folder(alias)?.standardizedFileURL == target.standardizedFileURL && FinderAlias.folder(target) == nil,
              "a folder's alias resolves to the folder, the folder itself is no alias")
        let link = dir.appendingPathComponent("link")
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        check(FinderAlias.original(alias)?.standardizedFileURL == target.standardizedFileURL
              && FinderAlias.original(link)?.standardizedFileURL == target.standardizedFileURL
              && FinderAlias.original(target) == nil,
              "an alias and a link have an original to show, a plain folder has none (issue 3774)")
        let wc = AppDelegate.shared.openWindow(at: dir)
        let d = UserDefaults.standard, was = d.object(forKey: "viewMode")
        wc.list.setViewMode(.details)
        if let was { d.set(was, forKey: "viewMode") } else { d.removeObject(forKey: "viewMode") }
        // the user's own settings are used: put this one back as it was
        let newTab = d.object(forKey: "foldersInNewTab")
        AppSettings.foldersInNewTab = false
        func waitUntil(_ ready: @escaping () -> Bool, then next: @escaping (Bool) -> Void) {
            let deadline = Date().addingTimeInterval(6)
            func poll() {
                if ready() { return next(true) }
                if Date() >= deadline { return next(false) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { poll() } }
            }
            poll()
        }
        waitUntil({ wc.list.folder?.rowOf(name: alias.lastPathComponent) != nil }) { listed in
            if listed, let row = wc.list.folder?.rowOf(name: alias.lastPathComponent) {
                wc.list.table.selectRowIndexes(IndexSet(integer: Int(row)), byExtendingSelection: false)
                wc.list.openSelected()
            }
            waitUntil({ wc.list.url?.standardizedFileURL == target.standardizedFileURL }) { opened in
                check(listed && opened, "opening a folder's alias opens the folder here (issue 2344)")
                if let newTab { d.set(newTab, forKey: "foldersInNewTab") } else { d.removeObject(forKey: "foldersInNewTab") }
                wc.close()
                done()
            }
        }
    }

    /// 20. a folder given an icon of its own in Finder shows it, a plain folder the plain icon (issue 2343).
    private static func ownFolderIcon(_ root: URL, then done: @escaping () -> Void) {
        let dir = root.appendingPathComponent("own-icon")
        let fm = FileManager.default
        for name in ["custom", "plain"] { try? fm.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true) }
        let custom = dir.appendingPathComponent("custom").path, plain = dir.appendingPathComponent("plain").path
        let picture = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in NSColor.systemPink.setFill(); r.fill(); return true }
        let set = NSWorkspace.shared.setIcon(picture, forFile: custom, options: [])
        check(set && ItemDisplay.hasOwnIcon(custom) && !ItemDisplay.hasOwnIcon(plain),
              "a folder's own Finder icon is seen, a plain folder has none")
        if let f = try? Folder.open(path: dir.path, column: .name, ascending: true, foldersFirst: true, showHidden: false),
           let ci = f.rowOf(name: "custom").flatMap({ f.item(row: $0) }), let pi = f.rowOf(name: "plain").flatMap({ f.item(row: $0) }) {
            let display = ItemDisplay()
            let a = display.icon(ci, path: custom), b = display.icon(pi, path: plain), c = display.icon(pi, path: plain)
            check(a !== b && b === c, "a folder with its own icon shows it in the list (issue 2343)")
        } else {
            check(false, "a folder with its own icon shows it in the list (issue 2343)")
        }
        done()
    }

    /// 21. a mouse wheel turned down moves the List (filled column by column) sideways (issue 3287).
    private static func listWheel(_ root: URL, then done: @escaping () -> Void) {
        let dir = root.appendingPathComponent("list-wheel")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<400 {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(String(format: "a file with a long enough name %03d.txt", i)).path, contents: nil)
        }
        let wc = AppDelegate.shared.openWindow(at: dir)
        func waitUntil(_ ready: @escaping () -> Bool, then next: @escaping (Bool) -> Void) {
            let deadline = Date().addingTimeInterval(6)
            func poll() {
                if ready() { return next(true) }
                if Date() >= deadline { return next(false) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { poll() } }
            }
            poll()
        }
        // A scroll view does not move for a wheel event made here (it takes only the window's own
        // event stream), so this checks what the List hands on: the wheel turned into sideways.
        func wheelTest() {
            waitUntil({ wc.list.listByColumns && wc.list.tiles.numberOfItems(inSection: 0) == 400 }) { ready in
                var ok = false
                if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -3, wheel2: 0, wheel3: 0),
                   let e = NSEvent(cgEvent: cg) {
                    let t = TileCollectionView.sideways(e)
                    ok = e.scrollingDeltaY != 0 && t.scrollingDeltaX == e.scrollingDeltaY && t.scrollingDeltaY == 0
                }
                check(ready && ok, "a mouse wheel moves the List sideways (issue 3287)")
                wc.close()
                done()
            }
        }
        // the folder is read first: a load that ends later would put back the folder's own layout
        waitUntil({ wc.list.folder?.count() == 400 }) { _ in
            // the List fills by columns only without groups; the user's own settings are used,
            // so the layout is put back as it was
            let d = UserDefaults.standard, keys = ["viewMode", "groupBy", "folderLayouts"]
            let was = keys.map { d.object(forKey: $0) }
            wc.list.group(by: .none)
            wc.list.setViewMode(.list)
            for (key, value) in zip(keys, was) {
                if let value { d.set(value, forKey: key) } else { d.removeObject(forKey: key) }
            }
            wheelTest()
        }
    }
}
