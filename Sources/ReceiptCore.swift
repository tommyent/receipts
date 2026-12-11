import Foundation

enum ReceiptTemporary {
    static func withDirectory<T>(_ prefix: String, root: URL = FileManager.default.temporaryDirectory,
        perform: (URL) throws -> T) throws -> T {
        let directory = root.appendingPathComponent(prefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let lock = open(directory.appendingPathComponent(".lock").path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return try perform(directory)
    }

    static func sweep(root: URL = FileManager.default.temporaryDirectory, now: Date = Date()) {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let name = url.lastPathComponent
            let prefix = ["receipts-agy-", "receipts-print-", "Receipts-print-"].first { name.hasPrefix($0) }
            guard let prefix, UUID(uuidString: String(name.dropFirst(prefix.count)).replacingOccurrences(of: ".pdf", with: "")) != nil else { continue }
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_uid == getuid(),
                now.timeIntervalSince1970 - Double(info.st_mtimespec.tv_sec) > 3600 else { continue }
            if (info.st_mode & S_IFMT) == S_IFREG, prefix == "Receipts-print-", url.pathExtension == "pdf" {
                try? fm.removeItem(at: url)
            } else if (info.st_mode & S_IFMT) == S_IFDIR {
                let lock = open(url.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
                guard lock >= 0 else { continue }
                defer { close(lock) }
                // The age guard avoids racing creation; the lock protects long-running exports and scans.
                if flock(lock, LOCK_EX | LOCK_NB) == 0 { try? fm.removeItem(at: url) }
            }
        }
    }
}

enum ExportPrivacy {
    static let notice = "Exports include task titles and project names, which can repeat what you asked an agent. Review before sharing."
    static let printNotice = notice + " macOS Save as PDF can also include your account name in its Author field."
}

enum WorkCount {
    static func read(_ value: Any?) -> Int { max(0, value as? Int ?? 0) }
    static func add(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? Int.max : sum
    }
}

enum HistoryReadError: Error, LocalizedError {
    case tooLarge
    var errorDescription: String? { "History exceeds the supported record size." }
}

/// Decompresses a zstd file (Codex's compressed rollouts) in pieces of about 128 KiB, using the decoder vendored in
/// Sources/zstd. Input that is empty, is not zstd, is damaged, or ends inside a frame throws, so a bad file keeps its last good
/// parse. A frame with no content is an empty rollout.
final class ZstdStream {
    // zstd's own default, set here so the limit is explicit: a frame asking for a larger window is refused, not allocated.
    static let windowLogMax: Int32 = 27
    private let file: FileHandle, stream: OpaquePointer
    private var input = Data(), position = 0, inFrame = false, started = false
    init(_ file: FileHandle) throws {
        guard let stream = ZSTD_createDStream() else { throw CocoaError(.fileReadUnknown) }
        self.file = file; self.stream = stream
        guard ZSTD_isError(ZSTD_DCtx_setParameter(stream, ZSTD_d_windowLogMax, Self.windowLogMax)) == 0 else { throw CocoaError(.fileReadUnknown) }
    }
    deinit { ZSTD_freeDStream(stream) }
    /// The next decompressed bytes, or nil at the end of the file.
    func read() throws -> Data? {
        var output = Data(count: Int(ZSTD_DStreamOutSize()))
        while true {
            // zstd holds back a frame's last input byte until that frame's output is flushed, so input runs out only when the
            // decoder needs more; it is never called without input, which at a frame's end would start waiting for another.
            if position == input.count {
                guard let data = try file.read(upToCount: Int(ZSTD_DStreamInSize())), !data.isEmpty else {
                    // Ending inside a frame, or before any frame (a zero-byte file), is a truncated file, not an empty rollout.
                    if inFrame || !started { throw CocoaError(.fileReadCorruptFile) }
                    return nil
                }
                input = data; position = 0; started = true
            }
            let produced = try input.withUnsafeBytes { source in
                try output.withUnsafeMutableBytes { target in
                    var from = ZSTD_inBuffer(src: source.baseAddress, size: source.count, pos: position)
                    var to = ZSTD_outBuffer(dst: target.baseAddress, size: target.count, pos: 0)
                    let result = ZSTD_decompressStream(stream, &to, &from)
                    guard ZSTD_isError(result) == 0 else { throw CocoaError(.fileReadCorruptFile) }
                    position = from.pos; inFrame = result != 0  // 0: the frame is decoded and flushed
                    return to.pos
                }
            }
            if produced > 0 { output.count = produced; return output }
        }
    }
}

enum ReceiptDates {
    static func day(_ date: Date) -> Date { Calendar.current.startOfDay(for: date) }
    static func adding(_ days: Int, to date: Date) -> Date {
        Calendar.current.date(byAdding: .day, value: days, to: day(date))!
    }
    static func parse(_ text: String) -> Date? {
        let f = formatter("yyyy-MM-dd")
        guard text.count == 10, let date = f.date(from: text), f.string(from: date) == text else { return nil }
        return day(date)
    }
    // Building a formatter costs ~100 µs, and labels are formatted on every render. A formatter whose time zone is
    // left unset follows the current zone as it changes, like Calendar.current (explicit autoupdatingCurrent did not
    // follow NSTimeZone.default). DateFormatter and NSCache are thread-safe for the scan queue.
    nonisolated(unsafe) private static let formatters = NSCache<NSString, DateFormatter>()
    static func formatter(_ format: String) -> DateFormatter {
        if let cached = formatters.object(forKey: format as NSString) { return cached }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = format
        f.isLenient = false
        formatters.setObject(f, forKey: format as NSString)
        return f
    }
    static func label(_ date: Date) -> String { formatter("EEE, MMM d yyyy").string(from: date) }
    static func iso(_ date: Date) -> String { formatter("yyyy-MM-dd").string(from: date) }
}

struct Activity: Codable, Equatable {
    var edits = 0, writes = 0, reads = 0, commands = 0, commits = 0
    var inputTokens = 0, outputTokens = 0
    var files: Set<String> = []
    var hours = Array(repeating: 0, count: 24)
    var tokens: Int { WorkCount.add(inputTokens, outputTokens) }
    func hourSummary(_ hour: Int, from: Date, to: Date) -> String {
        let range = ReceiptDates.iso(from) == ReceiptDates.iso(to) ? ReceiptDates.label(from) : "\(ReceiptDates.label(from)) — \(ReceiptDates.label(to))"
        let count = hours[hour] == 1 ? "1 request or tool call" : "\(hours[hour]) requests + tool calls"
        return String(format: "%02d:00–%02d:59", hour, hour) + " · \(count) · \(range) · local time"
    }
    mutating func add(_ other: Activity) {
        edits = WorkCount.add(edits, other.edits); writes = WorkCount.add(writes, other.writes); reads = WorkCount.add(reads, other.reads)
        commands = WorkCount.add(commands, other.commands); commits = WorkCount.add(commits, other.commits)
        inputTokens = WorkCount.add(inputTokens, other.inputTokens); outputTokens = WorkCount.add(outputTokens, other.outputTokens)
        files.formUnion(other.files)
        for h in 0..<24 { hours[h] = WorkCount.add(hours[h], other.hours[h]) }
    }
}

enum WorkSource: String, CaseIterable, Codable {
    case claude = "Claude Code", codex = "Codex", antigravity = "Antigravity", grok = "Grok"
    var icon: String {
        switch self { case .claude: return "claudecode"; case .codex: return "openai"
        case .antigravity: return "gemini"; case .grok: return "grok" }
    }
}

/// Sessions an agent started, from the provider's own metadata. A session without a role is not proof the user started it.
enum SessionRole: String, Codable {
    case review, subagent
}

struct WorkItem: Identifiable, Equatable {
    var id: String
    var title: String
    var named: Bool
    var start: Date
    var activity: Activity
    var source: WorkSource = .claude
    var requests = 0
    var role: SessionRole? = nil
    // The top-level session this agent session belongs to ("Codex:…"), from explicit parent links only.
    var root: String? = nil
    var details: String {
        var parts = [source.rawValue] + (role.map { [$0.rawValue] } ?? []) + ["\(requests) request\(requests == 1 ? "" : "s")"]
        for (count, label) in [(activity.edits, "edit"), (activity.writes, "write"), (activity.reads, "read"), (activity.commands, "command")] where count > 0 {
            parts.append("\(count) \(label)\(count == 1 ? "" : "s")")
        }
        // Only recorded usage: Antigravity records none, which is not zero.
        if activity.tokens > 0 {
            parts.append("\(activity.inputTokens.formatted(.number.notation(.compactName))) input + \(activity.outputTokens.formatted(.number.notation(.compactName))) output tokens")
        }
        if !activity.files.isEmpty { parts.append(activity.files.sorted().joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
    /// The short line under a title: what the session did, so rows with the same title can be told apart. Receipts and
    /// the Dashboard show it; copies and PDFs keep titles only. Empty when nothing was recorded.
    var evidence: String {
        var parts: [String] = []
        let changes = WorkCount.add(activity.edits, activity.writes)
        if changes > 0 { parts.append("\(changes) change\(changes == 1 ? "" : "s")") }
        else if activity.reads > 0 { parts.append("\(activity.reads) read\(activity.reads == 1 ? "" : "s")") }
        if activity.commands > 0 { parts.append("\(activity.commands) command\(activity.commands == 1 ? "" : "s")") }
        // One name and a count: a second name was the one cut mid-word in a narrow panel. Hover lists them all.
        if let name = activity.files.min() { parts.append(name + (activity.files.count > 1 ? " +\(activity.files.count - 1)" : "")) }
        let tokens = activity.tokens
        if parts.isEmpty && tokens > 0 { parts.append(tokens.formatted(.number.notation(.compactName)) + " tokens") }
        return parts.joined(separator: " · ")
    }
    /// The line shown under a title: an agent session's role in words, then the evidence.
    var subtitle: String { ([role?.rawValue ?? ""] + [evidence]).filter { !$0.isEmpty }.joined(separator: " · ") }
}

struct ReceiptProject: Identifiable, Equatable {
    var id: String
    var name: String
    var items: [WorkItem]
    var activity: Activity { items.reduce(into: Activity()) { $0.add($1.activity) } }
    /// Rows for display only; totals, copies and PDFs use the flat `items`. An agent session joins its top-level
    /// session's group when that session has a row here (same day, same project); otherwise it stays a row of its own.
    /// Every item appears exactly once.
    var groups: [SessionGroup] {
        // A fallback project (a parser's name for "folder unknown") says nothing about where two sessions ran, so nothing
        // folds there. ponytail: matched by name; a real folder called "Unknown project", /Grok or /Antigravity would not fold either.
        let known = URL(fileURLWithPath: id).lastPathComponent != "Unknown project" && !["/Grok", "/Antigravity"].contains(id)
        let ids = Set(items.map(\.id))
        var children: [String: [WorkItem]] = [:], roots: [WorkItem] = []
        for item in items {
            if known, let root = item.root, root != item.id, ids.contains(root) { children[root, default: []].append(item) } else { roots.append(item) }
        }
        return roots.map { SessionGroup(root: $0, children: (children[$0.id] ?? []).sorted { ($0.start, $0.id) < ($1.start, $1.id) }) }
    }
}

struct SessionGroup: Identifiable, Equatable {
    var root: WorkItem
    var children: [WorkItem]
    var id: String { root.id }
    /// "6 subagents · 3 reviews"
    var summary: String {
        [(SessionRole.subagent, "subagent"), (.review, "review")].compactMap { role, label in
            let count = children.filter { $0.role == role }.count
            return count == 0 ? nil : "\(count) \(label)\(count == 1 ? "" : "s")"
        }.joined(separator: " · ")
    }
}

struct DayReceipt: Identifiable, Equatable {
    var date: Date
    var projects: [ReceiptProject]
    var filter: WorkSource? = nil  // set when a source filter removed other sources' tasks
    var id: Date { date }
    var filterLabel: String { filter.map { " · \($0.rawValue) only" } ?? "" }
    var itemCount: Int { projects.reduce(0) { $0 + $1.items.count } }
    var activity: Activity { projects.reduce(into: Activity()) { $0.add($1.activity) } }
    func text(markdown: Bool = false, projectID: String? = nil) -> String {
        let selected = projects.filter { projectID == nil || $0.id == projectID }
        var lines = ["\(markdown ? "## " : "")\(ReceiptDates.label(date))\(filterLabel)", ""]
        if selected.isEmpty { lines.append("No activity recorded for this day.") }
        for project in selected {
            lines.append(markdown ? "### \(project.name)" : project.name)
            lines += project.items.map { "\(markdown ? "-" : "  •") \($0.title)" }
            lines.append("")
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func statement(_ days: [DayReceipt], markdown: Bool = false) -> String {
        let active = days.filter { !$0.projects.isEmpty }
        return active.isEmpty ? "No activity recorded in this range." :
            active.map { $0.text(markdown: markdown) }.joined(separator: "\n\n")
    }
    /// A session resumed on later days has a row on each day but counts once. IDs carry their source ("Codex:…").
    static func sessions(_ days: [DayReceipt]) -> Int { Set(days.flatMap { $0.projects.flatMap { $0.items.map(\.id) } }).count }
    static func demo(date: Date = Date()) -> DayReceipt {
        func item(_ title: String, _ hour: Int, _ minute: Int, _ named: Bool = true, source: WorkSource = .claude) -> WorkItem {
            var activity = Activity()
            activity.hours[hour] = 3; activity.edits = named ? 2 : 0; activity.reads = 1
            activity.files = ["router.ts"]; activity.inputTokens = 3200; activity.outputTokens = 1200
            // Unique per day and item, so the Dashboard counts each demo session once and never merges "Work session" rows.
            return WorkItem(id: "demo:\(ReceiptDates.iso(date)):\(hour):\(minute)", title: title, named: named,
                start: Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: date)!, activity: activity, source: source)
        }
        return DayReceipt(date: ReceiptDates.day(date), projects: [
            ReceiptProject(id: "demo/harbor-api", name: "harbor-api", items: [
                item("Add pagination to the orders endpoint", 9, 14),
                item("Work session", 11, 26, false, source: .codex),
                item("Stop the nightly export from timing out", 15, 41, source: .grok)]),
            ReceiptProject(id: "demo/storefront", name: "storefront", items: [
                item("Trace duplicate charges in the payment webhook", 10, 22, source: .antigravity),
                item("Work session", 13, 50, false)]),
            ReceiptProject(id: "demo/handbook", name: "handbook", items: [
                item("Reorganize the onboarding docs", 12, 31)]),
            ReceiptProject(id: "demo/ops", name: "ops", items: [
                item("Work session", 16, 40, false)])])
    }
}

struct SessionDay: Codable {
    var path: String
    var session: String
    var date: Date
    var start: Date
    var prompts = 0
    // Subagent task prompts keep a session visible but are not user requests.
    var subagentPrompts = 0
    var activity = Activity()
    var source: WorkSource = .claude
}

struct TranscriptFile: Codable {
    var modified: Date
    var size: Int
    var buckets: [SessionDay]
    var title: String?
    // Claude only. A fork or resume copies an older transcript's lines verbatim under a new session ID;
    // `copied` holds this file's line IDs that an older file owns, and those lines are not counted again.
    var created = Date.distantPast
    var uuids: Set<UInt64> = []
    var copied: Set<UInt64> = []
    // Antigravity and Grok: parsed as a subagent session. The flag comes from summary metadata, which can change without the
    // transcript changing (a mismatch re-parses) or vanish (the last known value stays).
    var delegated = false
    // Grouping links, as provider-qualified session keys ("Grok:…"), so no link crosses providers. `role` is Codex's
    // agent kind; `parent` is the session's own explicit parent (Codex metadata, or Antigravity's summary, kept as last
    // known); `children` are the subagents a Grok session recorded spawning.
    var role: SessionRole?
    var session: String?
    var parent: String?
    var children: [String] = []
    // Its own record named two different parents; another transcript naming one parent does not settle that.
    var disputed = false
    // Codex: a compressed rollout's decompressed bytes, so its copies compare by content. Plain files use `size`, and
    // caches written before compressed rollouts were read have no value here.
    var contentSize: Int?
}

/// The app's parsed summaries on disk: per-file counts, titles, project folders, file names, and line IDs. Never prompt,
/// tool, or file text. Only the app's default store uses it, so launches re-parse just the files that changed.
/// JSON: on real history it matched a binary plist's size (2.6 MB) and decoded in 25 ms instead of 70 ms.
struct ParseCache: Codable {
    // Bump whenever parsing, bucketing, or grouping semantics change; a mismatch discards the whole cache.
    static let parserVersion = 7
    var parserVersion = Self.parserVersion
    var timeZone: String  // buckets are local days in this zone
    var files: [String: TranscriptFile]
    var isValid: Bool {
        files.values.allSatisfy { file in
            file.size >= 0 && (file.contentSize ?? 0) >= 0 && file.modified.timeIntervalSince1970.isFinite && file.created.timeIntervalSince1970.isFinite &&
            file.buckets.allSatisfy { bucket in
                let activity = bucket.activity
                return [bucket.date, bucket.start].allSatisfy { (0..<32_503_680_000).contains($0.timeIntervalSince1970) } &&
                    bucket.date == ReceiptDates.day(bucket.date) && ReceiptDates.day(bucket.start) == bucket.date &&
                    [bucket.prompts, bucket.subagentPrompts, activity.edits, activity.writes, activity.reads,
                     activity.commands, activity.commits, activity.inputTokens, activity.outputTokens].allSatisfy { $0 >= 0 } &&
                    activity.hours.count == 24 && activity.hours.allSatisfy { $0 >= 0 }
            }
        }
    }
}

final class TranscriptStore {
    let root: URL
    let home: URL
    let allSources: Bool
    let cacheURL: URL?
    static var appCacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Receipts/ParseCache.json")
    }
    private var cache: [URL: TranscriptFile] = [:]
    // Read on the first scan (the app's worker queue); the walk adopts each entry whose file it finds.
    private lazy var persisted: [String: TranscriptFile] = loadCache()
    private(set) var receipts: [Date: DayReceipt] = [:]
    private(set) var warnings: [String] = []
    private(set) var folderExists = false
    private let iso = ISO8601DateFormatter()
    private let fractional = ISO8601DateFormatter()

    init(root: URL? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser, cacheURL: URL? = nil) {
        self.home = home; self.allSources = root == nil; self.cacheURL = cacheURL
        self.root = root ?? home.appendingPathComponent(".claude/projects")
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }
    static func projectPath(_ cwd: String) -> String {
        var path = URL(fileURLWithPath: cwd).standardizedFileURL.path
        if path.contains("/.codex/worktrees/"),
            let git = try? String(contentsOf: URL(fileURLWithPath: path).appendingPathComponent(".git"), encoding: .utf8),
            git.hasPrefix("gitdir: ") {
            let location = String(git.dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = location.range(of: "/.git/worktrees/") { path = String(location[..<range.lowerBound]) }
        }
        for marker in ["/.claude/worktrees/", "/.worktrees/", "/.git/worktrees/"] {
            if let range = path.range(of: marker) { path = String(path[..<range.lowerBound]) }
        }
        return path
    }
    func forgetParsedFiles() {
        cache = [:]; persisted = [:]
        if let cacheURL { try? FileManager.default.removeItem(at: cacheURL) }
    }
    // A line UUID as a stable 64-bit FNV-1a hash: Swift's Hasher changes every launch, and 36-character strings made up
    // nine tenths of the cache. ponytail: collisions are ~1e-10 likely at 100k lines; store full UUIDs if history grows 1000×.
    static func lineID(_ uuid: String) -> UInt64 { uuid.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 } }
    // A missing, unreadable, corrupt, older-version, or other-zone cache is ignored and rebuilt.
    private func secureCache(_ url: URL) throws {
        let fm = FileManager.default, directory = url.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (path, kind, mode) in [(directory.path, mode_t(S_IFDIR), mode_t(0o700)), (url.path, mode_t(S_IFREG), mode_t(0o600))] {
            var info = stat()
            if lstat(path, &info) != 0 { if errno == ENOENT { continue }; throw CocoaError(.fileReadUnknown) }
            guard (info.st_mode & S_IFMT) == kind, info.st_uid == getuid(), chmod(path, mode) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        }
    }
    private func loadCache() -> [String: TranscriptFile] {
        guard let cacheURL else { return [:] }
        let readable = FileManager.default.isReadableFile(atPath: cacheURL.path)
        guard (try? secureCache(cacheURL)) != nil, readable, let data = try? Self.boundedData(cacheURL, limit: 256 * 1024 * 1024),
            let saved = try? JSONDecoder().decode(ParseCache.self, from: data),
            saved.parserVersion == ParseCache.parserVersion, saved.timeZone == Calendar.current.timeZone.identifier,
            saved.isValid else { return [:] }
        return saved.files
    }
    private func saveCache() {
        guard let cacheURL else { return }
        let files = Dictionary(cache.map { ($0.key.path, $0.value) }) { first, _ in first }
        guard let data = try? JSONEncoder().encode(ParseCache(timeZone: Calendar.current.timeZone.identifier, files: files)) else { return }
        do {
            try secureCache(cacheURL)
            try data.write(to: cacheURL, options: .atomic)
            try secureCache(cacheURL)
        } catch { warnings.append("Could not save the private parse cache.") }
    }
    func receipt(on date: Date) -> DayReceipt {
        receipts[ReceiptDates.day(date)] ?? DayReceipt(date: ReceiptDates.day(date), projects: [])
    }
    func days(from: Date, to: Date) -> [DayReceipt] {
        var days: [DayReceipt] = [], date = ReceiptDates.day(from)
        while date <= ReceiptDates.day(to) {
            days.append(receipt(on: date)); date = ReceiptDates.adding(1, to: date)
        }
        return days
    }
    /// `since` lets one-shot exports skip files unchanged since the first requested day; they cannot hold later events.
    func scan(since: Date? = nil) {
        warnings = []
        let fm = FileManager.default
        var folders: [(WorkSource, URL)] = [(.claude, root)]
        if allSources {
            folders += [(.codex, home.appendingPathComponent(".codex/sessions")),
                (.codex, home.appendingPathComponent(".codex/archived_sessions")),
                (.grok, home.appendingPathComponent(".grok/sessions")),
                (.antigravity, home.appendingPathComponent(".gemini/antigravity-cli/conversations")),
                (.antigravity, home.appendingPathComponent(".gemini/antigravity-ide/conversations")),
                (.antigravity, home.appendingPathComponent(".gemini/antigravity/conversations"))]
        }
        folders = folders.filter { entry in
            var directory: ObjCBool = false
            return fm.fileExists(atPath: entry.1.path, isDirectory: &directory) && directory.boolValue
        }
        folderExists = !folders.isEmpty
        var found: Set<URL> = [], antigravitySessions: Set<String> = [], legacyAntigravity: Set<String> = [], changed = false
        var antigravityInfo: [String: AntigravitySummary] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .creationDateKey, .fileSizeKey]
        for (source, folder) in folders {
            if source == .antigravity {
                let summary = folder.deletingLastPathComponent().appendingPathComponent("conversation_summaries.db")
                if fm.fileExists(atPath: summary.path) {
                    do {
                        for (id, info) in try antigravitySummaries(summary) where antigravityInfo[id] == nil { antigravityInfo[id] = info }
                    } catch { warnings.append("Could not read Antigravity conversation titles.") }
                }
            }
            guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles], errorHandler: { [weak self] url, _ in
                    self?.warnings.append("Could not read \(source.rawValue): \(url.lastPathComponent)"); return true
                }) else { warnings.append("Could not read \(source.rawValue) history."); continue }
            for case let url as URL in walker {
                if source == .antigravity && url.pathExtension == "pb" { legacyAntigravity.insert(url.deletingPathExtension().lastPathComponent) }
                let accepted = source == .antigravity ? url.pathExtension == "db" :
                    source == .grok ? url.lastPathComponent == "updates.jsonl" :
                    url.pathExtension == "jsonl" || source == .codex && url.lastPathComponent.hasSuffix(".jsonl.zst")
                guard accepted else { continue }
                // Migrated conversations can exist in more than one folder; prefer the current CLI copy.
                if source == .antigravity && !antigravitySessions.insert(url.deletingPathExtension().lastPathComponent).inserted { continue }
                found.insert(url)
                do {
                    let attributes = try url.resourceValues(forKeys: Set(keys))
                    guard attributes.isRegularFile == true else { continue }
                    var modified = attributes.contentModificationDate ?? .distantPast, size = attributes.fileSize ?? 0
                    let companion = source == .grok ? url.deletingLastPathComponent().appendingPathComponent("summary.json") :
                        source == .antigravity ? URL(fileURLWithPath: url.path + "-wal") : nil
                    if let companion, let values = try? companion.resourceValues(forKeys: Set(keys)) {
                        modified = max(modified, values.contentModificationDate ?? .distantPast); size += values.fileSize ?? 0
                    }
                    if let since, modified < since { continue }
                    if cache[url] == nil, let saved = persisted.removeValue(forKey: url.path) { cache[url] = saved }
                    // Only metadata naming this session classifies it; a missing or unreadable summary keeps the last known value.
                    let known = cache[url]?.delegated == true
                    let info = source == .antigravity ? antigravityInfo[url.deletingPathExtension().lastPathComponent] : nil
                    // A summary field that exists is authoritative (an empty parent clears it); a missing row, an unreadable
                    // summary, or an older summary without the field keeps the last known value.
                    let delegated = info.map { $0.nestingKnown ? $0.nested : known } ?? known
                    let parent = info.flatMap { $0.parentKnown ? .some($0.parent.map { WorkSource.antigravity.rawValue + ":" + $0 }) : nil }
                        ?? cache[url]?.parent
                    // The parent can change without the conversation changing. Take it now only if the classification
                    // stands; otherwise it arrives with the re-read, so a failed re-read leaves the last good parse whole.
                    if source == .antigravity, let cached = cache[url], cached.delegated == delegated, cached.parent != parent {
                        cache[url]?.parent = parent; changed = true
                    }
                    if let cached = cache[url], cached.modified == modified && cached.size == size && cached.delegated == delegated { continue }
                    // ponytail: rescan changed files; use byte offsets if growing transcripts make refresh too slow.
                    switch source {
                    case .claude: cache[url] = try parse(url, modified: modified, size: size,
                        created: attributes.creationDate ?? modified, copied: cache[url]?.copied ?? [])
                    case .codex: cache[url] = try parseCodex(url, modified: modified, size: size)
                    case .grok: cache[url] = try parseGrok(url, modified: modified, size: size, knownSubagent: delegated)
                    case .antigravity: cache[url] = try parseAntigravity(url, modified: modified, size: size, nested: delegated, parent: parent)
                    }
                    changed = true
                } catch {
                    // Keep the last good parse (e.g. when a live SQLite copy races a write); the next scan retries.
                    let detail = error is HistoryReadError ? " (record exceeds 32 MiB)" : ""
                    warnings.append("Could not read \(source.rawValue): \(url.lastPathComponent)\(detail)")
                }
            }
        }
        if !legacyAntigravity.subtracting(antigravitySessions).isEmpty {
            warnings.append("Antigravity: legacy encrypted IDE history (.pb) cannot be imported. Current CLI history is supported.")
        }
        var codexTitles: [String: String] = [:]
        if allSources {
            _ = try? Self.jsonLines(home.appendingPathComponent(".codex/session_index.jsonl")) { object in
                if let id = object["id"] as? String, let title = object["thread_name"] as? String {
                    codexTitles[id] = Self.safeTitle(title)
                }
            }
        }
        let kept = cache.filter { found.contains($0.key) }
        changed = changed || kept.count < cache.count || !persisted.isEmpty  // parsed, or a file disappeared
        cache = kept; persisted = [:]
        // Active, archived and compressed rollouts can be copies of one session. The fullest copy, by decompressed size,
        // owns that session.
        var codexCopies: [String: URL] = [:]
        for (url, file) in cache where file.session?.hasPrefix("Codex:") == true {
            let session = file.session!
            if let previous = codexCopies[session], let old = cache[previous],
                (old.contentSize ?? old.size, old.modified, previous.path) >= (file.contentSize ?? file.size, file.modified, url.path) { continue }
            codexCopies[session] = url
        }
        // The oldest transcript (by creation date) owns each copied line; re-read a file when the lines it must skip change,
        // including when the older file changes or disappears.
        var owned: Set<UInt64> = []
        for (url, file) in cache.sorted(by: { ($0.value.created, $0.key.path) < ($1.value.created, $1.key.path) }) where !file.uuids.isEmpty {
            let copied = file.uuids.filter(owned.contains)
            owned.formUnion(file.uuids)
            guard copied != file.copied else { continue }
            do { cache[url] = try parse(url, modified: file.modified, size: file.size, created: file.created, copied: copied); changed = true }
            catch { warnings.append("Could not read Claude Code: \(url.lastPathComponent)") }
        }
        let selected = cache.filter { url, file in
            guard let session = file.session, session.hasPrefix("Codex:") else { return true }
            return codexCopies[session] == url
        }
        // Explicit parent links from every parsed session, including ones with no row that day, so a review of a subagent
        // still reaches the user's session. Sessions claiming different parents link nothing; neither does a cycle.
        // A Grok parent records its children, so its file links them too; the map is rebuilt from every file each scan,
        // whatever order they were read in.
        // Only a session classified as an agent's (the same rule that keeps its prompts out of the requests) has a parent;
        // a link to anything else is ignored, so grouping never disagrees with the counts.
        let agents = Set(cache.values.compactMap { $0.role != nil || $0.delegated ? $0.session : nil })
        var parents: [String: String] = [:], conflicted: Set<String> = []
        func link(_ child: String, to parent: String) {
            guard agents.contains(child) else { return }
            if let known = parents[child], known != parent { conflicted.insert(child) } else { parents[child] = parent }
        }
        for file in cache.values {
            guard let key = file.session else { continue }
            if file.disputed { conflicted.insert(key) }
            if let parent = file.parent { link(key, to: parent) }
            for child in file.children { link(child, to: key) }
        }
        for key in conflicted { parents[key] = nil }
        func topSession(_ key: String) -> String? {
            var seen: Set<String> = [key], current = key
            while let next = parents[current] {
                guard seen.insert(next).inserted else { return nil }
                current = next
            }
            // The chain must end at a session no agent started. An agent whose parent is missing, disputed or unknown
            // leaves everything below it unresolved rather than heading a group itself.
            return current == key || agents.contains(current) ? nil : current
        }
        // One row per session and day. A subagent transcript can end the day in another folder, so the main transcript's path wins.
        var sessionDays: [Date: [String: (day: SessionDay, title: String?, main: Bool, role: SessionRole?)]] = [:]
        for (url, file) in selected.sorted(by: { $0.key.path < $1.key.path }) {  // path order keeps title and path choices stable
            let main = !url.path.contains("/subagents/")
            let role = file.role ?? (file.delegated ? .subagent : nil)
            // Tokens count as work: a text-only answer after midnight to a request made before it keeps that day's row,
            // so its tokens reach the totals.
            for bucket in file.buckets where bucket.prompts > 0 || bucket.subagentPrompts > 0 || !bucket.activity.files.isEmpty || bucket.activity.commands > 0
                || bucket.activity.tokens > 0 {
                let info = bucket.source == .antigravity ? antigravityInfo[bucket.session] : nil
                var day = bucket; day.path = Self.projectPath(info?.path ?? bucket.path)
                let key = bucket.source.rawValue + ":" + bucket.session
                let title = bucket.source == .codex ? codexTitles[bucket.session] ?? file.title : info?.title ?? file.title
                guard var existing = sessionDays[bucket.date]?[key] else { sessionDays[bucket.date, default: [:]][key] = (day, title, main, role); continue }
                existing.day.prompts = WorkCount.add(existing.day.prompts, bucket.prompts)
                existing.day.subagentPrompts = WorkCount.add(existing.day.subagentPrompts, bucket.subagentPrompts)
                existing.day.activity.add(bucket.activity)
                existing.day.start = min(existing.day.start, bucket.start)
                if main && !existing.main { existing.day.path = day.path; existing.main = true }
                if existing.title == nil { existing.title = title }
                if existing.role == nil { existing.role = role }
                sessionDays[bucket.date]?[key] = existing
            }
        }
        receipts = sessionDays.mapValues { sessions in
            var result: [ReceiptProject] = Dictionary(grouping: sessions, by: \.value.day.path).map { path, projectSessions in
                let items = projectSessions.map { key, session -> WorkItem in
                    WorkItem(id: key, title: session.title ?? "Work session", named: session.title != nil, start: session.day.start,
                        activity: session.day.activity, source: session.day.source, requests: session.day.prompts,
                        role: session.role, root: topSession(key))
                }.sorted { ($0.start, $0.id) < ($1.start, $1.id) }  // ID breaks ties; dictionary order changes between runs.
                return ReceiptProject(id: path, name: path == "/" ? "Root folder" : URL(fileURLWithPath: path).lastPathComponent, items: items)
            }
            let duplicates = Dictionary(grouping: result, by: \.name)
            for i in result.indices where (duplicates[result[i].name]?.count ?? 0) > 1 {
                result[i].name = URL(fileURLWithPath: result[i].id).deletingLastPathComponent().lastPathComponent + "/" + result[i].name
            }
            result.sort { $0.items.count == $1.items.count ? ($0.name, $0.id) < ($1.name, $1.id) : $0.items.count > $1.items.count }
            return DayReceipt(date: result.first?.items.first.map { ReceiptDates.day($0.start) } ?? Date(), projects: result)
        }
        if changed { saveCache() }
    }

    private func parse(_ url: URL, modified: Date, size: Int, created: Date, copied: Set<UInt64>) throws -> TranscriptFile {
        var buckets: [Date: SessionDay] = [:], title: String?, customTitle: String?, uuids: Set<UInt64> = []
        var path = "Unknown project", session = url.deletingPathExtension().lastPathComponent, lastCwd: String?
        var seenTools: Set<String> = [], messageUsage: [String: (date: Date, input: Int, output: Int)] = [:]
        try Self.jsonLines(url) { object in
            let type = object["type"] as? String ?? ""
            if let cwd = object["cwd"] as? String, cwd != lastCwd { lastCwd = cwd; path = Self.projectPath(cwd) }
            if let id = object["sessionId"] as? String { session = id }
            if type == "custom-title", let value = object["customTitle"] as? String { customTitle = Self.safeTitle(value) }
            if type == "ai-title" || type == "summary" {
                if let value = (object["aiTitle"] ?? object["summary"]) as? String { title = Self.safeTitle(value) }
            }
            guard type == "user" || type == "assistant" else { return }
            if let uuid = (object["uuid"] as? String).map(Self.lineID) { uuids.insert(uuid); if copied.contains(uuid) { return } }
            guard let time = timestamp(object["timestamp"]) else { return }
            let date = ReceiptDates.day(time)
            var bucket = buckets[date] ?? SessionDay(path: path, session: session, date: date, start: time)
            bucket.path = path; bucket.session = session; bucket.start = min(bucket.start, time)
            let message = object["message"] as? [String: Any] ?? [:]
            let content = message["content"]
            if type == "user", object["isMeta"] as? Bool != true {
                // Prompt text only decides whether this is work; it never enters a receipt or cache.
                let text = (content as? String) ?? (content as? [[String: Any]])?
                    .filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: " ") ?? ""
                if Self.isWorkPrompt(text) {
                    // A subagent's task prompt comes from the parent agent, not the user.
                    if object["isSidechain"] as? Bool == true { bucket.subagentPrompts += 1 }
                    else { bucket.prompts += 1; bucket.activity.hours[Calendar.current.component(.hour, from: time)] += 1 }
                }
            }
            if type == "assistant" {
                let id = message["id"] as? String ?? object["uuid"] as? String ?? UUID().uuidString
                if let usage = message["usage"] as? [String: Any] {
                    let input = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                        .reduce(0) { WorkCount.add($0, WorkCount.read(usage[$1])) }
                    let output = WorkCount.read(usage["output_tokens"])
                    let previous = messageUsage[id] ?? (date: date, input: 0, output: 0)
                    let newInput = max(input, previous.input), newOutput = max(output, previous.output)
                    if previous.date == date {
                        bucket.activity.inputTokens = WorkCount.add(bucket.activity.inputTokens, newInput - previous.input)
                        bucket.activity.outputTokens = WorkCount.add(bucket.activity.outputTokens, newOutput - previous.output)
                    } else if var earlier = buckets[previous.date] {
                        earlier.activity.inputTokens = WorkCount.add(earlier.activity.inputTokens, newInput - previous.input)
                        earlier.activity.outputTokens = WorkCount.add(earlier.activity.outputTokens, newOutput - previous.output)
                        buckets[previous.date] = earlier
                    }
                    messageUsage[id] = (previous.date, newInput, newOutput)
                }
                for block in content as? [[String: Any]] ?? [] where block["type"] as? String == "tool_use" {
                    if let id = block["id"] as? String, !seenTools.insert(id).inserted { continue }
                    bucket.recordTool(block["name"] as? String ?? "", input: block["input"] as? [String: Any] ?? [:])
                    bucket.activity.hours[Calendar.current.component(.hour, from: time)] += 1
                }
            }
            buckets[date] = bucket
        }
        return TranscriptFile(modified: modified, size: size, buckets: Array(buckets.values), title: customTitle ?? title,
            created: created, uuids: uuids, copied: copied)
    }
    // Fast path for the common "YYYY-MM-DDTHH:MM:SS[.fff]Z"; ICU date parsing was half of scan time.
    static func utcTimestamp(_ text: String) -> Date? {
        text.withCString { start -> Date? in
            var fields = tm()
            guard let rest = strptime(start, "%Y-%m-%dT%H:%M:%S", &fields) else { return nil }
            var cursor = UnsafePointer(rest), fraction = 0.0, scale = 0.1
            if cursor.pointee == 46 {  // "."
                cursor += 1
                while (48...57).contains(cursor.pointee) { fraction += Double(cursor.pointee - 48) * scale; scale /= 10; cursor += 1 }
            }
            guard cursor.pointee == 90, cursor[1] == 0 else { return nil }  // "Z", then the end
            return Date(timeIntervalSince1970: Double(timegm(&fields)) + fraction)
        }
    }
    func timestamp(_ value: Any?) -> Date? {
        if let text = value as? String { return Self.utcTimestamp(text) ?? fractional.date(from: text) ?? iso.date(from: text) }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            let seconds = number.doubleValue
            if seconds.isFinite && seconds > 0 && seconds < 32_503_680_000 { return Date(timeIntervalSince1970: seconds) }
        }
        return nil
    }
    static let recordLimit = 32 * 1024 * 1024
    static func boundedData(_ url: URL, limit: Int = recordLimit) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw HistoryReadError.tooLarge }
        return data
    }
    /// Returns the bytes read: for a `.zst` file, its decompressed bytes, which pass through the same record limit.
    @discardableResult
    static func jsonLines(_ url: URL, consume: ([String: Any]) -> Void) throws -> Int {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let zstd = url.pathExtension == "zst" ? try ZstdStream(file) : nil
        let next: () throws -> Data? = zstd?.read ?? { try file.read(upToCount: 128 * 1024) }
        var pending = Data(), searched = 0, total = 0
        func line(_ data: Data) throws {
            guard data.count <= recordLimit else { throw HistoryReadError.tooLarge }
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { consume(object) }
        }
        // Drain each chunk's autoreleased buffers and parsed lines; without the pool a full scan peaked at 6.5 GB.
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let data = try next(), !data.isEmpty else { return false }
            total += data.count
            pending.append(data)
            // memchr over raw bytes: generic Data searching and slicing dominated large transcript scans.
            let consumed = try pending.withUnsafeBytes { bytes throws -> Int in
                guard let base = bytes.baseAddress else { return 0 }
                // Resume where the last chunk's search stopped, so a line spanning many chunks is searched once.
                var start = 0, from = searched
                while let newline = memchr(base + from, 10, bytes.count - from) {
                    let end = base.distance(to: UnsafeRawPointer(newline))
                    guard end - start <= recordLimit else { throw HistoryReadError.tooLarge }
                    try line(Data(bytes: base + start, count: end - start)); start = end + 1; from = start
                }
                return start
            }
            pending.removeSubrange(pending.startIndex..<pending.startIndex + consumed)
            searched = pending.count
            guard pending.count <= recordLimit else { throw HistoryReadError.tooLarge }
            return true
        }) {}
        if !pending.isEmpty { try line(pending) }
        return total
    }
    static func isWorkPrompt(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return false }
        let system = ["<task-notification", "<command-", "<local-command-", "<system-reminder", "[request interrupted",
            "this session is being continued", "base directory for this skill", "# agents.md instructions", "<environment_context>", "<permissions instructions", "<user_instructions>",
            "<recommended_plugins", "<turn_aborted", "<bash-input", "<bash-stdout", "<bash-stderr"]
        if system.contains(where: { text.hasPrefix($0) }) { return false }
        return !["continue", "keep going", "yes", "yep", "yeah", "ok", "okay", "sure", "go ahead", "proceed", "done", "stop", "retry", "thanks"].contains(text)
    }
    // Generated titles occasionally contain paths. Keep only their final file/folder name.
    // A path cannot follow a word character, dot, or slash, so "client/server", "src/app.ts", and https URLs stay intact.
    // Prose connectors end an unquoted path; quote directory names that contain those words.
    private static let titlePath = try! NSRegularExpression(pattern: #"(?<![\w.~/-])(?:file://)?~?/(?!/)(?:[^/\s<>\"']+/|[^/.\s<>\"']+(?:[ \t]+(?!(?i:and|or|with|without|to|from|versus|vs|in|for|against|using|via|then|on|at|alongside|plus)\b)[^/.\s<>\"']+)+/)*[^\s<>\"']+"#)
    private static let quotedTitlePath = try! NSRegularExpression(pattern: #"([\"'])((?:file://)?~?/(?!/)[^\r\n]*?)\1"#)
    static func safeTitle(_ text: String) -> String? {
        let flattened = text.components(separatedBy: .newlines).joined(separator: " ")
        var result = flattened
        // Quotes delimit names with arbitrary spaces/dots; unquoted prose after a filename stays prose.
        for (pattern, group) in [(quotedTitlePath, 2), (titlePath, 0)] {
            for match in pattern.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let range = Range(match.range(at: group), in: result) else { continue }
                let path = String(result[range])
                let name = path.hasPrefix("file://") ? URL(string: path)?.lastPathComponent : nil
                result.replaceSubrange(range, with: name ?? URL(fileURLWithPath: path).lastPathComponent)
            }
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty || result.lowercased() == "untitled session" ? nil : String(result.prefix(200))
    }
}
