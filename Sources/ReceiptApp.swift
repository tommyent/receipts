import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PDFKit

private final class PrintPrivacy: NSViewController, NSPrintPanelAccessorizing {
    func localizedSummaryItems() -> [[NSPrintPanel.AccessorySummaryKey: String]] {
        [[.itemName: "Export privacy", .itemDescription: ExportPrivacy.printNotice]]
    }
}

enum ReceiptAppearance: String, CaseIterable, Identifiable {
    case auto, light, dark
    var id: String { rawValue }
    var native: NSAppearance? {
        switch self { case .auto: return nil; case .light: return NSAppearance(named: .aqua); case .dark: return NSAppearance(named: .darkAqua) }
    }
}

@MainActor
final class ReceiptModel: ObservableObject {
    @Published var date = ReceiptDates.day(Date())
    @Published private(set) var history: [Date: DayReceipt] = [:]
    @Published private(set) var loading = false
    @Published private(set) var warnings: [String] = []
    @Published private(set) var folderExists = true
    @Published var copied: String?
    @Published var saved: String?
    @Published var sourceFilter: WorkSource?
    /// Open agent-session groups, by day and top-level session, so opening Tuesday's group leaves Wednesday's closed.
    /// In memory only; groups start collapsed.
    @Published var expanded: Set<String> = []
    func groupKey(_ group: SessionGroup, on day: DayReceipt) -> String { ReceiptDates.iso(day.date) + "|" + group.id }
    func expansion(_ group: SessionGroup, on day: DayReceipt) -> Binding<Bool> {
        let key = groupKey(group, on: day)
        return Binding(get: { self.expanded.contains(key) }, set: { if $0 { self.expanded.insert(key) } else { self.expanded.remove(key) } })
    }
    @Published var soundEnabled = UserDefaults.standard.object(forKey: "registerSoundEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(soundEnabled, forKey: "registerSoundEnabled")
            if !soundEnabled { registerSound?.stop() }
        }
    }
    @Published var appearance = ReceiptAppearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "auto") ?? .auto {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "appearance"); NSApp.appearance = appearance.native }
    }
    private(set) var registerSound = Bundle.main.url(forResource: "register", withExtension: "mp3")
        .flatMap { NSSound(contentsOf: $0, byReference: false) }
    let demo: Bool
    private let store: TranscriptStore
    private let worker = DispatchQueue(label: "receipt.transcripts", qos: .userInitiated)

    /// `home` stands in for the account's home folder in checks.
    init(demo: Bool, root: URL?, home: URL? = nil) {
        // Only the app's own all-sources history persists parsed summaries; demo, --history and check runs stay in memory.
        self.demo = demo
        store = TranscriptStore(root: root, home: home ?? FileManager.default.homeDirectoryForCurrentUser,
            cacheURL: demo || root != nil || home != nil ? nil : TranscriptStore.appCacheURL)
        NSApp.appearance = appearance.native
        // Parsed days were bucketed in the old zone; re-read everything in the new one.
        NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.worker.async { [store = self.store] in store.forgetParsedFiles() }
                self.refresh()
            }
        }
    }
    func completedOutput() {
        guard soundEnabled else { return }
        registerSound?.stop(); registerSound?.play()
    }
    /// Exports wait for the first scan only; later refreshes keep the last completed snapshot usable.
    var reading: Bool { loading && history.isEmpty }
    var receipt: DayReceipt { receipt(on: date) }
    func receipt(on date: Date) -> DayReceipt {
        var result = demo ? DayReceipt.demo(date: date) : history[ReceiptDates.day(date)] ?? DayReceipt(date: date, projects: [])
        if let sourceFilter {
            for index in result.projects.indices {
                result.projects[index].items.removeAll { $0.source != sourceFilter }
            }
            result.projects.removeAll { $0.items.isEmpty }
            result.filter = sourceFilter
        }
        return result
    }
    /// Warnings about the selected source only; All shows every warning.
    var visibleWarnings: [String] { sourceFilter.map { source in warnings.filter { $0.contains(source.rawValue) } } ?? warnings }
    func days(from: Date, to: Date) -> [DayReceipt] {
        var date = ReceiptDates.day(from), result: [DayReceipt] = []
        while date <= ReceiptDates.day(to) { result.append(receipt(on: date)); date = ReceiptDates.adding(1, to: date) }
        return result
    }
    func refresh() {
        guard !loading else { return }
        if demo { return }
        loading = true
        worker.async(execute: DispatchWorkItem { [weak self, store] in
            store.scan()
            let history = store.receipts, warnings = store.warnings, exists = store.folderExists
            DispatchQueue.main.async { [weak self] in
                self?.history = history; self?.warnings = warnings; self?.folderExists = exists; self?.loading = false
            }
        })
    }
    func step(_ amount: Int) { date = min(ReceiptDates.adding(amount, to: date), ReceiptDates.day(Date())) }
    func today() { date = ReceiptDates.day(Date()) }
    func copyID(_ project: ReceiptProject, on day: DayReceipt) -> String { ReceiptDates.iso(day.date) + ":" + project.id }
    func copy(_ project: ReceiptProject, on day: DayReceipt, markdown: Bool = false) {
        copy(day.text(markdown: markdown, projectID: project.id), id: copyID(project, on: day))
    }
    func copy(_ text: String, id: String) {
        guard !reading else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(text, forType: .string) {
            copied = id; completedOutput()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                if self?.copied == id { self?.copied = nil }
            }
        }
    }
    func save(_ days: [DayReceipt], id: String) {
        guard !reading else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]; panel.canCreateDirectories = true
        panel.title = "Save Receipts"; panel.prompt = "Save"
        panel.message = ExportPrivacy.notice
        panel.nameFieldStringValue = fileName(days)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ReceiptPDF.save(days, to: url)
            saved = id; completedOutput()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                if self?.saved == id { self?.saved = nil }
            }
        } catch {
            let alert = NSAlert(); alert.messageText = "Could not save the PDF"
            alert.informativeText = error.localizedDescription; alert.runModal()
        }
    }
    /// Receipts-2026-09-22.pdf, Receipts-2026-09-01-2026-09-22.pdf, or Receipts-2026-09-22-Codex.pdf under a source filter.
    func fileName(_ days: [DayReceipt]) -> String {
        let first = days.first.map { ReceiptDates.iso($0.date) } ?? ReceiptDates.iso(date)
        let last = days.last.map { ReceiptDates.iso($0.date) } ?? first
        let source = days.first?.filter.map { "-" + $0.rawValue.replacingOccurrences(of: " ", with: "-") } ?? ""
        return "Receipts-" + first + (first == last ? "" : "-" + last) + source + ".pdf"
    }
    func printReceipt(_ days: [DayReceipt]) {
        guard !reading else { return }
        do {
            try ReceiptTemporary.withDirectory("receipts-print-") { directory in
            let url = directory.appendingPathComponent("Receipt.pdf")
            try ReceiptPDF.save(days, to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            guard let document = PDFDocument(url: url),
                let operation = document.printOperation(for: NSPrintInfo.shared, scalingMode: .pageScaleToFit, autoRotate: true) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let privacy = PrintPrivacy()
            privacy.title = "Export privacy"
            let label = NSTextField(wrappingLabelWithString: ExportPrivacy.printNotice)
            label.frame = NSRect(x: 12, y: 12, width: 340, height: 90)
            privacy.view = NSView(frame: NSRect(x: 0, y: 0, width: 364, height: 114))
            privacy.view.addSubview(label)
            operation.printPanel.addAccessoryController(privacy)
            NSApp.activate(ignoringOtherApps: true)
            if operation.run() { completedOutput() }
            }
        } catch {
            let alert = NSAlert(); alert.messageText = "Could not print the receipt"
            alert.informativeText = error.localizedDescription; alert.runModal()
        }
    }

}

// Small text needs 4.5:1: faint is 4.61:1 on light paper and 5.11:1 on dark; accent is 5.04:1 light and 5.07:1 dark.
struct PaperPalette {
    let dark: Bool
    var paper: Color { dark ? Color(white: 0.12) : Color(red: 0.97, green: 0.97, blue: 0.955) }
    var ink: Color { dark ? Color(white: 0.88) : Color(white: 0.12) }
    var faint: Color { dark ? Color(white: 0.56) : Color(white: 0.44) }
    var rule: Color { dark ? Color(white: 0.28) : Color(white: 0.84) }
    var accent: Color { dark ? Color(red: 0.86, green: 0.44, blue: 0.26) : Color(red: 0.71, green: 0.28, blue: 0.10) }
}

private struct TornPaper: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let count = max(1, Int(rect.width / 20)), width = rect.width / CGFloat(count)
        path.move(to: CGPoint(x: 0, y: 5))
        for i in 0..<count {
            path.addLine(to: CGPoint(x: CGFloat(i) * width + width / 2, y: 0))
            path.addLine(to: CGPoint(x: CGFloat(i + 1) * width, y: 5))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 5))
        for i in (0..<count).reversed() {
            path.addLine(to: CGPoint(x: CGFloat(i) * width + width / 2, y: rect.maxY))
            path.addLine(to: CGPoint(x: CGFloat(i) * width, y: rect.maxY - 5))
        }
        path.closeSubpath()
        return path
    }
}

private struct Dots: View {
    var color: Color
    var body: some View {
        GeometryReader { geometry in
            Path { path in
                path.move(to: CGPoint(x: 0, y: 4)); path.addLine(to: CGPoint(x: geometry.size.width, y: 4))
            }.stroke(color, style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
        }.frame(height: 8).accessibilityHidden(true)
    }
}

private struct ActivityStrip: View {
    var activity: Activity
    var from: Date
    var to: Date
    var color: Color
    var body: some View {
        VStack(spacing: 3) {
            GeometryReader { geometry in
                Path { path in
                    let width = geometry.size.width / 24, maximum = max(1, activity.hours.max() ?? 1)
                    for hour in 0..<24 {
                        let bars = activity.hours[hour] == 0 ? 1 : min(5, activity.hours[hour])
                        let height = activity.hours[hour] == 0 ? 4 : 8 + 18 * CGFloat(activity.hours[hour]) / CGFloat(maximum)
                        for bar in 0..<bars {
                            let x = CGFloat(hour) * width + 3 + CGFloat(bar) * 2
                            path.move(to: CGPoint(x: x, y: 26 - height)); path.addLine(to: CGPoint(x: x, y: 26))
                        }
                    }
                }.stroke(color.opacity(0.65), lineWidth: 1.5).accessibilityHidden(true)
                HStack(spacing: 0) {
                    ForEach(0..<24, id: \.self) { hour in
                        Color.primary.opacity(0.001).frame(maxWidth: .infinity).contentShape(Rectangle())
                            .help(activity.hourSummary(hour, from: from, to: to))
                            .accessibilityElement().accessibilityLabel(activity.hourSummary(hour, from: from, to: to))
                    }
                }
            }.frame(height: 28)
            HStack {
                ForEach([0, 6, 12, 18, 23], id: \.self) { hour in
                    Text(String(format: "%02d:00", hour))
                    if hour != 23 { Spacer() }
                }
            }.font(.system(size: 8, design: .monospaced)).foregroundColor(color.opacity(0.65)).accessibilityHidden(true)
        }.accessibilityElement(children: .contain).accessibilityLabel("Requests and tool calls by hour")
    }
}

private struct SourceIcon: View {
    let source: WorkSource
    private static let images: [WorkSource: NSImage] = Dictionary(uniqueKeysWithValues: WorkSource.allCases.compactMap { source in
        guard let url = Bundle.main.url(forResource: source.icon, withExtension: "svg"),
            let svg = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        // CoreSVG needs spaces between compact SVG arc flags.
        let normalized = svg.replacingOccurrences(of: " 0 01", with: " 0 0 1 ").replacingOccurrences(of: " 0 00", with: " 0 0 0 ")
        guard let image = NSImage(data: Data(normalized.utf8)) else { return nil }
        image.size = NSSize(width: 24, height: 24); image.isTemplate = true
        return (source, image)
    })
    var body: some View {
        Group {
            if let image = Self.images[source] { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: "terminal").resizable().scaledToFit() }
        }.frame(width: 13, height: 13).accessibilityLabel(source.rawValue).help(source.rawValue)
    }
}

private struct SourceFilters: View {
    @ObservedObject var model: ReceiptModel
    private let sources: [WorkSource?] = [nil, .codex, .grok, .antigravity, .claude]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(sources.indices, id: \.self) { index in
                let source = sources[index]
                let name = source == .claude ? "Claude" : source?.rawValue ?? "All"
                let selected = model.sourceFilter == source
                Button {
                    model.sourceFilter = source; model.copied = nil; model.saved = nil
                } label: {
                    HStack(spacing: 3) {
                        if let source { SourceIcon(source: source).accessibilityHidden(true) }
                        Text(name).fixedSize()
                    }.padding(.horizontal, 6).padding(.vertical, 5)
                        .background(Color.primary.opacity(selected ? 0.1 : 0)).cornerRadius(5).contentShape(Rectangle())
                }.buttonStyle(.plain).font(.system(size: 10, weight: selected ? .semibold : .regular))
                    .accessibilityLabel(name == "All" ? "All sources" : name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(source.map { "Show \($0.rawValue) activity" } ?? "Show all sources")
            }
            Spacer(minLength: 0)
        }.accessibilityElement(children: .contain).accessibilityLabel("Source filter")
    }
}

struct ProjectHover: NSViewRepresentable {
    var changed: (Bool) -> Void
    func makeNSView(context: Context) -> TrackingView { TrackingView() }
    func updateNSView(_ view: TrackingView, context: Context) { view.changed = changed }

    /// The pointer's position over one window, from a single tracking area on the window's content view, which never
    /// scrolls or clips. Per-row areas inside SwiftUI's scroll view proved unreliable on real pointers: for rows that
    /// scrolled in from below, AppKit kept a sliver along their top edge, whether it sized the area (.inVisibleRect) or
    /// was given the row's exact visible rect, so the lowest projects lit only there.
    final class PointerRelay: NSResponder {
        static let moved = Notification.Name("ReceiptsPointerMoved")
        private weak var window: NSWindow?
        private weak var host: NSView?
        /// Screen coordinates while the pointer is over the window; nil once it leaves. Screen, not window, coordinates:
        /// the receipt grows by moving its origin down, which changes a still pointer's window coordinates.
        private var screenLocation: NSPoint?
        /// The pointer in the window's current coordinates.
        var location: NSPoint? { screenLocation.flatMap { point in window?.convertPoint(fromScreen: point) } }
        private static var key = 0
        static func relay(for window: NSWindow) -> PointerRelay? {
            guard let content = window.contentView else { return nil }
            let relay = objc_getAssociatedObject(window, &key) as? PointerRelay ?? PointerRelay()
            relay.window = window
            objc_setAssociatedObject(window, &key, relay, .OBJC_ASSOCIATION_RETAIN)  // a tracking area does not retain its owner
            if relay.host !== content {
                relay.host?.trackingAreas.filter { $0.owner === relay }.forEach { relay.host?.removeTrackingArea($0) }
                content.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways,
                    .inVisibleRect, .enabledDuringMouseDrag], owner: relay, userInfo: nil))
                relay.host = content
            }
            return relay
        }
        /// `location` in window coordinates, as events report it.
        func pointer(at location: NSPoint?) {
            screenLocation = location.flatMap { point in window?.convertPoint(toScreen: point) }
            NotificationCenter.default.post(name: Self.moved, object: window)
        }
        override func mouseEntered(with event: NSEvent) { pointer(at: event.locationInWindow) }
        override func mouseMoved(with event: NSEvent) { pointer(at: event.locationInWindow) }
        override func mouseExited(with event: NSEvent) { pointer(at: nil) }
    }

    /// Each project row is lit exactly when the pointer is over the part of the row that shows now.
    final class TrackingView: NSView {
        var changed: (Bool) -> Void = { _ in }
        private(set) var hovered = false
        private weak var relay: PointerRelay?
        override init(frame: NSRect) {
            super.init(frame: frame)
            // Unclipped views (the macOS 14+ default) report the whole scroll viewport as visibleRect, so every row claimed the pointer.
            clipsToBounds = true
        }
        required init?(coder: NSCoder) { fatalError() }
        @objc private func refresh() {
            let inside = relay?.location.map { !visibleRect.isEmpty && visibleRect.contains(convert($0, from: nil)) } ?? false
            guard hovered != inside else { return }
            hovered = inside; changed(inside)
        }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); observe() }
        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); observe() }
        // Besides pointer moves, re-check whenever the row can move under a still pointer: scrolling, the window moving or
        // resizing, and a group opening or closing above, which moves the row by moving SwiftUI's host view, not this view.
        private func observe() {
            NotificationCenter.default.removeObserver(self)
            relay = window.flatMap(PointerRelay.relay(for:))
            var watched: [(AnyObject?, Notification.Name)] = [(window, PointerRelay.moved), (window, NSWindow.didMoveNotification),
                (window, NSWindow.didResizeNotification), (superview, NSView.frameDidChangeNotification)]
            if let clip = enclosingScrollView?.contentView { watched += [(clip, NSView.boundsDidChangeNotification), (clip, NSView.frameDidChangeNotification)] }
            for (object, name) in watched where object != nil {
                NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: object)
            }
            refresh()
        }
        override func layout() { super.layout(); refresh() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private struct HoverProject<Content: View>: View {
    @State private var hovered = false
    @ViewBuilder var content: (Bool) -> Content
    var body: some View { content(hovered).background(ProjectHover { hovered = $0 }) }
}

private struct ProjectCopyButton: View {
    @ObservedObject var model: ReceiptModel
    let project: ReceiptProject
    let day: DayReceipt
    let hovered: Bool
    var color: Color = .secondary
    var markdown = false
    @FocusState private var focused: Bool
    private var copied: Bool { model.copied == model.copyID(project, on: day) }
    var body: some View {
        Button { model.copy(project, on: day, markdown: markdown) } label: {
            Image(systemName: copied ? "checkmark" : "square.on.square")
                .font(.system(size: 11)).frame(width: 22, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).focused($focused)
            .foregroundColor(hovered || focused || copied ? color : .clear)
            .accessibilityHidden(false).accessibilityLabel(copied ? "Copied \(project.name)" : "Copy every \(project.name) session for \(ReceiptDates.label(day.date))")
            .help("Copy every \(project.name) session, including collapsed ones. " + ExportPrivacy.notice).disabled(model.reading)
    }
}

private struct ReceiptHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}

struct ReceiptView: View {
    @ObservedObject var model: ReceiptModel
    var onHide: () -> Void
    var onHeight: (CGFloat) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var choosingDate = false
    @State private var revealed = false
    private var palette: PaperPalette { PaperPalette(dark: scheme == .dark) }

    private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 22, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundColor(palette.faint).accessibilityLabel(label).help(label)
    }
    // The accent dot marks a titled session that no agent started; an agent session says its role in words below the title.
    private func itemRow(_ item: WorkItem) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Circle().fill(item.named && item.role == nil ? palette.accent : palette.faint.opacity(0.65))
                .frame(width: 5, height: 5).padding(.top, 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).foregroundColor(item.named ? palette.ink : palette.faint)
                    .fixedSize(horizontal: false, vertical: true)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.system(size: 10, design: .monospaced)).foregroundColor(palette.faint).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            SourceIcon(source: item.source).foregroundColor(palette.faint)
            Text(ReceiptDates.formatter("HH:mm").string(from: item.start)).font(.system(size: 9, design: .monospaced))
                .foregroundColor(palette.faint).frame(width: 38, alignment: .trailing)
        }.help(item.details)
    }
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("RECEIPTS").font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(2)
                    if model.demo { Text("DEMO").font(.system(size: 9, design: .monospaced)).foregroundColor(palette.faint) }
                    Spacer()
                    icon("xmark", "Close", action: onHide)
                }
                SourceFilters(model: model)
                HStack(spacing: 5) {
                    Button { choosingDate.toggle() } label: {
                        Text(ReceiptDates.label(model.date)).font(.system(size: 17, weight: .semibold, design: .monospaced))
                    }.buttonStyle(.plain).accessibilityLabel("Choose receipt date").accessibilityValue(ReceiptDates.label(model.date))
                    .popover(isPresented: $choosingDate) {
                        VStack {
                            DatePicker("Receipt date", selection: $model.date, in: ...Date(), displayedComponents: .date)
                                .datePickerStyle(.graphical)
                            Button("Today") { model.today(); choosingDate = false }
                        }.padding().frame(width: 300)
                    }
                    Spacer(minLength: 0)
                    icon("chevron.left", "Previous day") { model.step(-1) }
                    icon("chevron.right", "Next day") { model.step(1) }
                        .disabled(model.date >= ReceiptDates.day(Date()))
                    icon("arrow.clockwise", "Refresh receipt") { model.refresh() }.disabled(model.loading)
                }
                Rectangle().fill(palette.rule).frame(height: 0.5)
            }.padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 16)
                .background(GeometryReader { Color.clear.preference(key: ReceiptHeight.self, value: $0.size.height) })

            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    if model.loading && model.history.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text("Loading history…") }
                            .foregroundColor(palette.faint).padding(.vertical, 20)
                    } else if model.receipt.projects.isEmpty {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(model.folderExists ? (model.sourceFilter.map { "No \($0.rawValue) activity" } ?? "No activity yet") : "No local history found").fontWeight(.semibold)
                            Text(model.folderExists ? (model.sourceFilter == nil ? "No sessions on this day." : "Try All sources, or choose another day.") : "Work in Claude Code, Codex, Antigravity, or Grok to see your day here.")
                                .foregroundColor(palette.faint).font(.system(size: 12, design: .monospaced))
                            if model.date != ReceiptDates.day(Date()) { Button("Back to today") { model.today() }.buttonStyle(.plain) }
                        }.padding(.vertical, 22)
                    }
                    ForEach(model.receipt.projects) { project in
                        HoverProject { hovered in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Text(project.name).font(.system(size: 11, weight: .bold, design: .monospaced))
                                    Dots(color: palette.faint)
                                    if project.items.count > 1 { Text("×\(project.items.count)").font(.system(size: 10, design: .monospaced)).foregroundColor(palette.faint) }
                                    ProjectCopyButton(model: model, project: project, day: model.receipt,
                                        hovered: hovered, color: palette.faint)
                                }.contextMenu { Button("Copy \(project.name)") { model.copy(project, on: model.receipt) } }
                                ForEach(project.groups) { group in
                                    itemRow(group.root)
                                    if !group.children.isEmpty {
                                        DisclosureGroup(isExpanded: model.expansion(group, on: model.receipt)) {
                                            VStack(alignment: .leading, spacing: 8) { ForEach(group.children) { itemRow($0) } }.padding(.top, 6)
                                        } label: {
                                            Text(group.summary).font(.system(size: 10, design: .monospaced)).foregroundColor(palette.faint)
                                        }.padding(.leading, 12)
                                            .accessibilityLabel("\(group.children.count) agent session\(group.children.count == 1 ? "" : "s") for \(group.root.title)")
                                    }
                                }
                        }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
                    .background(GeometryReader { Color.clear.preference(key: ReceiptHeight.self, value: $0.size.height) })
            }
            .frame(minHeight: 65, maxHeight: .infinity)

            VStack(spacing: 11) {
                Rectangle().fill(palette.rule).frame(height: 0.5)
                HStack(spacing: 8) {
                    Text("END OF DAY").font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(1)
                    Dots(color: palette.faint)
                    let count = model.receipt.itemCount, agents = model.receipt.projects.flatMap(\.items).filter { $0.role != nil }.count
                    Text("\(count) session\(count == 1 ? "" : "s")" + (agents > 0 ? " (\(agents) agent)" : ""))
                        .font(.system(size: 11, design: .monospaced)).foregroundColor(palette.faint).lineLimit(1).fixedSize()
                        .help("Every session on this receipt, including those inside collapsed groups")
                }
                VStack(spacing: 5) {
                    Text("HOURLY ACTIVITY").font(.system(size: 8, design: .monospaced)).foregroundColor(palette.faint)
                    ActivityStrip(activity: model.receipt.activity, from: model.date, to: model.date, color: palette.ink)
                }
                let warnings = model.visibleWarnings
                if !warnings.isEmpty { Text("\(warnings.count) history warning\(warnings.count == 1 ? "" : "s")").help(warnings.joined(separator: "\n"))
                    .font(.system(size: 10, design: .monospaced)).foregroundColor(palette.faint) }
                Text(ExportPrivacy.notice).font(.system(size: 10, design: .monospaced)).foregroundColor(palette.faint)
                    .fixedSize(horizontal: false, vertical: true)
                Button { model.save([model.receipt], id: "day") } label: {
                    Text(model.saved == "day" ? "Saved ✓" : "Save")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .foregroundColor(palette.paper).background(palette.ink).cornerRadius(6)
                }.buttonStyle(.plain).keyboardShortcut("s", modifiers: [.command])
                    .accessibilityLabel(model.sourceFilter.map { "Save \($0.rawValue) activity as a PDF" } ?? "Save the whole day as a PDF")
                    .disabled(model.reading || model.receipt.itemCount == 0)
            }.padding(16).padding(.top, 5)
                .background(GeometryReader { Color.clear.preference(key: ReceiptHeight.self, value: $0.size.height) })
        }
        .font(.system(size: 13, design: .monospaced)).foregroundColor(palette.ink)
        .background(palette.paper).clipShape(TornPaper()).shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .padding(12).opacity(revealed ? 1 : 0).offset(y: revealed ? 0 : -8)
        .onPreferenceChange(ReceiptHeight.self) { onHeight($0 + 24) }
        .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { revealed = true } }
    }
}

struct DashboardView: View {
    @ObservedObject var model: ReceiptModel
    @State private var period = 0
    @State private var markdown = false
    private var start: Date {
        if period == 1 { return ReceiptDates.adding(-6, to: model.date) }
        if period == 2 { return Calendar.current.dateInterval(of: .month, for: model.date)!.start }
        return model.date
    }
    private var days: [DayReceipt] { model.days(from: start, to: model.date) }
    private var activity: Activity { days.reduce(into: Activity()) { $0.add($1.activity) } }
    private var sessions: Int { DayReceipt.sessions(days) }
    private var projects: Int { Set(days.flatMap { $0.projects.map(\.id) }).count }
    // Receipts keep only file names, so qualify them by project; README.md in two projects is two files.
    private var files: Int { Set(days.flatMap { $0.projects.flatMap { project in project.activity.files.map { project.id + "/" + $0 } } }).count }
    // One size for every value, set by the longest, so the five figures scale together instead of each on its own.
    // Same fields as a receipt row: the time, an untitled session in secondary text, and an agent session's role in words.
    private func itemRow(_ item: WorkItem) -> some View {
        HStack(alignment: .top) {
            SourceIcon(source: item.source)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).foregroundColor(item.named ? .primary : .secondary).textSelection(.enabled)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(ReceiptDates.formatter("HH:mm").string(from: item.start)).font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
        }.help(item.details)
    }
    private func metric(_ label: String, _ value: Int, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value.formatted()).font(.system(size: size, weight: .medium, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.55)
            Text(label).font(.system(size: 11)).foregroundColor(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
    var body: some View {
        let metrics = [("SESSIONS", sessions), ("PROJECTS", projects), ("FILES", files),
                       ("INPUT TOKENS", activity.inputTokens), ("OUTPUT TOKENS", activity.outputTokens)]
        let size = min(23, 170 / CGFloat(metrics.map { $0.1.formatted().count }.max() ?? 1))
        VStack(spacing: 0) {
            // The whole body scrolls above a pinned footer, so the project list gets the window's height.
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(["Your working day", "Your last 7 days", "Your month to date"][period]).font(.system(size: 24, weight: .semibold))
                            Text("\(ReceiptDates.label(start))\(period == 0 ? "" : " — " + ReceiptDates.label(model.date))")
                                .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                        }
                        Spacer()
                        if model.demo { Text("DEMO").foregroundColor(.secondary) }
                        Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Refresh history")
                            .disabled(model.loading)
                    }
                    SourceFilters(model: model)
                    HStack {
                        Text("Statement period")
                        Picker("Statement period", selection: $period) { Text("Day").tag(0); Text("7 days").tag(1); Text("Month to date").tag(2) }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                        Spacer()
                        DatePicker("Ending", selection: $model.date, in: ...Date(), displayedComponents: .date)
                    }
                    HStack(alignment: .top, spacing: 20) {
                        ForEach(metrics.indices, id: \.self) { metric(metrics[$0].0, metrics[$0].1, size: size) }
                    }.padding(16).background(Color.primary.opacity(0.035)).cornerRadius(8)
                    HStack(spacing: 14) {
                        Text("\(activity.edits) edits"); Text("\(activity.writes) writes"); Text("\(activity.reads) reads")
                        Text("\(activity.commands) commands"); Text("\(activity.commits) commit commands")
                        if model.loading { Spacer(); ProgressView().controlSize(.small) }
                    }.font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Hourly activity · requests + tool calls").font(.system(size: 11, weight: .medium))
                        Text(period == 0 ? "Each bar counts events in that hour of this day." : "Each bar totals that hour across the selected \(days.count) days.")
                            .font(.caption).foregroundColor(.secondary)
                        ActivityStrip(activity: activity, from: start, to: model.date, color: .primary)
                    }
                    Divider()
                    if sessions == 0 { Text(model.loading ? "Loading history…" : "No activity in this period.").foregroundColor(.secondary) }
                    // Newest day first; the PDF statement stays chronological.
                    ForEach(days.filter { !$0.projects.isEmpty }.reversed()) { day in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(ReceiptDates.label(day.date)).font(.system(size: 13, weight: .semibold, design: .monospaced))
                            ForEach(day.projects) { project in
                                HoverProject { hovered in
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(project.name).fontWeight(.semibold)
                                            Spacer()
                                            ProjectCopyButton(model: model, project: project, day: day,
                                                hovered: hovered, markdown: markdown)
                                        }.contextMenu { Button("Copy \(project.name)") { model.copy(project, on: day, markdown: markdown) } }
                                        ForEach(project.groups) { group in
                                            itemRow(group.root)
                                            if !group.children.isEmpty {
                                                DisclosureGroup(isExpanded: model.expansion(group, on: day)) {
                                                    VStack(alignment: .leading, spacing: 6) { ForEach(group.children) { itemRow($0) } }.padding(.top, 4)
                                                } label: {
                                                    Text(group.summary).font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                                                }.padding(.leading, 22)
                                                    .accessibilityLabel("\(group.children.count) agent session\(group.children.count == 1 ? "" : "s") for \(group.root.title)")
                                            }
                                        }
                                    }.font(.system(size: 12, design: .monospaced))
                                }
                            }
                        }
                    }
                    if !model.visibleWarnings.isEmpty { Text(model.visibleWarnings.joined(separator: "\n")).font(.caption).foregroundColor(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
            Divider()
            HStack {
                Text(ExportPrivacy.notice).font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Toggle("Copy as Markdown", isOn: $markdown).toggleStyle(.checkbox).disabled(sessions == 0)
                Button(model.saved == "statement" ? "Saved ✓" : "Save") { model.save(days, id: "statement") }
                    .keyboardShortcut("s", modifiers: [.command]).accessibilityLabel("Save statement as a PDF").disabled(model.reading || sessions == 0)
            }.padding(.horizontal, 24).padding(.vertical, 14)
        }.frame(minWidth: 780, minHeight: 580)
    }
}

struct ReceiptSettingsView: View {
    @ObservedObject var model: ReceiptModel
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Receipts settings").font(.title2).fontWeight(.semibold)
            VStack(alignment: .leading, spacing: 8) {
                Text("Appearance").fontWeight(.medium)
                Picker("Appearance", selection: $model.appearance) {
                    ForEach(ReceiptAppearance.allCases) { mode in Text(mode.rawValue.capitalized).tag(mode) }
                }.pickerStyle(.segmented).labelsHidden()
                Text("Auto follows your Mac's appearance.").font(.caption).foregroundColor(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Register sound", isOn: $model.soundEnabled).toggleStyle(.checkbox)
                Text("Play when copying, saving a PDF, or printing.").font(.caption).foregroundColor(.secondary)
            }
        }.frame(width: 360, alignment: .leading).padding(22)
    }
}

final class ReceiptPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // A borderless panel has no close button, so AppKit disables Close for it; Esc and ⌘W hide the receipt instead.
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    override func performClose(_ sender: Any?) { orderOut(nil) }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action == #selector(performClose(_:)) || super.validateMenuItem(item) }
}

@MainActor
final class ReceiptDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    let model: ReceiptModel
    private var panel: ReceiptPanel!
    private var status: NSStatusItem!
    private var dashboard: NSWindow?
    private var settingsWindow: NSWindow?
    private var timer: Timer?
    var observedDay = ReceiptDates.day(Date())
    private var contentHeight: CGFloat = 330

    init(model: ReceiptModel) { self.model = model }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let url = Bundle.main.url(forResource: "menubar", withExtension: "svg"),
            let data = try? Data(contentsOf: url), let image = NSImage(data: data) {
            image.size = NSSize(width: 18, height: 18); image.isTemplate = true
            status.button?.image = image
        } else { status.button?.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: "Receipts") }
        status.button?.setAccessibilityLabel("Receipts")
        status.button?.toolTip = "Receipts — your working day"
        let (menu, mainMenu) = menus()
        status.menu = menu; NSApp.mainMenu = mainMenu
        panel = ReceiptPanel(contentRect: NSRect(x: 0, y: 0, width: 428, height: 580),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Receipts"
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.isFloatingPanel = true; panel.level = .floating; panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false; panel.delegate = self
        let receiptView = NSHostingView(rootView: ReceiptView(model: model,
            onHide: { [weak self] in self?.panel.orderOut(nil) },
            onHeight: { [weak self] height in self?.contentHeight = height; self?.resizePanel() }))
        // The measured content and screen bounds own the panel size, not SwiftUI's unconstrained minimum.
        receiptView.sizingOptions = []
        panel.contentView = receiptView
        positionPanel()
        panel.orderFrontRegardless()
        model.refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.tick() }
        }
        timer?.tolerance = 10
    }
    func menus() -> (status: NSMenu, main: NSMenu) {
        let menu = NSMenu()
        add("Show / hide receipt", action: #selector(toggleReceipt), to: menu, key: "r")
        add("Today", action: #selector(showToday), to: menu, key: "t")
        add("Dashboard…", action: #selector(showDashboard), to: menu, key: "d")
        menu.addItem(.separator())
        add("Copy day", action: #selector(copyDay), to: menu)
        add("Save day as PDF…", action: #selector(saveDay), to: menu)
        add("Print day…", action: #selector(printDay), to: menu, key: "p")
        add("Copy day as Markdown", action: #selector(copyMarkdown), to: menu)
        let privacy = NSMenuItem(title: "Exports include titles and project names", action: nil, keyEquivalent: "")
        privacy.toolTip = ExportPrivacy.notice
        menu.addItem(privacy)
        add("Settings…", action: #selector(showSettings), to: menu, key: ",")
        add("Refresh", action: #selector(refresh), to: menu)
        menu.addItem(.separator())
        add("Quit Receipts", action: #selector(quit), to: menu, key: "q")
        let mainMenu = NSMenu(), appMenu = NSMenuItem(title: "Receipts", action: nil, keyEquivalent: "")
        appMenu.submenu = menu.copy() as? NSMenu
        // ⌘W closes the key window: the Dashboard, Settings, or the receipt. The status menu opens with no key window, so it omits Close.
        appMenu.submenu?.insertItem(NSMenuItem(title: "Close window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"), at: 3)
        mainMenu.addItem(appMenu)
        let editMenu = NSMenu(title: "Edit"), edit = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        for (title, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            editMenu.addItem(NSMenuItem(title: title, action: Selector(action), keyEquivalent: key))
        }
        edit.submenu = editMenu; mainMenu.addItem(edit)
        menu.delegate = self
        return (menu, mainMenu)
    }
    // The minute refresh pauses while nothing is visible, so the status menu's Copy, Save, and Print would export a stale day.
    func menuWillOpen(_ menu: NSMenu) { model.refresh() }
    private func add(_ title: String, action: Selector, to menu: NSMenu, key: String = "") {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; menu.addItem(item)
    }
    /// Keeps the panel inside its screen: the top edge stays put while the panel fits below it; otherwise the panel moves up.
    static func fit(_ frame: NSRect, in screen: NSRect) -> NSRect {
        var frame = frame
        frame.size.height = min(frame.height, screen.height)
        frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
        frame.origin.y = max(screen.minY, min(frame.minY, screen.maxY - frame.height))
        return frame
    }
    private func positionPanel() {
        resizePanel()
        let size = panel.frame.size
        let saved = UserDefaults.standard.string(forKey: "panelOrigin").map { NSRect(origin: NSPointFromString($0), size: size) }
        if let saved, let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(saved) }) {
            panel.setFrame(Self.fit(saved, in: screen.visibleFrame), display: true)
        } else {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
            panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 24, y: screen.maxY - size.height - 20))
        }
    }
    private func resizePanel() {
        guard panel != nil else { return }
        let screen = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let height = min(screen.height - 40, max(330, ceil(contentHeight)))
        var frame = panel.frame
        frame.origin.y += frame.height - height; frame.size.height = height
        frame = Self.fit(frame, in: screen)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }
    func windowDidMove(_ notification: Notification) {
        if notification.object as? NSWindow === panel { UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: "panelOrigin") }
    }
    /// Each minute: follow midnight if the old day was showing (without showing a hidden receipt), and refresh only
    /// while the receipt or Dashboard is visible. Showing either one refreshes it.
    func tick() {
        let today = ReceiptDates.day(Date())
        if today != observedDay {
            if model.date == observedDay { model.date = today }
            observedDay = today
        }
        if panel?.isVisible == true || dashboard?.isVisible == true { model.refresh() }
    }
    @objc func toggleReceipt() {
        if panel.isVisible { panel.orderOut(nil) } else { resizePanel(); panel.orderFrontRegardless(); model.refresh() }
    }
    @objc func showToday() { model.today(); resizePanel(); panel.orderFrontRegardless(); model.refresh() }
    @objc func refresh() { model.refresh() }
    @objc func copyDay() { model.copy(model.receipt.text(), id: "day") }
    @objc func saveDay() { model.save([model.receipt], id: "day") }
    @objc func printDay() { model.printReceipt([model.receipt]) }
    @objc func copyMarkdown() { model.copy(model.receipt.text(markdown: true), id: "day") }
    @objc func showDashboard() {
        if dashboard == nil {
            dashboard = window(title: "Receipts Dashboard", size: NSSize(width: 840, height: 640))
            dashboard?.contentView = NSHostingView(rootView: DashboardView(model: model))
        }
        dashboard?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); model.refresh()
    }
    @objc func showSettings() {
        if settingsWindow == nil {
            settingsWindow = window(title: "Receipts Settings", size: NSSize(width: 404, height: 240), resizable: false)
            settingsWindow?.contentView = NSHostingView(rootView: ReceiptSettingsView(model: model))
        }
        settingsWindow?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    private func window(title: String, size: NSSize, resizable: Bool = true) -> NSWindow {
        let style: NSWindow.StyleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        window.title = title; window.isReleasedWhenClosed = false; window.center(); return window
    }
    @objc func quit() { NSApp.terminate(nil) }
    // Grey out exports until the first scan finishes, and when the day has nothing to export.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        ![#selector(copyDay), #selector(saveDay), #selector(printDay), #selector(copyMarkdown)].contains(item.action) ||
            !model.reading && model.receipt.itemCount > 0
    }
}
