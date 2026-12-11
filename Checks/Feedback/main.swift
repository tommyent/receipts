import AppKit
import SwiftUI

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)  // off-screen check windows never show a Dock icon or take focus
    let defaults = UserDefaults.standard
    let domain = Bundle.main.bundleIdentifier!
    let original = defaults.persistentDomain(forName: domain)
    defer {
        if let original { defaults.setPersistentDomain(original, forName: domain) }
        else { defaults.removePersistentDomain(forName: domain) }
    }
    let model = ReceiptModel(demo: true, root: nil)
    guard let sound = model.registerSound else { fatalError("Bundled register.mp3 must decode") }
    defer { sound.stop() }
    assert(sound.duration > 0)
    model.soundEnabled = false
    model.completedOutput()
    assert(!sound.isPlaying, "Disabled feedback must stay silent")
    model.soundEnabled = true
    model.completedOutput()
    assert(sound.isPlaying, "Enabled feedback must start the supplied audio")
    model.soundEnabled = false
    assert(!sound.isPlaying, "Turning feedback off must stop playback")
    model.appearance = .dark
    assert(app.appearance?.name == .darkAqua)
    model.appearance = .light
    assert(app.appearance?.name == .aqua)
    model.appearance = .auto
    assert(app.appearance == nil, "Auto must follow the system appearance")
    let restored = ReceiptModel(demo: true, root: nil)
    assert(!restored.soundEnabled && restored.appearance == .auto, "Settings must persist")
    let all = model.receipt
    assert(all.itemCount == 7)
    assert(all.projects.flatMap(\.items).filter { !$0.named }.allSatisfy { $0.title == "Work session" && $0.details.contains("router.ts") })
    for source in WorkSource.allCases {
        model.sourceFilter = source
        let filtered = model.receipt
        assert(filtered.itemCount == all.projects.flatMap(\.items).filter { $0.source == source }.count)
        assert(filtered.projects.allSatisfy { !$0.items.isEmpty && $0.items.allSatisfy { $0.source == source } })
        assert(model.days(from: model.date, to: ReceiptDates.adding(1, to: model.date)).allSatisfy {
            $0.projects.flatMap(\.items).allSatisfy { $0.source == source }
        })
    }
    defaults.set("harbor-api", forKey: "hiddenProjects")
    let oldPreference = ReceiptModel(demo: true, root: nil)
    assert(oldPreference.receipt.itemCount == all.itemCount, "retired hidden-project preferences must no longer filter results")
    model.sourceFilter = nil
    assert(model.receipt.itemCount == all.itemCount, "All must restore every source")
    func subviews(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap { subviews(in: $0) } }
    func trackingRows(_ window: NSWindow) -> [ProjectHover.TrackingView] {
        subviews(in: window.contentView!).compactMap { $0 as? ProjectHover.TrackingView }
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }
    // The SwiftUI context menu a right-click on a row's header line would open.
    func contextMenu(_ window: NSWindow, _ row: NSView) -> [String] {
        let frame = row.convert(row.bounds, to: nil)
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: frame.minX + 20, y: frame.maxY - 7), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        return window.contentView?.menu(for: event)?.items.map(\.title) ?? []
    }
    // Hover: the real receipt and Dashboard, hosted off-screen with a scripted pointer. Like AppKit, move(to:) sends
    // enter/move/exit to rows whose visible-rect tracking area holds the pointer; scrolling under a still pointer sends
    // none, and a rebuilt area starts outside unless it was built with .assumeInside.
    final class PointerPanel: NSPanel {
        var pointer = NSPoint(x: -1e4, y: -1e4)
        override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    }
    func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    let hoverHome = FileManager.default.temporaryDirectory.appendingPathComponent("receipts-hover-\(UUID().uuidString)")
    let hoverRoot = hoverHome.appendingPathComponent(".claude/projects")
    try! FileManager.default.createDirectory(at: hoverRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: hoverHome) }
    // A Codex session in project-5 with two workers and a review, shown expanded: rows still hover and copy correctly.
    let codexDay = hoverHome.appendingPathComponent(".codex/sessions/2026/09/22")
    try! FileManager.default.createDirectory(at: codexDay, withIntermediateDirectories: true)
    for (id, minute, meta) in [("lead", 20, ["thread_source": "user"] as [String: Any]),
                               ("w1", 21, ["parent_thread_id": "lead", "source": ["subagent": ["thread_spawn": ["parent_thread_id": "lead"]]]] as [String: Any]),
                               ("w2", 22, ["parent_thread_id": "lead", "source": ["subagent": ["thread_spawn": ["parent_thread_id": "lead"]]]] as [String: Any]),
                               ("r1", 23, ["parent_thread_id": "lead", "thread_source": "guardian_review"] as [String: Any])] {
        var payload = meta; payload["id"] = id; payload["cwd"] = "/Work/project-5"
        let time = String(format: "2026-09-22T13:%02d:00Z", minute)
        try! [["type": "session_meta", "timestamp": time, "payload": payload],
              ["type": "response_item", "timestamp": time, "payload": ["type": "message", "role": "user", "content": [["text": "Work"]]]]]
            .map { String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }.joined(separator: "\n")
            .write(to: codexDay.appendingPathComponent("\(id).jsonl"), atomically: true, encoding: .utf8)
    }
    for index in 0..<15 {  // twelve projects on Sep 22, three the day before
        let (day, name) = index < 12 ? ("22", "project-\(index)") : ("21", "earlier-\(index)")
        let lines = (0..<(index % 3 == 0 ? 3 : 2)).flatMap { task -> [[String: Any]] in
            let session = "s\(index)-\(task)", time = String(format: "2026-09-\(day)T13:%02d:00Z", index * 3 + task)
            return [["type": "user", "timestamp": time, "cwd": "/Work/\(name)", "sessionId": session, "message": ["content": "Work"]],
                    ["type": "ai-title", "aiTitle": "Task \(task) of \(name)", "sessionId": session]]
        }
        try! lines.map { String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }.joined(separator: "\n")
            .write(to: hoverRoot.appendingPathComponent("p\(index).jsonl"), atomically: true, encoding: .utf8)
    }
    let hoverModel = ReceiptModel(demo: false, root: nil, home: hoverHome)
    hoverModel.date = ReceiptDates.parse("2026-09-22")!
    hoverModel.refresh(); while hoverModel.loading { spin(0.02) }
    assert(hoverModel.receipt.projects.count == 12)
    let lead = hoverModel.receipt.projects.first { $0.id == "/Work/project-5" }!.groups.first { !$0.children.isEmpty }!
    assert(lead.id == "Codex:lead" && lead.summary == "2 subagents · 1 review")
    hoverModel.expansion(lead, on: hoverModel.receipt).wrappedValue = true
    assert(hoverModel.expanded == ["2026-09-22|Codex:lead"], "expansion is kept per day and session")
    for (name, view, size) in [("receipt", AnyView(ReceiptView(model: hoverModel, onHide: {}, onHeight: { _ in })), NSSize(width: 428, height: 520)),
                               ("Dashboard", AnyView(DashboardView(model: hoverModel)), NSSize(width: 840, height: 640))] {
        let panel = PointerPanel(contentRect: NSRect(origin: NSPoint(x: -6000, y: 200), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: view); panel.orderFrontRegardless(); spin(0.5)
        let rows = trackingRows(panel)
        assert(rows.count == 12, "\(name): one hover view per project row")
        let relay = ProjectHover.PointerRelay.relay(for: panel)!
        assert(rows.allSatisfy { $0.trackingAreas.isEmpty } && panel.contentView!.trackingAreas.filter { $0.owner === relay }.count == 1,
            "\(name): one tracking area for the whole window; rows have none")
        // Like AppKit: the window's area reports each pointer move over the window, and nil once the pointer leaves it.
        func move(to point: NSPoint) {
            panel.pointer = point
            let content = panel.contentView!
            relay.pointer(at: content.bounds.contains(content.convert(point, from: nil)) ? point : nil)
            spin(0.05)
        }
        func lit() -> [Int] { rows.indices.filter { rows[$0].hovered } }
        // Exactly the row whose visible part holds the pointer is lit.
        func litMatchesPointer(_ when: String) {
            let pointer = relay.location ?? NSPoint(x: -1e4, y: -1e4)  // current window coordinates of the still pointer
            let under = rows.indices.filter { !rows[$0].visibleRect.isEmpty && rows[$0].visibleRect.contains(rows[$0].convert(pointer, from: nil)) }
            assert(lit() == under && under.count <= 1, "\(name) \(when): rows \(lit()) lit, pointer over \(under)")
        }
        func center(_ row: ProjectHover.TrackingView) -> NSPoint {
            let frame = row.convert(row.bounds, to: nil); return NSPoint(x: frame.midX, y: frame.midY)
        }
        for target in [0, rows.count / 2, rows.count - 1] {
            rows[target].scrollToVisible(rows[target].bounds); spin(0.2)
            // The whole height of the row lights it, not just one band: its top and bottom edges as well as its middle.
            let frame = rows[target].convert(rows[target].visibleRect, to: nil)
            for y in [frame.maxY - 1, frame.midY, frame.minY + 1] {
                move(to: NSPoint(x: frame.midX, y: y))
                assert(lit() == [target], "\(name): pointer at y \(y) on row \(target) lit rows \(lit())")
            }
            let project = hoverModel.receipt.projects[target].name
            assert(contextMenu(panel, rows[target]) == ["Copy \(project)"], "\(name): row \(target) offers Copy \(project)")
        }
        // Scroll the next row under a still pointer: it lights, and the row that left goes dark.
        let resting = rows.count / 2, next = resting + 1
        rows[resting].scrollToVisible(rows[resting].bounds); spin(0.2)
        move(to: center(rows[resting])); assert(lit() == [resting])
        let clip = rows[0].enclosingScrollView!.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + center(rows[resting]).y - center(rows[next]).y))
        clip.enclosingScrollView?.reflectScrolledClipView(clip); spin(0.3)
        assert(rows[next].convert(rows[next].bounds, to: nil).contains(panel.pointer), "\(name): scrolling must bring the next row under the pointer")
        assert(lit() == [next], "\(name): after scrolling under a still pointer, rows \(lit()) are lit instead of [\(next)]")
        // Then hand off to another visible row: the row lit by the scroll must go dark.
        let other = rows.indices.first { $0 != next && rows[$0].visibleRect.contains(NSPoint(x: rows[$0].bounds.midX, y: rows[$0].bounds.midY)) }!
        move(to: center(rows[other]))
        assert(lit() == [other], "\(name): moving off a row that scrolled under the pointer left rows \(lit()) lit instead of [\(other)]")
        // Close and reopen the group under a still pointer resting on a row below it: rows move, the lit row follows the pointer.
        rows[0].scrollToVisible(rows[0].bounds); spin(0.2)
        move(to: center(rows[1])); litMatchesPointer("resting below the group")
        let open = hoverModel.expanded
        hoverModel.expanded = []; spin(0.3); litMatchesPointer("with the group closed under a still pointer")
        hoverModel.expanded = open; spin(0.3); litMatchesPointer("with the group reopened under a still pointer")
        // The receipt grows by moving its origin down. A still pointer keeps its screen position, so its window coordinates
        // change without any pointer event, and the lit row must follow it.
        let bottom = rows.indices.last { !rows[$0].visibleRect.isEmpty }!
        rows[bottom].scrollToVisible(rows[bottom].bounds); spin(0.2)
        move(to: center(rows[bottom])); litMatchesPointer("resting on the bottom row")
        let before = relay.location!
        var grown = panel.frame; grown.origin.y -= 80; grown.size.height += 80
        panel.setFrame(grown, display: true); spin(0.4)
        assert(relay.location!.y == before.y + 80, "\(name): a still pointer's window position follows the window")
        litMatchesPointer("after the window grows downward under a still pointer")
        move(to: NSPoint(x: -1e4, y: -1e4))
        assert(lit().isEmpty, "\(name): no row stays lit once the pointer leaves the panel")
        panel.orderOut(nil)
    }
    print("Receipts hover checks passed: real receipt and Dashboard rows at the top, middle, and end, and rows scrolled under a still pointer.")

    // Dashboard: newest day first, and at the minimum size the project list gets the window's height in every period.
    let dashboard = NSPanel(contentRect: NSRect(x: -6000, y: 200, width: 840, height: 640), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    dashboard.contentView = NSHostingView(rootView: DashboardView(model: hoverModel)); dashboard.orderFrontRegardless(); spin(0.5)
    let periods = subviews(in: dashboard.contentView!).compactMap { $0 as? NSSegmentedControl }.first!
    func choose(_ period: Int) { periods.selectedSegment = period; periods.sendAction(periods.action, to: periods.target); spin(0.4) }
    choose(1)
    let week = trackingRows(dashboard)
    assert(week.count == 15)
    week[0].scrollToVisible(week[0].bounds); spin(0.2)
    assert(contextMenu(dashboard, week[0]).first?.hasPrefix("Copy project-") == true, "the newest day is listed first")
    week[14].scrollToVisible(week[14].bounds); spin(0.2)
    assert(contextMenu(dashboard, week[14]).first?.hasPrefix("Copy earlier-") == true, "the oldest day is listed last")
    dashboard.setContentSize(NSSize(width: 780, height: 580)); spin(0.3)
    for period in [0, 1, 2, 1, 0] {
        choose(period)
        let viewport = trackingRows(dashboard)[0].enclosingScrollView!.contentView.bounds.height
        assert(viewport > 400, "period \(period): the project list is only \(viewport) pt tall")
        let picker = periods.convert(periods.bounds, to: nil)
        assert(picker.minX >= 24 && picker.maxX <= 780, "period \(period): the period picker overflows to \(picker)")
    }
    dashboard.orderOut(nil)
    print("Receipts Dashboard checks passed: newest day first, context menus, list height at the minimum size, and the period picker.")

    // The panel stays on screen: tall content or a low saved origin moves it up; otherwise its top edge stays put.
    let screen = NSRect(x: 0, y: 25, width: 1512, height: 1107)
    let tall = ReceiptDelegate.fit(NSRect(x: 1060, y: -433, width: 428, height: 1033), in: screen)
    assert(screen.contains(tall) && tall.size == NSSize(width: 428, height: 1033) && tall.minY == screen.minY, "\(tall)")
    let low = ReceiptDelegate.fit(NSRect(x: 1400, y: -200, width: 428, height: 500), in: screen)
    assert(screen.contains(low) && low.minY == screen.minY && low.maxX == screen.maxX)
    let fits = NSRect(x: 1060, y: 300, width: 428, height: 600)
    assert(ReceiptDelegate.fit(fits, in: screen) == fits, "a panel that fits keeps its place")
    assert(screen.contains(ReceiptDelegate.fit(NSRect(x: 0, y: 0, width: 428, height: 2000), in: screen)))
    // Esc and ⌘W hide the borderless receipt panel; Close is enabled for it.
    let receiptPanel = ReceiptPanel(contentRect: NSRect(x: -6000, y: 200, width: 100, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    assert(receiptPanel.validateMenuItem(NSMenuItem(title: "Close window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")))
    receiptPanel.orderFrontRegardless(); receiptPanel.performClose(nil); assert(!receiptPanel.isVisible, "⌘W hides the receipt")
    receiptPanel.orderFrontRegardless(); receiptPanel.cancelOperation(nil); assert(!receiptPanel.isVisible, "Esc hides the receipt")
    // Contrast: small text needs 4.5:1 on the paper in both appearances.
    func luminance(_ color: Color) -> Double {
        let rgb = NSColor(color).usingColorSpace(.sRGB)!
        func linear(_ c: CGFloat) -> Double { c <= 0.04045 ? Double(c) / 12.92 : pow((Double(c) + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }
    for palette in [PaperPalette(dark: false), PaperPalette(dark: true)] {
        for (role, color) in [("ink", palette.ink), ("faint", palette.faint), ("accent", palette.accent)] {
            let (a, b) = (luminance(color), luminance(palette.paper))
            let ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
            assert(ratio >= 4.5, "\(palette.dark ? "dark" : "light") \(role) contrast is \(ratio)")
        }
    }
    print("Receipts panel checks passed: on-screen frames, Esc and ⌘W, and text contrast.")

    // Exports wait for the first scan, then stay available while later refreshes run.
    let historyRoot = FileManager.default.temporaryDirectory.appendingPathComponent("receipts-feedback-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: historyRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: historyRoot) }
    let line: [String: Any] = ["type": "user", "timestamp": "2026-09-22T13:00:00Z", "cwd": "/Work/feedback", "sessionId": "s", "message": ["content": "Work"]]
    try! JSONSerialization.data(withJSONObject: line).write(to: historyRoot.appendingPathComponent("s.jsonl"))
    let scanning = ReceiptModel(demo: false, root: historyRoot), menus = ReceiptDelegate(model: scanning)
    scanning.date = ReceiptDates.parse("2026-09-22")!
    let copyItem = NSMenuItem(title: "Copy day", action: #selector(ReceiptDelegate.copyDay), keyEquivalent: "")
    let refreshItem = NSMenuItem(title: "Refresh", action: #selector(ReceiptDelegate.refresh), keyEquivalent: "")
    @MainActor func waitForScan() { while scanning.loading { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
    scanning.refresh()
    assert(scanning.reading && !menus.validateMenuItem(copyItem) && menus.validateMenuItem(refreshItem), "exports are greyed out during the first scan")
    waitForScan()
    scanning.refresh()
    assert(scanning.loading && !scanning.reading && menus.validateMenuItem(copyItem), "later refreshes must not block exports")
    waitForScan()
    let (statusMenu, mainMenu) = menus.menus()
    assert(statusMenu.items.allSatisfy { $0.isSeparatorItem || $0.action == nil || $0.target === menus && menus.validateMenuItem($0) }, "no action is stuck disabled")
    assert(statusMenu.items.contains { $0.toolTip == ExportPrivacy.notice }, "menu exports disclose private metadata")
    assert(mainMenu.items[0].submenu?.items.contains { $0.action == #selector(NSWindow.performClose(_:)) && $0.keyEquivalent == "w" } == true)
    // With every window hidden, opening the status menu still refreshes history before an export.
    assert(!scanning.loading && statusMenu.delegate === menus)
    statusMenu.delegate?.menuWillOpen?(statusMenu)
    assert(scanning.loading, "opening the status menu starts a refresh")
    waitForScan()
    scanning.date = ReceiptDates.parse("2026-09-21")!
    assert(!menus.validateMenuItem(copyItem) && menus.validateMenuItem(refreshItem), "a day with nothing on it has nothing to export")
    // Midnight moves a receipt showing the old day to the new one without showing it; hidden windows are not refreshed.
    menus.observedDay = scanning.date
    menus.tick()
    assert(scanning.date == ReceiptDates.day(Date()) && menus.observedDay == scanning.date && !scanning.loading)
    scanning.date = ReceiptDates.parse("2026-09-22")!
    // Filtered exports say which source they hold.
    assert(scanning.fileName([scanning.receipt]) == "Receipts-2026-09-22.pdf")
    assert(scanning.fileName(scanning.days(from: ReceiptDates.parse("2026-09-01")!, to: scanning.date)) == "Receipts-2026-09-01-2026-09-22.pdf")
    scanning.sourceFilter = .claude
    assert(scanning.fileName([scanning.receipt]) == "Receipts-2026-09-22-Claude-Code.pdf" && scanning.receipt.text().hasPrefix("Tue, Sep 22 2026 · Claude Code only"))
    scanning.sourceFilter = nil
    print("Receipts export availability checks passed: first scan, later refreshes, empty days, menus, refresh on opening the status menu, midnight, and filtered file names.")

    // Warnings show under All and under the source they concern.
    let unreadable = historyRoot.appendingPathComponent("unreadable.jsonl")
    try! Data("{}\n".utf8).write(to: unreadable)
    try! FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
    scanning.refresh(); waitForScan()
    try! FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path)
    assert(scanning.visibleWarnings == ["Could not read Claude Code: unreadable.jsonl"], "\(scanning.warnings)")
    scanning.sourceFilter = .codex; assert(scanning.visibleWarnings.isEmpty)
    scanning.sourceFilter = .claude; assert(scanning.visibleWarnings.count == 1)
    scanning.sourceFilter = nil
    try! FileManager.default.removeItem(at: unreadable)
    // A time-zone change re-reads history into the new zone's days: 13:00 UTC on Sep 22 is Sep 23 on Kiritimati (UTC+14).
    let zone = NSTimeZone.default
    @MainActor func changeZone(_ next: TimeZone) {
        NSTimeZone.default = next; NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        spin(0.1); waitForScan()
    }
    changeZone(TimeZone(identifier: "Pacific/Kiritimati")!)
    assert(scanning.receipt(on: ReceiptDates.parse("2026-09-23")!).itemCount == 1 && scanning.receipt(on: ReceiptDates.parse("2026-09-22")!).itemCount == 0)
    changeZone(zone)
    assert(scanning.receipt(on: ReceiptDates.parse("2026-09-22")!).itemCount == 1)
    print("Receipts warning and time-zone checks passed: per-source warnings and re-reading history after a time-zone change.")
    print("Receipts settings checks passed: audio on/off, stopping playback, appearance, persistence, and source filters.")
}
