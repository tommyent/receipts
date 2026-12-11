import Foundation
import SQLite3
import PDFKit

let root = FileManager.default.temporaryDirectory.appendingPathComponent("receipt-check-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let project = root.appendingPathComponent("project")
try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
let file = project.appendingPathComponent("session.jsonl")
let first = ReceiptDates.parse("2026-09-22")!, second = ReceiptDates.parse("2026-09-23")!
func event(_ type: String, _ timestamp: String, _ extra: [String: Any] = [:], cwd: String = "/Work/payroll", session: String = "main") -> [String: Any] {
    var result: [String: Any] = ["type": type, "timestamp": timestamp, "cwd": cwd, "sessionId": session]
    result.merge(extra) { _, new in new }; return result
}
func tool(_ id: String, _ name: String, _ input: [String: Any]) -> [String: Any] {
    ["type": "tool_use", "id": id, "name": name, "input": input]
}
func assistant(_ id: String, _ tools: [[String: Any]], output: Int = 2) -> [String: Any] {
    ["message": ["id": id, "model": "claude-test", "content": tools,
        "usage": ["input_tokens": 10, "output_tokens": output, "cache_read_input_tokens": 30, "cache_creation_input_tokens": 20]]]
}
func encode(_ objects: [[String: Any]]) throws -> Data {
    var data = Data()
    for object in objects { data.append(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])); data.append(10) }
    return data
}
let edit = tool("edit-1", "Edit", ["file_path": "/Work/payroll/private/server.swift", "old_string": "a", "new_string": "b"])
let objects: [[String: Any]] = [
    event("user", "2026-09-22T13:00:00.000Z", ["message": ["content": "PRIVATE PROMPT MUST NEVER BE DISPLAYED"]]),
    event("assistant", "2026-09-22T13:01:00Z", assistant("message-1", [edit])),
    event("assistant", "2026-09-22T13:01:01Z", assistant("message-1", [edit], output: 5)),
    event("user", "2026-09-23T13:00:00Z", ["message": ["content": "PRIVATE SECOND DAY"]]),
    event("assistant", "2026-09-23T13:02:00Z", assistant("message-2", [tool("read-1", "Read", ["file_path": "/Work/payroll/private/config.json"])])),
    ["type": "ai-title", "aiTitle": "Fix /Users/private/client/server.swift retries", "sessionId": "main"]
]
var original = try encode(objects)
original.append(Data("not valid json\n{\"type\":\"unfinished".utf8))
try original.write(to: file)
let store = TranscriptStore(root: root)
store.scan()
assert(store.folderExists && store.warnings.isEmpty)
let day = store.receipt(on: first)
assert(day.projects.count == 1 && day.itemCount == 1)
assert(day.projects[0].name == "payroll")
assert(day.projects[0].items[0].title == "Fix server.swift retries")
assert(day.activity.edits == 1 && day.activity.inputTokens == 60 && day.activity.outputTokens == 5)
assert(day.activity.files == ["server.swift"])
assert(!day.text().contains("PRIVATE") && !day.text().contains("/Users") && !day.text().contains("/Work"))
assert(store.receipt(on: second).itemCount == 1)
assert(store.receipt(on: second).activity.reads == 1)
assert(store.days(from: first, to: second).count == 2)
assert(day.text(markdown: true).contains("### payroll\n- Fix server.swift retries"))
let unchanged = try Data(contentsOf: file)
assert(unchanged == original, "scanning must never write to history")
store.scan()
assert(store.receipt(on: first).activity.edits == 1, "cache refresh must not double-count")

let worktree = project.appendingPathComponent("agent.jsonl")
try encode([
    event("assistant", "2026-09-22T14:00:00Z", assistant("agent-message", [tool("write-1", "Write", ["file_path": "/Work/payroll/.claude/worktrees/a/test.swift", "content": "private code"])]),
        cwd: "/Work/payroll/.claude/worktrees/a", session: "agent"),
    ["type": "custom-title", "customTitle": "Add regression check", "sessionId": "agent"]
]).write(to: worktree)
store.scan()
let combined = store.receipt(on: first)
assert(combined.projects.count == 1 && combined.itemCount == 2)
assert(combined.projects[0].name == "payroll" && combined.activity.writes == 1)
assert(TranscriptStore.projectPath("/Work/payroll/.worktrees/fix") == "/Work/payroll")

let untitled = project.appendingPathComponent("untitled.jsonl")
try encode([
    event("assistant", "2026-09-22T16:00:00Z", assistant("fallback", [tool("read-only", "Read", ["file_path": "/Work/docs/private/intro.md"])]), cwd: "/Work/docs", session: "fallback")
]).write(to: untitled)
store.scan()
assert(store.receipt(on: first).projects.first?.name == "payroll", "busiest project must come first")
let untitledItem = store.receipt(on: first).projects.last!.items.first!
assert(untitledItem.title == "Work session" && !untitledItem.named)
assert(untitledItem.details.contains("1 read") && untitledItem.details.contains("intro.md"))
assert(!untitledItem.details.contains("/Work") && !untitledItem.details.contains("PRIVATE"))
// The line under each title says what the session did: changes (or reads), commands, up to two file names, else tokens.
assert(untitledItem.evidence == "1 read · intro.md" && store.receipt(on: first).projects[0].items[0].evidence == "1 change · server.swift")
var busy = Activity(); busy.edits = 2; busy.writes = 1; busy.reads = 4; busy.commands = 1; busy.files = ["d.swift", "a.swift", "c.swift", "b.swift"]
assert(WorkItem(id: "busy", title: "Busy", named: true, start: first, activity: busy).evidence == "3 changes · 1 command · a.swift +3")
assert(WorkItem(id: "idle", title: "Idle", named: false, start: first, activity: Activity()).evidence.isEmpty)
assert(store.receipt(on: first).text().contains("Work session"))
let updated = try encode([
    event("assistant", "2026-09-22T16:00:00Z", assistant("fallback", [tool("read-only", "Read", ["file_path": "/Work/docs/private/intro.md"])]), cwd: "/Work/docs", session: "fallback"),
    ["type": "ai-title", "aiTitle": "Generated title", "sessionId": "fallback"],
    ["type": "custom-title", "customTitle": "Custom title wins", "sessionId": "fallback"]
])
try updated.write(to: untitled)
store.scan()
assert(store.receipt(on: first).projects.last?.items.first?.title == "Custom title wins")

let system = project.appendingPathComponent("system.jsonl")
try encode([
    event("user", "2026-09-22T13:00:00Z", ["message": ["content": "<task-notification>private system message</task-notification>"]], cwd: "/Work/system", session: "system"),
    event("user", "2026-09-22T13:00:00Z", ["message": ["content": "continue"]], cwd: "/Work/system", session: "system")
]).write(to: system)
store.scan()
assert(!store.receipt(on: first).projects.contains { $0.name == "system" })

let midnight = project.appendingPathComponent("midnight.jsonl")
try encode([
    event("user", "2026-09-23T03:59:00Z", ["message": ["content": "Work before midnight"]], cwd: "/Work/night", session: "night"),
    event("user", "2026-09-23T04:01:00Z", ["message": ["content": "Work after midnight"]], cwd: "/Work/night", session: "night")
]).write(to: midnight)
store.scan()
assert(store.receipt(on: first).projects.contains { $0.name == "night" })
assert(store.receipt(on: second).projects.contains { $0.name == "night" })
// The Dashboard counts a session once however many days it spans; demo sessions are distinct per day and item.
let spanned = store.days(from: first, to: second)
assert(spanned.reduce(0) { $0 + $1.itemCount } == 6 && DayReceipt.sessions(spanned) == 4, "main and night span both days")
assert(DayReceipt.sessions([DayReceipt.demo(date: first)]) == DayReceipt.demo(date: first).itemCount)
assert(DayReceipt.sessions([DayReceipt.demo(date: first), DayReceipt.demo(date: second)]) == 2 * DayReceipt.demo(date: first).itemCount)
// A text-only answer after midnight to a request made before it keeps that day's row, so its tokens reach the totals.
let lateRoot = root.appendingPathComponent("late")
try FileManager.default.createDirectory(at: lateRoot, withIntermediateDirectories: true)
try encode([event("user", "2026-09-23T03:58:00Z", ["message": ["content": "Request before midnight"]], cwd: "/Work/late", session: "late"),
    event("assistant", "2026-09-23T04:02:00Z", assistant("late-answer", [["type": "text", "text": "PRIVATE ANSWER"]]), cwd: "/Work/late", session: "late")])
    .write(to: lateRoot.appendingPathComponent("late.jsonl"))
let late = TranscriptStore(root: lateRoot); late.scan()
let lateAnswer = late.receipt(on: second).projects.first?.items.first
assert(late.receipt(on: first).itemCount == 1 && lateAnswer?.requests == 0, "the answer's day keeps the session's row")
assert(lateAnswer?.activity.inputTokens == 60 && lateAnswer?.activity.outputTokens == 2, "tokens after midnight must not disappear")
assert(lateAnswer?.evidence.hasSuffix(" tokens") == true && lateAnswer?.evidence.hasPrefix("62") == true, "a token-only row says how much it used")
var hourly = Activity()
hourly.hours[10] = 8
assert(hourly.hourSummary(10, from: first, to: first).contains("10:00–10:59 · 8 requests + tool calls"))
assert(hourly.hourSummary(23, from: first, to: second).contains("23:00–23:59 · 0 requests + tool calls"))
assert(hourly.hourSummary(10, from: first, to: second).contains("Tue, Sep 22 2026 — Wed, Sep 23 2026"))
hourly.hours[11] = 1
assert(hourly.hourSummary(11, from: first, to: first).contains("11:00–11:59 · 1 request or tool call · "))
// Cached formatters are reused and still follow a time-zone change.
assert(ReceiptDates.formatter("HH:mm") === ReceiptDates.formatter("HH:mm"))
let zone = NSTimeZone.default, noon = ISO8601DateFormatter().date(from: "2026-09-22T12:00:00Z")!
NSTimeZone.default = TimeZone(identifier: "UTC")!; let utcHour = ReceiptDates.formatter("HH:mm").string(from: noon)
NSTimeZone.default = TimeZone(identifier: "Asia/Tokyo")!; let tokyoHour = ReceiptDates.formatter("HH:mm").string(from: noon)
NSTimeZone.default = zone
assert(utcHour == "12:00" && tokyoHour == "21:00", "\(utcHour) \(tokyoHour)")
assert(ReceiptDates.parse("2026-02-30") == nil && ReceiptDates.parse("2026-9-22") == nil)
assert(ReceiptDates.iso(ReceiptDates.adding(1, to: ReceiptDates.parse("2026-03-08")!)) == "2026-03-09")
let absent = TranscriptStore(root: root.appendingPathComponent("missing"))
absent.scan(); assert(!absent.folderExists && absent.receipts.isEmpty)
assert(DayReceipt.statement([]) == "No activity recorded in this range.")

// Titles lose absolute paths only; ordinary slashes, relative paths, and URLs stay readable.
for (title, expected) in [("Fix client/server sync", "Fix client/server sync"), ("Update CI/CD pipeline", "Update CI/CD pipeline"),
                          ("Refactor src/app/main.swift", "Refactor src/app/main.swift"), ("Read https://example.com/docs/api", "Read https://example.com/docs/api"),
                          ("Look at ~/work/app.py", "Look at app.py"), ("Set HOME=/Users/private/home", "Set HOME=home"),
                          ("Open @/Users/private/a.ts", "Open @a.ts"), ("See file:///Users/private/notes.md", "See notes.md"),
                          ("Check (\"/Users/private/x.swift\")", "Check (\"x.swift\")"),
                          ("Read /Work/Client Alpha/secret.swift retries", "Read secret.swift retries"),
                          ("Read /Work/Client Alpha/Beta Gamma/secret.swift", "Read secret.swift"),
                          ("Read /Work/client alpha/secret.swift", "Read secret.swift"),
                          ("Read '/Work/Research and Development/file.swift'", "Read 'file.swift'"),
                          ("Compare /Work/Project with src/app.swift", "Compare Project with src/app.swift"),
                          ("Compare /Work/receipt with Sources/ReceiptCore.swift", "Compare receipt with Sources/ReceiptCore.swift"),
                          ("Compare /Work/Project With Sources/ReceiptCore.swift", "Compare Project With Sources/ReceiptCore.swift"),
                          ("Compare /Work/Project and Tests/main.swift", "Compare Project and Tests/main.swift"),
                          ("Read '/Work/lower case/file name.swift' next", "Read 'file name.swift' next"),
                          ("Compare /Work/project using src/app.swift", "Compare project using src/app.swift"),
                          ("Read '/Work/Client v1.0/file name.swift' next", "Read 'file name.swift' next"),
                          ("Read file:///Work/Client%20Alpha/file%20name.swift", "Read file name.swift"),
                          ("Fix /Work/private/file.swift and src/app.ts", "Fix file.swift and src/app.ts")]
{
    assert(TranscriptStore.safeTitle(title) == expected, "\(title) -> \(TranscriptStore.safeTitle(title) ?? "nil")")
}
assert(TranscriptStore.safeTitle("password=synthetic-secret") == "password=synthetic-secret", "path shortening is not secret redaction")

// Subagent task prompts are not user requests, but their sessions and tool calls stay on the receipt.
let delegatedRoot = root.appendingPathComponent("delegated")
try FileManager.default.createDirectory(at: delegatedRoot.appendingPathComponent("parent/subagents"), withIntermediateDirectories: true)
try encode([event("user", "2026-09-22T13:00:00Z", ["message": ["content": "Parent request"]], cwd: "/Work/delegate", session: "parent")])
    .write(to: delegatedRoot.appendingPathComponent("parent.jsonl"))
try encode([
    event("user", "2026-09-22T13:01:00Z", ["isSidechain": true, "message": ["content": "Search for the retry logic"]], cwd: "/Work/delegate", session: "parent"),
    event("assistant", "2026-09-22T13:02:00Z", assistant("subagent", [tool("grep", "Grep", ["pattern": "retry"])]).merging(["isSidechain": true]) { $1 },
        cwd: "/Work/elsewhere", session: "parent"),
    event("user", "2026-09-23T13:00:00Z", ["isSidechain": true, "message": ["content": "Search after midnight"]], cwd: "/Work/delegate", session: "parent")
]).write(to: delegatedRoot.appendingPathComponent("parent/subagents/agent-1.jsonl"))
let delegated = TranscriptStore(root: delegatedRoot); delegated.scan()
let parentItem = delegated.receipt(on: first).projects[0].items[0]
assert(delegated.receipt(on: first).itemCount == 1 && parentItem.requests == 1, "a subagent prompt must not count as a request")
assert(delegated.receipt(on: first).projects.map(\.name) == ["delegate"], "a subagent ending the day elsewhere must not split its session")
assert(parentItem.activity.hours.reduce(0, +) == 2, "the subagent's tool call still counts")
assert(delegated.receipt(on: second).itemCount == 1, "a subagent-only day keeps its session row")

// A fork or resume copies older lines verbatim under a new session; the older transcript keeps them, the fork keeps only new work.
let forkRoot = root.appendingPathComponent("fork")
try FileManager.default.createDirectory(at: forkRoot, withIntermediateDirectories: true)
let parentLines = [
    event("user", "2026-09-22T13:00:00Z", ["uuid": "u1", "message": ["content": "First request"]], cwd: "/Work/fork", session: "s1"),
    event("assistant", "2026-09-22T13:01:00Z", assistant("m1", [tool("fork-edit", "Edit", ["file_path": "/Work/fork/app.swift"])]).merging(["uuid": "u2"]) { $1 },
        cwd: "/Work/fork", session: "s1"),
    event("user", "2026-09-22T13:02:00Z", ["uuid": "u3", "message": ["content": "Second request"]], cwd: "/Work/fork", session: "s1")]
var copiedLines = parentLines.map { $0.merging(["sessionId": "s2"]) { $1 } }
copiedLines[1]["cwd"] = "/Work/elsewhere"
let parentFile = forkRoot.appendingPathComponent("s1.jsonl"), forkFile = forkRoot.appendingPathComponent("s2.jsonl")
try encode(parentLines).write(to: parentFile)
try encode(copiedLines + [event("user", "2026-09-23T13:00:00Z", ["uuid": "u4", "message": ["content": "Fork request"]], cwd: "/Work/fork", session: "s2")])
    .write(to: forkFile)
try FileManager.default.setAttributes([.creationDate: first], ofItemAtPath: parentFile.path)
try FileManager.default.setAttributes([.creationDate: second], ofItemAtPath: forkFile.path)
let forks = TranscriptStore(root: forkRoot)
func forkItems() -> [WorkItem] { forks.days(from: first, to: second).flatMap(\.projects).flatMap(\.items) }
for _ in 0..<2 {  // the second scan reuses the cache
    forks.scan()
    let items = forkItems(), activity = items.reduce(into: Activity()) { $0.add($1.activity) }
    assert(items.map(\.id) == ["Claude Code:s1", "Claude Code:s2"], "copied lines alone must not give the fork a row: \(items.map(\.id))")
    assert(items.map(\.requests) == [2, 1] && activity.edits == 1 && activity.inputTokens == 60 && activity.outputTokens == 2)
    assert(forks.receipt(on: second).activity.inputTokens == 0 && forks.receipt(on: first).projects.map(\.name) == ["fork"])
}
try FileManager.default.removeItem(at: parentFile)
forks.scan()
let orphaned = forkItems()
assert(orphaned.map(\.id) == ["Claude Code:s2", "Claude Code:s2"] && orphaned.map(\.requests) == [2, 1], "with the original gone, the fork's copies count once")
assert(orphaned.reduce(0) { $0 + $1.activity.edits } == 1 && forks.receipt(on: first).activity.inputTokens == 60)

// Persisted parse cache. An unreadable file proves a warm store never re-read it; a same-size edit with its old
// modification date restored tells a reused cache ("Title A") from a rebuild ("Title B").
let cacheRoot = root.appendingPathComponent("cached"), cacheFile = root.appendingPathComponent("cache/ParseCache.json")
try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
let cachedA = cacheRoot.appendingPathComponent("a.jsonl"), cachedB = cacheRoot.appendingPathComponent("b.jsonl")
try encode([event("user", "2026-09-22T13:00:00Z", ["message": ["content": "PRIVATE CACHED PROMPT"]], cwd: "/Work/cached", session: "a"),
    event("assistant", "2026-09-22T13:01:00Z", assistant("cached", [tool("cached-edit", "Edit", ["file_path": "/Work/cached/a.swift"])]), cwd: "/Work/cached", session: "a"),
    ["type": "ai-title", "aiTitle": "Title A", "sessionId": "a"]]).write(to: cachedA)
try encode([event("user", "2026-09-22T14:00:00Z", ["message": ["content": "PRIVATE OTHER PROMPT"]], cwd: "/Work/cached", session: "b")]).write(to: cachedB)
let staleDate = first.addingTimeInterval(20 * 3600)  // whole seconds, so restoring it later is exact
try FileManager.default.setAttributes([.modificationDate: staleDate], ofItemAtPath: cachedA.path)
func permit(_ url: URL, _ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
func coldStore() -> TranscriptStore { let store = TranscriptStore(root: cacheRoot); store.scan(); return store }
func warmStore() -> TranscriptStore { let store = TranscriptStore(root: cacheRoot, cacheURL: cacheFile); store.scan(); return store }
func item(_ store: TranscriptStore, _ session: String) -> WorkItem? { store.receipt(on: first).projects.flatMap(\.items).first { $0.id == "Claude Code:" + session } }
func cacheModified() throws -> Date? { try cacheFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
let writer = warmStore()
assert(FileManager.default.fileExists(atPath: cacheFile.path) && writer.receipts == coldStore().receipts)
func permissions(_ url: URL) -> Int { (try! FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue }
assert(permissions(cacheFile) == 0o600 && permissions(cacheFile.deletingLastPathComponent()) == 0o700)
try permit(cacheFile, 0o644); try permit(cacheFile.deletingLastPathComponent(), 0o755)
_ = warmStore()
assert(permissions(cacheFile) == 0o600 && permissions(cacheFile.deletingLastPathComponent()) == 0o700)
let cacheText = String(decoding: try Data(contentsOf: cacheFile), as: UTF8.self)
assert(!cacheText.contains("PRIVATE"), "the cache never holds prompt text")
try permit(cachedA, 0); try permit(cachedB, 0)
let reader = warmStore()
try permit(cachedA, 0o644); try permit(cachedB, 0o644)
assert(reader.receipts == writer.receipts && reader.warnings.isEmpty, "a warm load re-reads nothing: \(reader.warnings)")
let written = try cacheModified()
reader.scan(); writer.scan()
let rewritten = try cacheModified()
assert(rewritten == written, "a scan that changes nothing does not rewrite the cache")
// Only the changed file re-parses (the other stays unreadable), and totals stay right.
try (Data(contentsOf: cachedB) + encode([event("user", "2026-09-22T15:00:00Z", ["message": ["content": "PRIVATE MORE"]], cwd: "/Work/cached", session: "b")])).write(to: cachedB)
try permit(cachedA, 0)
let grown = warmStore()
try permit(cachedA, 0o644)
assert(grown.warnings.isEmpty && item(grown, "b")?.requests == 2 && item(grown, "a")?.requests == 1 && item(grown, "a")?.activity.edits == 1)
assert(grown.receipts == coldStore().receipts)
// A same-size edit with the old modification date: a valid cache keeps its parse; a wrong version, another time zone,
// or a damaged or unreadable cache rebuilds from history, matching a cold parse.
try Data(String(decoding: try Data(contentsOf: cachedA), as: UTF8.self).replacingOccurrences(of: "Title A", with: "Title B").utf8).write(to: cachedA)
try FileManager.default.setAttributes([.modificationDate: staleDate], ofItemAtPath: cachedA.path)
let stale = try Data(contentsOf: cacheFile)
assert(item(warmStore(), "a")?.title == "Title A", "a valid cache is reused")
var bumped = try JSONDecoder().decode(ParseCache.self, from: stale); bumped.parserVersion += 1
let damaged: [(String, Data)] = [("parser version", try JSONEncoder().encode(bumped)), ("partial write", stale.prefix(stale.count / 2)), ("corrupt", Data("{\"parserVersion\":".utf8)), ("empty", Data())]
for (label, bytes) in damaged {
    try bytes.write(to: cacheFile)
    let rebuilt = warmStore()
    assert(item(rebuilt, "a")?.title == "Title B" && rebuilt.receipts == coldStore().receipts && rebuilt.warnings.isEmpty, label)
}
for invalidHours in [[], [0], Array(repeating: 0, count: 25), [-1] + Array(repeating: 0, count: 23)] {
    var invalid = try JSONDecoder().decode(ParseCache.self, from: stale)
    for key in invalid.files.keys { invalid.files[key]!.buckets[0].activity.hours = invalidHours }
    try JSONEncoder().encode(invalid).write(to: cacheFile)
    let rebuilt = warmStore()
    assert(rebuilt.receipt(on: first).activity == coldStore().receipt(on: first).activity, "invalid hours rebuild rather than trap")
    assert(item(rebuilt, "a")?.title == "Title B")
}
for wrongKey in [true, false] {
    var invalid = try JSONDecoder().decode(ParseCache.self, from: stale)
    for key in invalid.files.keys {
        if wrongKey { invalid.files[key]!.buckets[0].date += 3600 }
        else { invalid.files[key]!.buckets[0].start = ReceiptDates.adding(1, to: invalid.files[key]!.buckets[0].start) }
    }
    try JSONEncoder().encode(invalid).write(to: cacheFile)
    let rebuilt = warmStore()
    assert(rebuilt.receipts == coldStore().receipts && item(rebuilt, "a")?.title == "Title B" && rebuilt.warnings.isEmpty,
           wrongKey ? "non-midnight cache key rebuilds" : "start on another cache day rebuilds")
}
var negative = try JSONDecoder().decode(ParseCache.self, from: stale)
for key in negative.files.keys { negative.files[key]!.buckets[0].activity.inputTokens = -1 }
try JSONEncoder().encode(negative).write(to: cacheFile)
assert(warmStore().receipts == coldStore().receipts, "negative cached counters rebuild")
try stale.write(to: cacheFile); try permit(cacheFile, 0)
assert(item(warmStore(), "a")?.title == "Title B", "an unreadable cache is rebuilt")
try permit(cacheFile, 0o644); try stale.write(to: cacheFile)
let cacheZone = NSTimeZone.default
NSTimeZone.default = TimeZone(identifier: "Asia/Tokyo")!
let otherZone = warmStore()
assert(item(otherZone, "a")?.title == "Title B" && otherZone.receipts == coldStore().receipts, "a cache from another time zone is rebuilt")
NSTimeZone.default = cacheZone
// A time-zone change while running discards the file too; the next scan writes it again.
let running = warmStore()
running.forgetParsedFiles()
assert(!FileManager.default.fileExists(atPath: cacheFile.path))
running.scan()
assert(FileManager.default.fileExists(atPath: cacheFile.path) && running.receipts == coldStore().receipts)
// A deleted transcript leaves the receipt and the cache the next scan writes.
try FileManager.default.removeItem(at: cachedB)
running.scan()
let evicted = try JSONDecoder().decode(ParseCache.self, from: Data(contentsOf: cacheFile))
let cachedNames = evicted.files.keys.map { URL(fileURLWithPath: $0).lastPathComponent }  // the walk reports /private/var for /var
assert(item(running, "b") == nil && cachedNames == ["a.jsonl"], "\(cachedNames)")
assert(item(warmStore(), "b") == nil)
// Fork dedupe survives a warm start: the older transcript comes from the cache (it is unreadable) while the fork grows.
let cachedForks = root.appendingPathComponent("cachedfork"), forkCache = root.appendingPathComponent("cache/forks.json")
try FileManager.default.createDirectory(at: cachedForks, withIntermediateDirectories: true)
let cachedParent = cachedForks.appendingPathComponent("s1.jsonl"), cachedFork = cachedForks.appendingPathComponent("s2.jsonl")
try encode(parentLines).write(to: cachedParent)
try encode(copiedLines + [event("user", "2026-09-23T13:00:00Z", ["uuid": "u4", "message": ["content": "Fork request"]], cwd: "/Work/fork", session: "s2")]).write(to: cachedFork)
try FileManager.default.setAttributes([.creationDate: first], ofItemAtPath: cachedParent.path)
try FileManager.default.setAttributes([.creationDate: second], ofItemAtPath: cachedFork.path)
TranscriptStore(root: cachedForks, cacheURL: forkCache).scan()
let appender = try FileHandle(forWritingTo: cachedFork)
try appender.seekToEnd(); try appender.write(contentsOf: encode([event("user", "2026-09-23T14:00:00Z", ["uuid": "u5", "message": ["content": "More fork work"]], cwd: "/Work/fork", session: "s2")])); try appender.close()
try permit(cachedParent, 0)
let warmForks = TranscriptStore(root: cachedForks, cacheURL: forkCache); warmForks.scan()
try permit(cachedParent, 0o644)
let warmForkItems = warmForks.days(from: first, to: second).flatMap(\.projects).flatMap(\.items)
assert(warmForks.warnings.isEmpty && warmForkItems.map(\.id) == ["Claude Code:s1", "Claude Code:s2"] && warmForkItems.map(\.requests) == [2, 2])
assert(warmForkItems.reduce(0) { $0 + $1.activity.edits } == 1 && warmForks.receipt(on: first).activity.inputTokens == 60)
let coldForks = TranscriptStore(root: cachedForks); coldForks.scan()
assert(warmForks.receipts == coldForks.receipts, "copied lines count once when the older transcript comes from the cache")

// Sessions started from / get a readable project name.
let rootFolder = root.appendingPathComponent("rootfolder")
try FileManager.default.createDirectory(at: rootFolder, withIntermediateDirectories: true)
try encode([event("user", "2026-09-22T13:00:00Z", ["message": ["content": "Work from the root"]], cwd: "/", session: "slash")]).write(to: rootFolder.appendingPathComponent("slash.jsonl"))
let slash = TranscriptStore(root: rootFolder); slash.scan()
assert(slash.receipt(on: first).projects.map(\.name) == ["Root folder"])

// A line spanning several read chunks parses, and so do the lines around it.
let longFile = root.appendingPathComponent("long.jsonl")
try (encode([["n": 1], ["n": 2, "pad": String(repeating: "x", count: 300_000)]]) + Data("{\"n\":3}".utf8)).write(to: longFile)
var numbers: [Int] = []
try TranscriptStore.jsonLines(longFile) { numbers.append($0["n"] as? Int ?? 0) }
assert(numbers == [1, 2, 3])
let hugeRecord = root.appendingPathComponent("huge-record.jsonl")
try Data(repeating: 120, count: TranscriptStore.recordLimit + 1).write(to: hugeRecord)
do { try TranscriptStore.jsonLines(hugeRecord) { _ in }; assertionFailure("oversized unterminated record accepted") }
catch HistoryReadError.tooLarge {} catch { assertionFailure("Unexpected error: \(error)") }
do { _ = try TranscriptStore.boundedData(hugeRecord); assertionFailure("oversized whole document accepted") }
catch HistoryReadError.tooLarge {} catch { assertionFailure("Unexpected error: \(error)") }
let hugeHandle = try FileHandle(forWritingTo: hugeRecord)
try hugeHandle.seekToEnd(); try hugeHandle.write(contentsOf: Data("\n".utf8)); try hugeHandle.close()
do { try TranscriptStore.jsonLines(hugeRecord) { _ in }; assertionFailure("oversized terminated record accepted") }
catch HistoryReadError.tooLarge {} catch { assertionFailure("Unexpected error: \(error)") }
// Injected tool text is not a request.
for text in ["<recommended_plugins>x</recommended_plugins>", "<turn_aborted>", "<bash-input>ls</bash-input>", "<bash-stdout>a</bash-stdout>", "<bash-stderr>e</bash-stderr>"] {
    assert(!TranscriptStore.isWorkPrompt(text), text)
}
assert(TranscriptStore.isWorkPrompt("Fix the build"))

// A failed re-read keeps the last good session instead of dropping it.
let failureRoot = root.appendingPathComponent("failure")
try FileManager.default.createDirectory(at: failureRoot, withIntermediateDirectories: true)
let failingFile = failureRoot.appendingPathComponent("session.jsonl")
try encode([event("user", "2026-09-22T13:00:00Z", ["message": ["content": "Keep this work"]], cwd: "/Work/kept", session: "kept")]).write(to: failingFile)
let failure = TranscriptStore(root: failureRoot); failure.scan()
try (Data(contentsOf: failingFile) + Data("{}\n".utf8)).write(to: failingFile)
try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: failingFile.path)
failure.scan()
try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: failingFile.path)
assert(failure.warnings.count == 1 && failure.receipt(on: first).itemCount == 1, "an unreadable update must keep the cached session")
let deniedFolder = failureRoot.appendingPathComponent("unreadable")
try FileManager.default.createDirectory(at: deniedFolder, withIntermediateDirectories: false)
try permit(deniedFolder, 0)
failure.scan()
try permit(deniedFolder, 0o700)
assert(failure.warnings.contains { $0.contains("Claude Code") && $0.contains("unreadable") }, "source filters must retain directory read warnings")

// One-shot exports may skip files unchanged since the first requested day.
let sinceRoot = root.appendingPathComponent("since")
try FileManager.default.createDirectory(at: sinceRoot, withIntermediateDirectories: true)
let oldFile = sinceRoot.appendingPathComponent("old.jsonl")
try encode([event("user", "2026-09-22T13:00:00Z", ["message": ["content": "Old work"]], cwd: "/Work/old", session: "old")]).write(to: oldFile)
try FileManager.default.setAttributes([.modificationDate: first.addingTimeInterval(20 * 3600)], ofItemAtPath: oldFile.path)
let recent = TranscriptStore(root: sinceRoot)
recent.scan(since: second); assert(recent.receipt(on: first).itemCount == 0, "files unchanged since the requested day are skipped")
recent.scan(since: first); assert(recent.receipt(on: first).itemCount == 1, "files changed on the requested day are read")

// The UTC fast path matches the ISO formatter; other shapes fall back to it.
let isoFractional = ISO8601DateFormatter(); isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
for text in ["2026-09-22T13:00:00.123Z", "2026-09-22T23:59:59.9Z", "2026-03-08T07:00:00.000Z"] {
    let fast = TranscriptStore.utcTimestamp(text)!
    assert(abs(fast.timeIntervalSince(isoFractional.date(from: text)!)) < 0.0005, text)
}
assert(TranscriptStore.utcTimestamp("2026-09-22T13:00:00Z") == ISO8601DateFormatter().date(from: "2026-09-22T13:00:00Z"))
assert(TranscriptStore.utcTimestamp("2026-09-22T09:00:00-04:00") == nil && TranscriptStore.utcTimestamp("2026-09-22T13:00:00.5Zx") == nil)
assert(store.timestamp("2026-09-22T09:00:00-04:00") == ISO8601DateFormatter().date(from: "2026-09-22T13:00:00Z"), "offsets use the formatter")

// Sessions that start together are ordered by ID, not by per-process dictionary order.
let tiedRoot = root.appendingPathComponent("tied")
try FileManager.default.createDirectory(at: tiedRoot, withIntermediateDirectories: true)
let tiedSessions = ["h", "c", "a", "f", "b", "g", "e", "d"]
for session in tiedSessions {
    try encode([event("user", "2026-09-22T13:00:00Z", ["message": ["content": "Tied work"]], cwd: "/Work/tied", session: session)])
        .write(to: tiedRoot.appendingPathComponent("\(session).jsonl"))
}
let tied = TranscriptStore(root: tiedRoot); tied.scan()
assert(tied.receipt(on: first).projects[0].items.map(\.id) == tiedSessions.sorted().map { "Claude Code:" + $0 })
print("Receipt checks passed: dates, timestamps, ordering, privacy, titles, subagents, worktrees, exports, deduplication, read failures, cache refresh, and the persisted parse cache.")

let providerHome = root.appendingPathComponent("providers")
func fixture(_ relative: String, _ data: Data) throws -> URL {
    let url = providerHome.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url); return url
}
let claudeFile = try fixture(".claude/projects/shared/main.jsonl", encode([
    event("user", "2026-09-22T13:00:00Z", ["message": ["content": "PRIVATE CLAUDE PROMPT"]], cwd: "/Work/shared"),
    event("assistant", "2026-09-22T13:01:00Z", assistant("claude-shared", [tool("claude-edit", "Edit", ["file_path": "/Work/shared/claude.swift"])]), cwd: "/Work/shared"),
    ["type": "ai-title", "aiTitle": "Claude task"]]))
func codex(_ type: String, _ timestamp: String, _ payload: [String: Any]) -> [String: Any] { ["type": type, "timestamp": timestamp, "payload": payload] }
let codexFile = try fixture(".codex/sessions/2026/09/22/main.jsonl", encode([
    codex("session_meta", "2026-09-22T13:02:00Z", ["id": "main", "cwd": "/Work/shared"]),
    codex("turn_context", "2026-09-22T13:03:00Z", ["model": "codex-test"]),
    codex("response_item", "2026-09-22T13:04:00Z", ["type": "message", "role": "user", "content": [["type": "input_text", "text": "PRIVATE CODEX PROMPT"]]]),
    codex("response_item", "2026-09-22T13:05:00Z", ["type": "custom_tool_call", "name": "apply_patch", "call_id": "patch", "input": "*** Begin Patch\n*** Add File: /Work/shared/codex.swift\n+private code\n*** End Patch"]),
    codex("response_item", "2026-09-22T13:05:01Z", ["type": "custom_tool_call", "name": "apply_patch", "call_id": "patch", "input": "*** Add File: /Work/shared/codex.swift"]),
    codex("response_item", "2026-09-22T13:06:00Z", ["type": "function_call", "name": "exec_command", "call_id": "command", "arguments": "{\"cmd\":\"git commit -m test\"}"]),
    codex("token_usage_record", "2026-09-22T13:07:00Z", ["response_id": "response", "usage": ["input_tokens": 15, "output_tokens": 23]]),
    codex("event_msg", "2026-09-22T13:08:00Z", ["type": "token_count", "info": ["total_token_usage": ["input_tokens": 999, "output_tokens": 888]]]),
    codex("response_item", "2026-09-23T13:00:00Z", ["type": "message", "role": "user", "content": [["type": "input_text", "text": "PRIVATE CODEX SECOND DAY"]]]),
    codex("token_usage_record", "2026-09-23T13:01:00Z", ["response_id": "response", "usage": ["input_tokens": 25, "output_tokens": 33]])]))
let indexFile = try fixture(".codex/session_index.jsonl", encode([["id": "main", "thread_name": "Codex /Users/private/task.swift work"]]))
let archivedCopy = try fixture(".codex/archived_sessions/main.jsonl", Data(contentsOf: codexFile))
let duplicateStore = TranscriptStore(home: providerHome); duplicateStore.scan()
let duplicateItems = duplicateStore.receipt(on: first).projects.flatMap(\.items).filter { $0.id == "Codex:main" }
assert(duplicateItems.count == 1 && duplicateItems[0].requests == 1 && duplicateItems[0].activity.inputTokens == 25)
try (Data(contentsOf: codexFile) + encode([codex("response_item", "2026-09-22T16:00:00Z", ["type": "message", "role": "user", "content": [["text": "Another request"]]])])).write(to: codexFile)
duplicateStore.scan()
assert(duplicateStore.receipt(on: first).projects.flatMap(\.items).first { $0.id == "Codex:main" }?.requests == 2)
try Data(contentsOf: archivedCopy).write(to: codexFile)
// A Codex fork lists its own session_meta first, then its parent's; the work belongs to the fork.
_ = try fixture(".codex/sessions/2026/09/22/fork.jsonl", encode([
    codex("session_meta", "2026-09-22T15:00:00Z", ["id": "fork", "cwd": "/Work/codex-fork", "forked_from_id": "parent"]),
    codex("session_meta", "2026-09-22T15:00:00Z", ["id": "parent", "cwd": "/Work/codex-parent"]),
    codex("response_item", "2026-09-22T15:01:00Z", ["type": "message", "role": "user", "content": [["text": "PRIVATE FORK REQUEST"]]])]))
func grok(_ kind: String, _ minute: Int, _ value: [String: Any]) -> [String: Any] {
    var update = value; update["sessionUpdate"] = kind
    let date = ISO8601DateFormatter().date(from: "2026-09-22T14:\(String(format: "%02d", minute)):00Z")!
    return ["timestamp": Int(date.timeIntervalSince1970), "method": "session/update", "params": ["sessionId": "main", "update": update]]
}
let grokFile = try fixture(".grok/sessions/%2FWork%2Fshared/main/updates.jsonl", encode([
    grok("user_message_chunk", 0, ["content": ["type": "text", "text": "PRIVATE GROK PROMPT"], "_meta": ["promptIndex": 1]]),
    grok("tool_call", 1, ["toolCallId": "write", "rawInput": ["file_path": "/Work/shared/grok.swift", "content": "PRIVATE CODE"], "_meta": ["x.ai/tool": ["name": "write", "kind": "write"]]]),
    grok("tool_call_update", 2, ["toolCallId": "write", "_meta": ["x.ai/tool": ["version": 1]]]),
    grok("tool_call", 3, ["toolCallId": "read", "rawInput": ["target_file": "/Work/shared/config.json"], "_meta": ["x.ai/tool": ["name": "read_file", "kind": "read"]]]),
    grok("tool_call", 3, ["toolCallId": "edit", "kind": "edit", "rawInput": ["file_path": "/Work/shared/grok.swift", "old_string": "PRIVATE", "new_string": "PRIVATE"],
        "_meta": ["x.ai/tool": ["name": "search_replace", "kind": "edit"]]]),
    grok("turn_completed", 4, ["prompt_id": 1, "usage": ["inputTokens": 100, "outputTokens": 20, "cachedReadTokens": 50, "totalTokens": 120]]),
    grok("turn_completed", 5, ["prompt_id": 1, "usage": ["inputTokens": 100, "outputTokens": 20]])]))
let grokSummary = try fixture(".grok/sessions/%2FWork%2Fshared/main/summary.json", JSONSerialization.data(withJSONObject: ["info": ["id": "main", "cwd": "/Work/shared"], "generated_title": "Grok task", "current_model_id": "grok-test"]))
func varint(_ value: UInt64) -> Data {
    var value = value, result = Data()
    repeat { let byte = UInt8(value & 127); value >>= 7; result.append(byte | (value > 0 ? 128 : 0)) } while value > 0
    return result
}
func proto(_ field: Int, _ value: Data) -> Data { varint(UInt64(field << 3 | 2)) + varint(UInt64(value.count)) + value }
func protoNumber(_ field: Int, _ value: UInt64) -> Data { varint(UInt64(field << 3)) + varint(value) }
let agyFile = providerHome.appendingPathComponent(".gemini/antigravity/conversations/main.db")
try FileManager.default.createDirectory(at: agyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
var agy: OpaquePointer?
assert(sqlite3_open(agyFile.path, &agy) == SQLITE_OK)
func sql(_ text: String) { assert(sqlite3_exec(agy, text, nil, nil, nil) == SQLITE_OK) }
sql("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE steps (idx INTEGER, step_type INTEGER, status INTEGER, metadata BLOB, step_payload BLOB)")
func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
func step(_ index: Int, _ type: Int, _ payload: Data, status: Int = 3) {
    let seconds = UInt64(ReceiptDates.formatter("yyyy-MM-dd HH:mm").date(from: "2026-09-22 11:00")!.timeIntervalSince1970) + UInt64(index * 60)
    let metadata = proto(1, protoNumber(1, seconds))
    sql("INSERT INTO steps VALUES (\(index), \(type), \(status), X'\(hex(metadata))', X'\(hex(payload))')")
}
step(0, 14, proto(19, proto(2, Data("PRIVATE ANTIGRAVITY PROMPT".utf8))))
step(1, 9, proto(15, proto(1, Data("/Work/shared/agy.swift".utf8))))
step(2, 91, proto(104, proto(1, Data("PRIVATE IMAGE PROMPT".utf8)) + proto(2, Data("/Work/shared/mascot.png".utf8))))
step(3, 21, proto(28, proto(2, Data("/Work/shared".utf8)) + proto(23, Data("git commit -m test".utf8))))
step(4, 999, proto(1, Data("UNKNOWN PRIVATE STEP".utf8)))
step(5, 9, proto(15, proto(1, Data("/Work/shared/not-finished.swift".utf8))), status: 1)
let originals = [claudeFile, codexFile, grokFile, grokSummary, agyFile, URL(fileURLWithPath: agyFile.path + "-wal"), URL(fileURLWithPath: agyFile.path + "-shm")]
let originalBytes = try originals.map { try Data(contentsOf: $0) }
let providers = TranscriptStore(home: providerHome); providers.scan()
assert(providers.warnings.isEmpty, providers.warnings.joined(separator: ", "))
let codexFork = providers.receipt(on: first).projects.first { $0.id == "/Work/codex-fork" }
assert(codexFork?.items.map(\.id) == ["Codex:fork"] && codexFork?.items[0].requests == 1, "a fork's work stays under the fork's own session")
assert(!providers.receipt(on: first).projects.contains { $0.id == "/Work/codex-parent" })
let shared = providers.receipt(on: first).projects.first { $0.id == "/Work/shared" }.map { DayReceipt(date: first, projects: [$0]) }!
assert(shared.projects.count == 1 && shared.itemCount == 4, "providers must merge projects without merging different agents' sessions")
assert(Set(shared.projects[0].items.map(\.source)) == Set(WorkSource.allCases))
let bySource = Dictionary(uniqueKeysWithValues: shared.projects[0].items.map { ($0.source, $0) })
assert(bySource[.codex]?.title == "Codex task.swift work")
assert(bySource[.codex]?.activity.writes == 1 && bySource[.codex]?.activity.commands == 1 && bySource[.codex]?.activity.commits == 1)
assert(bySource[.codex]?.activity.inputTokens == 25 && bySource[.codex]?.activity.outputTokens == 33 && bySource[.codex]?.requests == 1)
assert(bySource[.grok]?.activity.inputTokens == 100 && bySource[.grok]?.activity.outputTokens == 20, "Grok input tokens already include cache reads")
assert(bySource[.grok]?.activity.writes == 1 && bySource[.grok]?.activity.reads == 1 && bySource[.grok]?.activity.edits == 1, "Grok search_replace is an edit")
assert(bySource[.antigravity]?.activity.writes == 1 && bySource[.antigravity]?.activity.reads == 1 && bySource[.antigravity]?.activity.commands == 1)
assert(!shared.text().contains("PRIVATE") && !shared.text().contains("/Work") && !shared.text().contains("/Users"))
assert(bySource[.codex]?.evidence == "1 change · 1 command · codex.swift")
assert(shared.projects[0].items.allSatisfy { !$0.evidence.contains("PRIVATE") && !$0.evidence.contains("/Work") }, "the line under a title is never prompt or path text")
assert(!shared.text().contains("codex.swift"), "copies keep titles only")
assert(providers.receipt(on: second).itemCount == 1 && providers.receipt(on: second).activity.inputTokens == 0)
for (index, file) in originals.enumerated() {
    let after = try Data(contentsOf: file)
    assert(after == originalBytes[index], "history and SQLite WAL/SHM must remain untouched")
}
try encode([["id": "main", "thread_name": "Renamed Codex task"]]).write(to: indexFile)
providers.scan()
assert(providers.receipt(on: first).projects.first { $0.id == "/Work/shared" }?.items.first { $0.source == .codex }?.title == "Renamed Codex task")
assert(providers.receipt(on: first).itemCount == 5, "refresh must not count cached sessions twice")
sqlite3_close(agy)

// Current CLI format, summaries, live WAL recovery, and migrated duplicates.
let cliFile = providerHome.appendingPathComponent(".gemini/antigravity-cli/conversations/modern.db")
try FileManager.default.createDirectory(at: cliFile.deletingLastPathComponent(), withIntermediateDirectories: true)
assert(sqlite3_open(cliFile.path, &agy) == SQLITE_OK)
sql("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE steps (idx INTEGER, step_type INTEGER, status INTEGER, metadata BLOB, step_payload BLOB)")
step(0, 14, proto(19, proto(2, Data("PRIVATE CLI REQUEST".utf8))))
func cliTool(_ index: Int, _ name: String, _ input: [String: Any]) throws {
    let seconds = UInt64(first.timeIntervalSince1970) + UInt64(12 * 3600 + index * 60)
    let metadata = proto(1, protoNumber(1, seconds)) + proto(4, proto(2, Data(name.utf8)) + proto(3, try JSONSerialization.data(withJSONObject: input)))
    sql("INSERT INTO steps VALUES (\(index), 132, 3, X'\(hex(metadata))', X'')")
}
try cliTool(1, "view_file", ["AbsolutePath": "/Work/CLI/config.swift", "toolSummary": "PRIVATE SUMMARY"])
try cliTool(2, "write_to_file", ["TargetFile": "/Work/CLI/app.swift", "CodeContent": "PRIVATE CODE"])
try cliTool(3, "replace_file_content", ["TargetFile": "/Work/CLI/app.swift", "ReplacementContent": "PRIVATE REPLACEMENT"])
try cliTool(4, "run_command", ["CommandLine": "git commit -m test", "Cwd": "/Work/from-command"])
let summaryFile = cliFile.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("conversation_summaries.db")
var summaryDB: OpaquePointer?
// This summary uses the older schema (no nesting_depth); its titles must still load.
assert(sqlite3_open(summaryFile.path, &summaryDB) == SQLITE_OK)
assert(sqlite3_exec(summaryDB, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT, preview TEXT); INSERT INTO conversation_summaries VALUES ('modern', 'CLI task', '[\"file:///Work/CLI\"]', 'PRIVATE PREVIEW')", nil, nil, nil) == SQLITE_OK)
let modernOriginals = [cliFile, summaryFile].flatMap { [$0, URL(fileURLWithPath: $0.path + "-wal"), URL(fileURLWithPath: $0.path + "-shm")] }
let modernBytes = try modernOriginals.map { try Data(contentsOf: $0) }
let migrated = providerHome.appendingPathComponent(".gemini/antigravity-ide/conversations/modern.db")
try FileManager.default.createDirectory(at: migrated.deletingLastPathComponent(), withIntermediateDirectories: true)
try FileManager.default.copyItem(at: cliFile, to: migrated)
try FileManager.default.copyItem(at: URL(fileURLWithPath: cliFile.path + "-wal"), to: URL(fileURLWithPath: migrated.path + "-wal"))
try Data([1, 2, 3]).write(to: migrated.deletingPathExtension().appendingPathExtension("pb"))
providers.scan()
assert(providers.warnings.isEmpty, providers.warnings.joined(separator: ", "))
let modern = providers.receipt(on: first).projects.first { $0.id == "/Work/CLI" }!
assert(modern.items.count == 1 && modern.items[0].title == "CLI task", "current summaries must supply title/workspace; migrated sessions must not double-count")
assert(modern.activity.reads == 1 && modern.activity.writes == 1 && modern.activity.edits == 1 && modern.activity.commands == 1 && modern.activity.commits == 1)
assert(modern.activity.hours.reduce(0, +) == 5 && modern.items[0].requests == 1)
assert(modern.items[0].details.contains("1 command") && modern.items[0].details.contains("app.swift"))
assert(!modern.items[0].details.contains("PRIVATE") && !modern.items[0].details.contains("/Work"))
for (index, url) in modernOriginals.enumerated() { let after = try Data(contentsOf: url); assert(after == modernBytes[index], "live conversation/summary WAL and SHM must remain byte-identical") }
assert(sqlite3_exec(summaryDB, "UPDATE conversation_summaries SET title='Renamed CLI task' WHERE conversation_id='modern'", nil, nil, nil) == SQLITE_OK)
providers.scan()
assert(providers.receipt(on: first).projects.first { $0.id == "/Work/CLI" }?.items.first?.title == "Renamed CLI task", "summary changes must update a cached conversation")
sqlite3_close(agy); sqlite3_close(summaryDB)

// Preserve all recorded sessions and put available activity detail in the tooltip. Guardian reviews and subagents are
// prompted by another agent, so their prompts are not requests; a user session with a string source still counts.
for (id, metadata) in [("guardian-a", ["thread_source": "guardian_review"] as [String: Any]),
                        ("guardian-b", ["source": ["subagent": ["other": "guardian"]]] as [String: Any]),
                        ("worker", ["source": ["subagent": ["other": "worker"]]] as [String: Any]),
                        ("user", ["source": "cli", "thread_source": "user"] as [String: Any])] {
    var payload = metadata; payload["id"] = id; payload["cwd"] = "/Work/internal-check"
    _ = try fixture(".codex/sessions/2026/09/22/\(id).jsonl", encode([
        codex("session_meta", "2026-09-22T16:00:00Z", payload),
        codex("response_item", "2026-09-22T16:01:00Z", ["type": "message", "role": "user", "content": [["text": "PRIVATE REQUEST"]]]),
        codex("response_item", "2026-09-22T16:02:00Z", ["type": "function_call", "name": "exec_command", "call_id": "cmd", "arguments": "{\"cmd\":\"swift build\"}"])]))
}
providers.scan()
let sessions = providers.receipt(on: first).projects.first { $0.id == "/Work/internal-check" }!
assert(Set(sessions.items.map(\.id)) == ["Codex:guardian-a", "Codex:guardian-b", "Codex:worker", "Codex:user"])
assert(sessions.items.allSatisfy { $0.title == "Work session" && !$0.named })
assert(sessions.items.allSatisfy { $0.details.contains("1 command") && !$0.details.contains("PRIVATE") })
for item in sessions.items {
    let user = item.id == "Codex:user"
    assert(item.requests == (user ? 1 : 0) && item.details.contains(user ? "1 request" : "0 requests"), item.id)
    assert(item.activity.hours.reduce(0, +) == (user ? 2 : 1), "delegated prompts stay out of the hourly strip; tool calls stay in")
}
providers.scan()
assert(providers.receipt(on: first).projects.first { $0.id == sessions.id }?.items.count == 4, "refresh must keep all sessions without duplicates")
let roles = Dictionary(uniqueKeysWithValues: sessions.items.map { ($0.id, $0.role) })
assert(roles["Codex:guardian-a"] == .review && roles["Codex:guardian-b"] == .review && roles["Codex:worker"] == .subagent && roles["Codex:user"] == SessionRole?.none)
assert(bySource[.codex]?.details.contains("25 input + 33 output tokens") == true, "hover lists recorded tokens")

// Folding: agent sessions join their top-level session's group for display, from explicit parent links only. Every row
// appears exactly once; totals and copies use the flat rows. A fork is a user session; cycles, conflicts, a missing
// parent, another day, or another project leave a row on its own.
let graphHome = root.appendingPathComponent("graph"), graphCache = root.appendingPathComponent("cache/graph.json")
func graphSession(_ id: String, _ minute: Int, day: String = "22", cwd: String? = "/Work/graph", _ meta: [String: Any] = [:], file: String? = nil) throws {
    var payload = meta; payload["id"] = id; if let cwd { payload["cwd"] = cwd }
    let url = graphHome.appendingPathComponent(".codex/sessions/2026/09/\(day)/\(file ?? id).jsonl")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let time = String(format: "2026-09-\(day)T17:%02d:00Z", minute)
    try encode([codex("session_meta", time, payload),
        codex("response_item", time, ["type": "message", "role": "user", "content": [["text": "PRIVATE GRAPH TASK"]]]),
        codex("response_item", time, ["type": "function_call", "name": "exec_command", "call_id": "c-\(id)", "arguments": "{\"cmd\":\"make\"}"])]).write(to: url)
}
let spawn = { (parent: String) -> [String: Any] in ["parent_thread_id": parent, "source": ["subagent": ["thread_spawn": ["parent_thread_id": parent, "depth": 1]]]] }
let review = { (parent: String) -> [String: Any] in ["parent_thread_id": parent, "thread_source": "guardian_review", "source": ["subagent": ["other": "guardian"]]] }
try graphSession("U", 0, ["thread_source": "user"])
try graphSession("R1", 5, review("U"))
try graphSession("W", 10, spawn("U"))
try graphSession("R2", 12, review("W"))                                    // a review of the worker: a chain to U
try graphSession("F", 20, ["thread_source": "user", "forked_from_id": "U"])  // the user's fork, with U's title
try graphSession("C1", 30, spawn("C2")); try graphSession("C2", 31, spawn("C1"))
try graphSession("S", 35, spawn("S"))                                      // links to itself
try graphSession("M", 40, review("ghost"))                                 // parent not on this Mac
try graphSession("N", 42, spawn("M"))                                      // below an agent with no known parent
try graphSession("O", 43, ["source": ["subagent": ["other": "worker"]]]); try graphSession("Q", 44, spawn("O"))  // below an agent with no parent link
try graphSession("X", 45, spawn("U")); try graphSession("X", 46, spawn("F"), file: "X-copy")  // conflicting parents
try graphSession("Y", 47, review("X"))                                     // below the disputed session
try graphSession("Z", 48, ["parent_thread_id": "U", "source": ["subagent": ["thread_spawn": ["parent_thread_id": "F"]]]])  // two parents in one record
try graphSession("Z", 48, spawn("U"), file: "Z-copy"); try graphSession("ZL", 49, spawn("Z"))  // another copy naming one parent settles nothing
try graphSession("UP", 0, cwd: nil, ["thread_source": "user"]); try graphSession("UC", 1, cwd: nil, spawn("UP"))  // no recorded folder
try graphSession("D", 5, day: "23", spawn("U"))                            // parent has no row that day
try graphSession("P", 50, cwd: "/Work/other", review("U"))                 // parent in another project
try encode([["id": "U", "thread_name": "Build the graph"], ["id": "F", "thread_name": "Build the graph"]])
    .write(to: graphHome.appendingPathComponent(".codex/session_index.jsonl"))
func graphCheck(_ store: TranscriptStore, _ label: String) {
    let day = store.receipt(on: first), project = day.projects.first { $0.id == "/Work/graph" }!
    let groups = project.groups, shown = groups.flatMap { [$0.root] + $0.children }
    assert(shown.count == project.items.count && Set(shown.map(\.id)) == Set(project.items.map(\.id)), "\(label): every row appears exactly once")
    let u = groups.first { $0.id == "Codex:U" }!
    assert(u.children.map(\.id) == ["Codex:R1", "Codex:W", "Codex:R2"] && u.summary == "1 subagent · 2 reviews", "\(label): \(u.children.map(\.id))")
    assert(groups.map(\.id) == ["Codex:U", "Codex:F", "Codex:C1", "Codex:C2", "Codex:S", "Codex:M", "Codex:N", "Codex:O", "Codex:Q", "Codex:X", "Codex:Y", "Codex:Z", "Codex:ZL"], "\(label): roots \(groups.map(\.id))")
    let items = Dictionary(uniqueKeysWithValues: project.items.map { ($0.id, $0) })
    assert(items["Codex:U"]?.requests == 1 && items["Codex:F"]?.requests == 1 && items["Codex:W"]?.requests == 0 && items["Codex:R2"]?.requests == 0)
    assert(items["Codex:F"]?.role == nil && items["Codex:R2"]?.role == .review && items["Codex:W"]?.role == .subagent && items["Codex:M"]?.role == .review)
    assert(shown.reduce(into: Activity()) { $0.add($1.activity) } == project.activity && day.text().components(separatedBy: "•").count - 1 == day.itemCount,
        "\(label): grouped rows add up to the flat totals, and copies list every row")
    let other = store.receipt(on: first).projects.first { $0.id == "/Work/other" }!
    assert(other.groups.map(\.id) == ["Codex:P"] && other.items[0].root == "Codex:U", "\(label): a parent in another project leaves the row on its own")
    let unknown = store.receipt(on: first).projects.first { $0.name == "Unknown project" }!
    assert(unknown.items.count == 2 && unknown.groups.allSatisfy { $0.children.isEmpty }, "\(label): a fallback project is no evidence that two sessions share one")
    let nextDay = store.receipt(on: second).projects.first { $0.id == "/Work/graph" }!
    assert(nextDay.groups.map(\.id) == ["Codex:D"] && nextDay.items[0].subtitle.hasPrefix("subagent"), "\(label): a parent on another day leaves the row on its own")
}
let graphWriter = TranscriptStore(home: graphHome, cacheURL: graphCache); graphWriter.scan()
assert(graphWriter.warnings.isEmpty, graphWriter.warnings.joined(separator: ", "))
graphCheck(graphWriter, "cold")
let graphWarm = TranscriptStore(home: graphHome, cacheURL: graphCache); graphWarm.scan()
graphCheck(graphWarm, "warm"); assert(graphWarm.receipts == graphWriter.receipts)
// A changed parent regroups the worker and, through it, the review of the worker.
try graphSession("W", 10, spawn("F"))
graphWarm.scan()
let regrouped = graphWarm.receipt(on: first).projects.first { $0.id == "/Work/graph" }!.groups
assert(regrouped.first { $0.id == "Codex:U" }?.children.map(\.id) == ["Codex:R1"] && regrouped.first { $0.id == "Codex:F" }?.children.map(\.id) == ["Codex:W", "Codex:R2"])
// A Codex exec wrapper is read once: two patch calls on two files are two edits, and patch text assigned before its
// call still counts.
var wrapper = SessionDay(path: "/Work/wrapper", session: "wrapper", date: first, start: first, source: .codex)
wrapper.recordTool("exec", input: ["code": "await tools.apply_patch(\"*** Begin Patch\\n*** Update File: /Work/one.swift\\n@@\\n-a\\n+b\\n*** End Patch\");\n"
    + "await tools.apply_patch(\"*** Begin Patch\\n*** Update File: /Work/two.swift\\n@@\\n-a\\n+b\\n*** End Patch\");\nawait tools.exec_command({cmd: \"swift build\"});"])
assert(wrapper.activity.edits == 2 && wrapper.activity.files == ["one.swift", "two.swift"] && wrapper.activity.commands == 1, "edits \(wrapper.activity.edits)")
var assigned = SessionDay(path: "/Work/wrapper", session: "assigned", date: first, start: first, source: .codex)
assigned.recordTool("exec", input: ["code": "const patch = \"*** Begin Patch\\n*** Add File: /Work/three.swift\\n+x\\n*** End Patch\";\nawait tools.apply_patch(patch);"])
assert(assigned.activity.writes == 1 && assigned.activity.files == ["three.swift"])

// Antigravity subagent conversations (nested in their summary) and Grok subagent sessions: their task prompts are not
// requests and stay off the hourly strip, while their rows and tool calls stay. Nesting can reach the summary after the
// conversation was parsed, so a summary-only change re-classifies, including from a persisted cache.
let nestedHome = root.appendingPathComponent("nested")
let childFile = nestedHome.appendingPathComponent(".gemini/antigravity-cli/conversations/child.db")
try FileManager.default.createDirectory(at: childFile.deletingLastPathComponent(), withIntermediateDirectories: true)
assert(sqlite3_open(childFile.path, &agy) == SQLITE_OK)
sql("CREATE TABLE steps (idx INTEGER, step_type INTEGER, status INTEGER, metadata BLOB, step_payload BLOB)")
step(0, 14, proto(19, proto(2, Data("PRIVATE PARENT TASK".utf8))))
step(1, 9, proto(15, proto(1, Data("/Work/nested/child.swift".utf8))))
sqlite3_close(agy)
var nestedSummary: OpaquePointer?
assert(sqlite3_open(nestedHome.appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db").path, &nestedSummary) == SQLITE_OK)
assert(sqlite3_exec(nestedSummary, "CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT, nesting_depth INTEGER, parent_conversation_id TEXT); "
    + "INSERT INTO conversation_summaries VALUES ('child', NULL, '[\"file:///Work/nested\"]', 0, NULL)", nil, nil, nil) == SQLITE_OK)
let grokChild = nestedHome.appendingPathComponent(".grok/sessions/%2FWork%2Fnested/child")
try FileManager.default.createDirectory(at: grokChild, withIntermediateDirectories: true)
try encode([grok("user_message_chunk", 0, ["content": ["type": "text", "text": "PRIVATE PARENT TASK"], "_meta": ["promptIndex": 1]]),
    grok("tool_call", 1, ["toolCallId": "look", "rawInput": ["target_file": "/Work/nested/grok.swift"], "_meta": ["x.ai/tool": ["name": "read_file", "kind": "read"]]])])
    .write(to: grokChild.appendingPathComponent("updates.jsonl"))
try JSONSerialization.data(withJSONObject: ["info": ["id": "child", "cwd": "/Work/nested"], "session_kind": "subagent"]).write(to: grokChild.appendingPathComponent("summary.json"))
let nestedCache = root.appendingPathComponent("cache/nested.json")
// Any project: without a readable summary, the conversation's workspace is unknown too.
func nestedItems(_ store: TranscriptStore) -> [WorkSource: WorkItem] {
    Dictionary(uniqueKeysWithValues: store.receipt(on: first).projects.flatMap(\.items).map { ($0.source, $0) })
}
let beforeNesting = TranscriptStore(home: nestedHome, cacheURL: nestedCache); beforeNesting.scan()
assert(beforeNesting.warnings.isEmpty, beforeNesting.warnings.joined(separator: ", "))
assert(nestedItems(beforeNesting)[.antigravity]?.requests == 1, "a top-level conversation's prompt is a request")
let grokTask = nestedItems(beforeNesting)[.grok]
assert(grokTask?.requests == 0 && grokTask?.activity.reads == 1 && grokTask?.activity.hours.reduce(0, +) == 1, "a Grok subagent's task prompt is not a request")
assert(grokTask?.role == .subagent && grokTask?.subtitle.hasPrefix("subagent · ") == true, "an agent session says its role")
assert(sqlite3_exec(nestedSummary, "UPDATE conversation_summaries SET nesting_depth = 1, parent_conversation_id = 'parent'", nil, nil, nil) == SQLITE_OK)
// A new store starts from the persisted cache (parsed as top-level); the first store re-scans its in-memory cache.
for store in [TranscriptStore(home: nestedHome, cacheURL: nestedCache), beforeNesting] {
    store.scan()
    let child = nestedItems(store)[.antigravity]
    assert(child?.requests == 0 && child?.activity.reads == 1 && child?.activity.hours.reduce(0, +) == 1, "a nested conversation keeps its row and tool call only")
}
sqlite3_close(nestedSummary)
// Summaries that can't be read keep the last classification, with a warning, including after a reload from the persisted cache.
let agySummaryFile = nestedHome.appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db")
let grokSummaryFile = grokChild.appendingPathComponent("summary.json")
let goodSummaries = try [agySummaryFile, grokSummaryFile].map { try Data(contentsOf: $0) }
try Data("not a database".utf8).write(to: agySummaryFile); try Data("{".utf8).write(to: grokSummaryFile)
for store in [beforeNesting, TranscriptStore(home: nestedHome, cacheURL: nestedCache)] {
    store.scan()
    let items = nestedItems(store)
    assert(items[.antigravity]?.requests == 0 && items[.antigravity]?.activity.hours.reduce(0, +) == 1, "an unreadable summary must not turn a subagent into a user session")
    assert(items[.grok]?.requests == 0 && items[.grok]?.activity.hours.reduce(0, +) == 1, "a malformed Grok summary must not turn a subagent into a user session")
    assert(store.warnings.contains { $0.contains("Antigravity") } && store.warnings.contains { $0.contains("Grok") }, store.warnings.joined(separator: ", "))
}
for (url, data) in zip([agySummaryFile, grokSummaryFile], goodSummaries) { try data.write(to: url) }
// Missing metadata is not a classification either: without the Grok summary, or without this conversation's row in the
// Antigravity summary, a known subagent stays one. A fresh store from the persisted cache goes first this time.
func renameSummaryRow(_ from: String, _ to: String) {
    var database: OpaquePointer?
    assert(sqlite3_open(agySummaryFile.path, &database) == SQLITE_OK)
    assert(sqlite3_exec(database, "UPDATE conversation_summaries SET conversation_id = '\(to)' WHERE conversation_id = '\(from)'", nil, nil, nil) == SQLITE_OK)
    sqlite3_close(database)
}
try FileManager.default.removeItem(at: grokSummaryFile); renameSummaryRow("child", "other")
for store in [TranscriptStore(home: nestedHome, cacheURL: nestedCache), beforeNesting] {
    store.scan()
    let items = nestedItems(store)
    assert(items[.antigravity]?.requests == 0 && items[.antigravity]?.activity.hours.reduce(0, +) == 1, "a summary without this conversation must not turn a subagent into a user session")
    assert(items[.grok]?.requests == 0 && items[.grok]?.activity.hours.reduce(0, +) == 1, "a missing Grok summary must not turn a subagent into a user session")
}
renameSummaryRow("other", "child"); try goodSummaries[1].write(to: grokSummaryFile)
// A summary with a parent ID but no depth column still marks a subagent, and its title still loads.
let parentOnly = root.appendingPathComponent("parentonly"), parentFolder = parentOnly.appendingPathComponent(".gemini/antigravity-cli")
try FileManager.default.createDirectory(at: parentFolder.appendingPathComponent("conversations"), withIntermediateDirectories: true)
try FileManager.default.copyItem(at: childFile, to: parentFolder.appendingPathComponent("conversations/child.db"))
var parentSummary: OpaquePointer?
assert(sqlite3_open(parentFolder.appendingPathComponent("conversation_summaries.db").path, &parentSummary) == SQLITE_OK)
assert(sqlite3_exec(parentSummary, "CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT, parent_conversation_id TEXT); "
    + "INSERT INTO conversation_summaries VALUES ('child', 'Child task', '[\"file:///Work/nested\"]', 'parent')", nil, nil, nil) == SQLITE_OK)
sqlite3_close(parentSummary)
let parentStore = TranscriptStore(home: parentOnly); parentStore.scan()
let parentChild = parentStore.receipt(on: first).projects.first?.items.first
assert(parentStore.warnings.isEmpty && parentChild?.title == "Child task" && parentChild?.requests == 0, "a parent ID alone marks a subagent")

// Grok and Antigravity subagents fold under their parent. Grok's link is in the parent's file: a subagent_spawned event that
// names this session as the spawner. Antigravity's is the summary's parent, which can change without the conversation
// changing, and stays as last known when the summary loses the conversation's row.
let fold2 = root.appendingPathComponent("fold2"), fold2Cache = root.appendingPathComponent("cache/fold2.json")
func grokSession(_ id: String, kind: String? = nil, spawns: [(child: String, by: String)] = [], minute: Int, folder: String = "%2FWork%2Fgrokfold",
    cwd: String? = "/Work/grokfold", summary writeSummary: Bool = true) throws {
    let dir = fold2.appendingPathComponent(".grok/sessions/\(folder)/\(id)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try encode([grok("user_message_chunk", minute, ["content": ["type": "text", "text": "PRIVATE GROK TASK"], "_meta": ["promptIndex": 1]]),
        grok("tool_call", minute, ["toolCallId": "t-\(id)", "rawInput": ["target_file": "/Work/grokfold/\(id).swift"], "_meta": ["x.ai/tool": ["name": "read_file", "kind": "read"]]])]
        + spawns.map { grok("subagent_spawned", minute, ["child_session_id": $0.child, "parent_session_id": $0.by]) })
        .write(to: dir.appendingPathComponent("updates.jsonl"))
    guard writeSummary else { return }
    var summary: [String: Any] = ["info": cwd.map { ["id": id, "cwd": $0] } ?? ["id": id]]
    if let kind { summary["session_kind"] = kind }
    try JSONSerialization.data(withJSONObject: summary).write(to: dir.appendingPathComponent("summary.json"))
}
try grokSession("gp", spawns: [("gc1", "gp"), ("gc3", "gp"), ("gc5", "someone-else"), ("gm", "gp"), ("gn", "gp")], minute: 10)
try grokSession("gq", spawns: [("gc3", "gq")], minute: 11)  // gc3 claimed by two parents
for (id, minute) in [("gc1", 12), ("gc2", 13), ("gc3", 14), ("gc4", 15), ("gc5", 16)] { try grokSession(id, kind: "subagent", minute: minute) }
// A spawn link to a session not known to be a subagent (no summary yet, or a summary without session_kind) is ignored.
try grokSession("gm", minute: 17, summary: false); try grokSession("gn", minute: 18)
try grokSession("gz", spawns: [("gzc", "gz")], minute: 20, folder: "nowhere", cwd: nil)  // no folder recorded: the /Grok fallback
try grokSession("gzc", kind: "subagent", minute: 21, folder: "nowhere", cwd: nil)
func agyConversation(_ id: String) throws {
    let url = fold2.appendingPathComponent(".gemini/antigravity-cli/conversations/\(id).db")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    assert(sqlite3_open(url.path, &agy) == SQLITE_OK)
    sql("CREATE TABLE steps (idx INTEGER, step_type INTEGER, status INTEGER, metadata BLOB, step_payload BLOB)")
    step(0, 14, proto(19, proto(2, Data("PRIVATE AGY TASK".utf8))))
    try cliTool(1, "run_command", ["CommandLine": "make", "Cwd": "/Work/agyfold"])  // its folder, even without a summary row
    sqlite3_close(agy)
}
for id in ["ap", "ap2", "ac"] { try agyConversation(id) }
func summarySQL(_ text: String) {
    var database: OpaquePointer?
    assert(sqlite3_open(fold2.appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db").path, &database) == SQLITE_OK)
    assert(sqlite3_exec(database, text, nil, nil, nil) == SQLITE_OK, text); sqlite3_close(database)
}
summarySQL("CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT, nesting_depth INTEGER, parent_conversation_id TEXT); "
    + "INSERT INTO conversation_summaries VALUES ('ap', 'Lead A', '[\"file:///Work/agyfold\"]', 0, NULL), ('ap2', 'Lead B', '[\"file:///Work/agyfold\"]', 0, NULL), "
    + "('ac', NULL, '[\"file:///Work/agyfold\"]', 1, 'ap')")
func fold2Groups(_ store: TranscriptStore, _ project: String) -> [String: [String]] {
    Dictionary(uniqueKeysWithValues: (store.receipt(on: first).projects.first { $0.id == project }?.groups ?? []).map { ($0.id, $0.children.map(\.id)) })
}
let fold2Store = TranscriptStore(home: fold2, cacheURL: fold2Cache); fold2Store.scan()
assert(fold2Store.warnings.isEmpty, fold2Store.warnings.joined(separator: ", "))
var grokGroups = fold2Groups(fold2Store, "/Work/grokfold")
assert(grokGroups == ["Grok:gp": ["Grok:gc1"], "Grok:gq": [], "Grok:gc2": [], "Grok:gc3": [], "Grok:gc4": [], "Grok:gc5": [], "Grok:gm": [], "Grok:gn": []],
    "a Grok subagent folds only under the one session that says it spawned it: \(grokGroups)")
let grokProject = fold2Store.receipt(on: first).projects.first { $0.id == "/Work/grokfold" }!
assert(grokProject.groups.first { $0.id == "Grok:gp" }?.summary == "1 subagent"
    && grokProject.items.filter { ["Grok:gm", "Grok:gn"].contains($0.id) }.allSatisfy { $0.role == nil && $0.requests == 1 }, "an unclassified child is not folded away")
assert(fold2Groups(fold2Store, "/Work/agyfold") == ["Antigravity:ap": ["Antigravity:ac"], "Antigravity:ap2": []])
assert(fold2Groups(fold2Store, "/Grok") == ["Grok:gz": [], "Grok:gzc": []], "a fallback project is no evidence that two sessions share one")
// A spawn event added to the parent's file regroups the unchanged child.
try grokSession("gp", spawns: [("gc1", "gp"), ("gc2", "gp"), ("gc3", "gp"), ("gc5", "someone-else"), ("gm", "gp"), ("gn", "gp")], minute: 10)
fold2Store.scan(); grokGroups = fold2Groups(fold2Store, "/Work/grokfold")
assert(grokGroups["Grok:gp"] == ["Grok:gc1", "Grok:gc2"], "\(grokGroups)")
// The summary moves the conversation to another parent: it follows without being re-read, and from the persisted cache too.
summarySQL("UPDATE conversation_summaries SET parent_conversation_id = 'ap2' WHERE conversation_id = 'ac'")
for store in [fold2Store, TranscriptStore(home: fold2, cacheURL: fold2Cache)] {
    store.scan()
    assert(fold2Groups(store, "/Work/agyfold") == ["Antigravity:ap": [], "Antigravity:ap2": ["Antigravity:ac"]], "the summary's new parent wins")
}
// An older summary without the nesting and parent columns says nothing about them: the known subagent keeps both.
summarySQL("ALTER TABLE conversation_summaries DROP COLUMN parent_conversation_id; ALTER TABLE conversation_summaries DROP COLUMN nesting_depth")
for store in [fold2Store, TranscriptStore(home: fold2, cacheURL: fold2Cache)] {
    store.scan()
    let child = store.receipt(on: first).projects.first { $0.id == "/Work/agyfold" }?.items.first { $0.id == "Antigravity:ac" }
    assert(fold2Groups(store, "/Work/agyfold")["Antigravity:ap2"] == ["Antigravity:ac"] && child?.role == .subagent, "an older summary schema keeps what is known")
}
summarySQL("ALTER TABLE conversation_summaries ADD COLUMN nesting_depth INTEGER; ALTER TABLE conversation_summaries ADD COLUMN parent_conversation_id TEXT; "
    + "UPDATE conversation_summaries SET nesting_depth = 0; UPDATE conversation_summaries SET nesting_depth = 1, parent_conversation_id = 'ap2' WHERE conversation_id = 'ac'")
// Without its summary row, the conversation keeps its last known parent; a row that names no parent clears it.
summarySQL("UPDATE conversation_summaries SET conversation_id = 'ac-gone' WHERE conversation_id = 'ac'")
let lastKnown = TranscriptStore(home: fold2, cacheURL: fold2Cache); lastKnown.scan()
assert(fold2Groups(lastKnown, "/Work/agyfold")["Antigravity:ap2"] == ["Antigravity:ac"], "a missing summary row keeps the last known parent")
summarySQL("UPDATE conversation_summaries SET conversation_id = 'ac', nesting_depth = 0, parent_conversation_id = NULL WHERE conversation_id = 'ac-gone'")
lastKnown.scan()
assert(fold2Groups(lastKnown, "/Work/agyfold") == ["Antigravity:ap": [], "Antigravity:ap2": [], "Antigravity:ac": []], "a row with no parent clears the link")
// Partial summary schemas: either column's positive signal proves nesting, but a negative one proves nothing unless both
// columns exist, so a known subagent stays one when the column carrying its positive signal disappears.
let partialHome = root.appendingPathComponent("partial"), partialCache = root.appendingPathComponent("cache/partial.json")
let partialFolder = partialHome.appendingPathComponent(".gemini/antigravity-cli")
for id in ["p", "c1", "c2"] {
    let url = partialFolder.appendingPathComponent("conversations/\(id).db")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    assert(sqlite3_open(url.path, &agy) == SQLITE_OK)
    sql("CREATE TABLE steps (idx INTEGER, step_type INTEGER, status INTEGER, metadata BLOB, step_payload BLOB)")
    step(0, 14, proto(19, proto(2, Data("PRIVATE PARTIAL TASK".utf8))))
    try cliTool(1, "run_command", ["CommandLine": "make", "Cwd": "/Work/partial"])
    sqlite3_close(agy)
}
func partialSQL(_ text: String) {
    var database: OpaquePointer?
    assert(sqlite3_open(partialFolder.appendingPathComponent("conversation_summaries.db").path, &database) == SQLITE_OK)
    assert(sqlite3_exec(database, text, nil, nil, nil) == SQLITE_OK, text); sqlite3_close(database)
}
let partialWorkspace = "'[\"file:///Work/partial\"]'"
partialSQL("CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT, nesting_depth INTEGER, parent_conversation_id TEXT); "
    + "INSERT INTO conversation_summaries VALUES ('p', NULL, \(partialWorkspace), 0, NULL), ('c1', NULL, \(partialWorkspace), 0, 'p'), ('c2', NULL, \(partialWorkspace), 1, NULL)")
func partialCheck(_ store: TranscriptStore, _ when: String) {
    let items = Dictionary(uniqueKeysWithValues: (store.receipt(on: first).projects.first { $0.id == "/Work/partial" }?.items ?? []).map { ($0.id, $0) })
    assert(fold2Groups(store, "/Work/partial") == ["Antigravity:p": ["Antigravity:c1"], "Antigravity:c2": []]
        && items["Antigravity:c1"]?.role == .subagent && items["Antigravity:c1"]?.requests == 0
        && items["Antigravity:c2"]?.role == .subagent && items["Antigravity:c2"]?.requests == 0, "partial schema, \(when)")
}
let partialStore = TranscriptStore(home: partialHome, cacheURL: partialCache); partialStore.scan(); partialCheck(partialStore, "full")
partialSQL("ALTER TABLE conversation_summaries DROP COLUMN parent_conversation_id")  // c1's positive signal was its parent
for store in [partialStore, TranscriptStore(home: partialHome, cacheURL: partialCache)] { store.scan(); partialCheck(store, "without the parent column") }
partialSQL("DROP TABLE conversation_summaries; CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT, parent_conversation_id TEXT); "
    + "INSERT INTO conversation_summaries VALUES ('p', NULL, \(partialWorkspace), NULL), ('c1', NULL, \(partialWorkspace), 'p'), ('c2', NULL, \(partialWorkspace), NULL)")
for store in [partialStore, TranscriptStore(home: partialHome, cacheURL: partialCache)] { store.scan(); partialCheck(store, "without the depth column") }  // c2's was its depth
// A new parent and a new classification arrive together: while the conversation cannot be re-read, neither applies.
try agyConversation("ao")
summarySQL("INSERT INTO conversation_summaries VALUES ('ao', NULL, '[\"file:///Work/agyfold\"]', 0, NULL)")
lastKnown.scan()
let aoFile = fold2.appendingPathComponent(".gemini/antigravity-cli/conversations/ao.db")
func agyItem(_ id: String) -> WorkItem? { lastKnown.receipt(on: first).projects.first { $0.id == "/Work/agyfold" }?.items.first { $0.id == "Antigravity:" + id } }
summarySQL("UPDATE conversation_summaries SET nesting_depth = 1, parent_conversation_id = 'ap' WHERE conversation_id = 'ao'")
try permit(aoFile, 0); lastKnown.scan(); try permit(aoFile, 0o644)
assert(fold2Groups(lastKnown, "/Work/agyfold")["Antigravity:ap"] == [] && agyItem("ao")?.role == nil && agyItem("ao")?.requests == 1
    && lastKnown.warnings.contains { $0.contains("ao.db") }, "a parent must not arrive without its classification")
lastKnown.scan()
assert(fold2Groups(lastKnown, "/Work/agyfold")["Antigravity:ap"] == ["Antigravity:ao"] && agyItem("ao")?.role == .subagent && agyItem("ao")?.requests == 0,
    "the retry brings both")
summarySQL("UPDATE conversation_summaries SET nesting_depth = 0, parent_conversation_id = NULL WHERE conversation_id = 'ao'")
try permit(aoFile, 0); lastKnown.scan(); try permit(aoFile, 0o644)
assert(fold2Groups(lastKnown, "/Work/agyfold")["Antigravity:ap"] == ["Antigravity:ao"] && agyItem("ao")?.role == .subagent,
    "an unreadable reclassification keeps the last good grouping whole")
lastKnown.scan()
assert(fold2Groups(lastKnown, "/Work/agyfold")["Antigravity:ao"] == [] && agyItem("ao")?.role == nil && agyItem("ao")?.requests == 1, "then it applies")
assert(providers.timestamp(NSNumber(value: true)) == nil && providers.timestamp(NSNumber(value: Double.infinity)) == nil)
assert(ProtoFields(Data([255, 255, 255])).integer(1) == 0, "truncated protobuf must be safe")
assert(ProtoFields(proto(1, Data("okay".utf8))).string(1) == "okay")

// Valid JSON can still contain impossible provider counts. Saturate instead of crashing or wrapping.
let overflowRoot = root.appendingPathComponent("overflow")
let tempRoot = root.appendingPathComponent("temporary")
try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
var temporaryPath: URL?
do {
    try ReceiptTemporary.withDirectory("receipts-agy-", root: tempRoot) { directory in
        temporaryPath = directory
        let mode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as! NSNumber
        assert(mode.intValue == 0o700)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: directory.path)
        ReceiptTemporary.sweep(root: tempRoot)
        assert(FileManager.default.fileExists(atPath: directory.path), "A live snapshot must survive sweeping")
        throw CocoaError(.fileReadUnknown)
    }
} catch {}
assert(!FileManager.default.fileExists(atPath: temporaryPath!.path), "Failures must clean up")
let staleSnapshot = tempRoot.appendingPathComponent("receipts-agy-" + UUID().uuidString)
try FileManager.default.createDirectory(at: staleSnapshot, withIntermediateDirectories: false)
try Data("private".utf8).write(to: staleSnapshot.appendingPathComponent("snapshot.db"))
try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: staleSnapshot.path)
ReceiptTemporary.sweep(root: tempRoot)
assert(!FileManager.default.fileExists(atPath: staleSnapshot.path))
try FileManager.default.createDirectory(at: overflowRoot, withIntermediateDirectories: true)
try encode([event("assistant", "2026-09-22T13:00:00Z", ["message": ["id": "huge", "usage":
    ["input_tokens": Int.max, "cache_read_input_tokens": 1, "output_tokens": -1]]])])
    .write(to: overflowRoot.appendingPathComponent("claude.jsonl"))
let overflowStore = TranscriptStore(root: overflowRoot); overflowStore.scan()
assert(overflowStore.receipt(on: first).activity.inputTokens == Int.max)
assert(overflowStore.receipt(on: first).activity.outputTokens == 0)
let hugeCodex = overflowRoot.appendingPathComponent("codex.jsonl")
try encode([1, 2].map { ["type": "token_usage_record", "timestamp": "2026-09-22T13:00:00Z",
    "payload": ["response_id": "r\($0)", "usage": ["input_tokens": Int.max, "output_tokens": 1]]] }).write(to: hugeCodex)
let codexCounts = try overflowStore.parseCodex(hugeCodex, modified: first, size: 0).buckets[0].activity
assert(codexCounts.inputTokens == Int.max && codexCounts.tokens == Int.max)
let hugeGrok = overflowRoot.appendingPathComponent("updates.jsonl")
try encode([1, 2].map { ["timestamp": "2026-09-22T13:00:00Z", "params": ["update": ["sessionUpdate": "turn_completed",
    "prompt_id": $0, "usage": ["inputTokens": Int.max, "outputTokens": 1]]]] }).write(to: hugeGrok)
let grokCounts = try overflowStore.parseGrok(hugeGrok, modified: first, size: 0).buckets[0].activity
assert(grokCounts.inputTokens == Int.max && grokCounts.tokens == Int.max)
var saturated = codexCounts; saturated.edits = Int.max; saturated.hours[0] = Int.max
saturated.add(saturated)
assert(saturated.inputTokens == Int.max && saturated.edits == Int.max && saturated.hours[0] == Int.max)
let hugeItem = WorkItem(id: "huge", title: "Count check", named: true, start: first, activity: saturated)
assert(!hugeItem.details.isEmpty && !hugeItem.evidence.isEmpty, "large counts are also safe to display")

var longDay = DayReceipt.demo(date: first)
longDay.projects[0].items = (0..<100).map { index in
    WorkItem(id: "item-\(index)", title: "Task \(index): verify wrapped long descriptions with Unicode café and 文件 and a completed change across every exported PDF page.", named: true,
        start: first, activity: Activity(), source: WorkSource.allCases[index % 4])
}
let pdfURL = root.appendingPathComponent("receipts-multiple-pages.pdf")
try ReceiptPDF.save([longDay], to: pdfURL)
let document = PDFDocument(url: pdfURL)!
assert(document.pageCount > 1)
let pdfText = document.string ?? ""
assert(pdfText.contains("RECEIPTS") && pdfText.contains("Task 0:") && pdfText.contains("Task 99:") && pdfText.contains("END OF DAY"))
assert(WorkSource.allCases.allSatisfy { pdfText.contains($0.rawValue) })
assert(!pdfText.contains("PRIVATE"))
assert(document.page(at: 1)?.string?.hasPrefix("RECEIPTS") == true && document.page(at: 1)?.string?.contains("harbor-api (cont.)") == true,
    "a project split across pages repeats its name")
// Source names are padded, so every title starts in the same column whichever tool did the work.
let titleColumns = Set((0..<4).compactMap { document.findString("Task \($0):", withOptions: []).first?.bounds(for: document.page(at: 0)!).minX.rounded() })
assert(titleColumns.count == 1, "titles start at x = \(titleColumns)")
let emptyPDF = root.appendingPathComponent("empty.pdf")
try ReceiptPDF.save([DayReceipt(date: first, projects: [])], to: emptyPDF)
assert(PDFDocument(url: emptyPDF)?.string?.contains("No activity recorded for this day.") == true)
try ReceiptPDF.save([DayReceipt(date: first, projects: []), DayReceipt(date: second, projects: [])], to: emptyPDF)
let emptyRange = PDFDocument(url: emptyPDF)?.string ?? ""
assert(emptyRange.contains("No activity recorded in this range.") && !emptyRange.contains("for this day"), "an empty range says so once")
// Filtered output names its source; unfiltered output is unchanged.
var codexOnly = DayReceipt.demo(date: first)
codexOnly.projects = codexOnly.projects.map { var project = $0; project.items.removeAll { $0.source != .codex }; return project }.filter { !$0.items.isEmpty }
codexOnly.filter = .codex
assert(codexOnly.text().hasPrefix("Tue, Sep 22 2026 · Codex only\n") && codexOnly.text(markdown: true).hasPrefix("## Tue, Sep 22 2026 · Codex only\n"))
assert(DayReceipt.demo(date: first).text().hasPrefix("Tue, Sep 22 2026\n"))
try ReceiptPDF.save([codexOnly], to: emptyPDF)
let codexPDF = PDFDocument(url: emptyPDF)?.string ?? ""
assert(codexPDF.contains("RECEIPTS · CODEX ONLY") && codexPDF.contains("END OF DAY · 1 item") && !codexPDF.contains("1 items"))
print("Receipts provider and PDF checks passed: four sources, read-only WAL snapshots, token/tool deduplication, privacy, and complete pagination.")

// Compressed Codex rollouts (.jsonl.zst). These frames are built by hand from raw and RLE blocks (RFC 8878, section 3.1.1),
// so no compressor is needed; the fixture further down comes from the zstd encoder and covers compressed blocks.
enum ZstdBlock { case raw(Data), rle(UInt8, Int) }
func zstdFrame(_ blocks: [ZstdBlock], windowLog: Int = 17) -> Data {
    var frame = Data([0x28, 0xB5, 0x2F, 0xFD, 0x00, UInt8((windowLog - 10) << 3)])  // magic, no content size, window size
    for (index, block) in blocks.enumerated() {
        var type = 0, size = 0, body = Data()
        switch block {
        case .raw(let data): size = data.count; body = data
        case .rle(let byte, let count): type = 1; size = count; body = Data([byte])
        }
        let header = size << 3 | type << 1 | (index == blocks.count - 1 ? 1 : 0)
        frame.append(contentsOf: [UInt8(header & 0xFF), UInt8(header >> 8 & 0xFF), UInt8(header >> 16 & 0xFF)])
        frame.append(body)
    }
    return frame
}
/// `data` as `frames` frames of raw blocks, cut at byte offsets that fall inside lines.
func zstd(_ data: Data, frames: Int = 1, block: Int = 1000) -> Data {
    let length = max(1, (data.count + frames - 1) / frames)
    return stride(from: 0, to: max(data.count, 1), by: length).reduce(into: Data()) { result, start in
        let part = data.subdata(in: start..<min(start + length, data.count))
        result += zstdFrame(stride(from: 0, to: max(part.count, 1), by: block).map { .raw(part.subdata(in: $0..<min($0 + block, part.count))) })
    }
}
func rollout(_ relative: String, _ data: Data, home: URL) throws -> URL {
    let url = home.appendingPathComponent(".codex/" + relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url); return url
}
func tinyRollout(_ id: String) throws -> Data {
    try encode([codex("session_meta", "2026-09-22T16:00:00Z", ["id": id, "cwd": "/Work/" + id]),
        codex("response_item", "2026-09-22T16:01:00Z", ["type": "message", "role": "user", "content": [["text": "PRIVATE TINY"]]])])
}
// The same rollout, plain and as three frames: over 128 KiB, so lines also cross the reader's input and output chunks.
let rolloutData = try encode([
    codex("session_meta", "2026-09-22T13:02:00Z", ["id": "zst", "cwd": "/Work/zst"]),
    codex("response_item", "2026-09-22T13:04:00Z", ["type": "message", "role": "user", "content": [["type": "input_text", "text": "PRIVATE ZST PROMPT"]]]),
    codex("response_item", "2026-09-22T13:06:00Z", ["type": "function_call", "name": "exec_command", "call_id": "command", "arguments": "{\"cmd\":\"git commit -m zst\"}"]),
    codex("token_usage_record", "2026-09-22T13:07:00Z", ["response_id": "response", "usage": ["input_tokens": 15, "output_tokens": 23]])]
    + (0..<3000).map { codex("event_msg", "2026-09-22T14:00:00Z", ["type": "agent_reasoning", "text": "Filler \($0) " + String(repeating: "x", count: 150)]) }
    + [codex("response_item", "2026-09-23T13:00:00Z", ["type": "message", "role": "user", "content": [["type": "input_text", "text": "PRIVATE ZST SECOND DAY"]]])])
let plainHome = root.appendingPathComponent("zstd-plain"), packedHome = root.appendingPathComponent("zstd-packed")
let plainRollout = try rollout("sessions/2026/09/22/rollout-zst.jsonl", rolloutData, home: plainHome)
let packedRollout = try rollout("sessions/2026/09/22/rollout-zst.jsonl.zst", zstd(rolloutData, frames: 3), home: packedHome)
let plainStore = TranscriptStore(home: plainHome), packedStore = TranscriptStore(home: packedHome)
plainStore.scan(); packedStore.scan()
assert(plainStore.warnings.isEmpty && packedStore.warnings.isEmpty, "\(packedStore.warnings)")
assert(packedStore.receipts.count == 2 && packedStore.receipts == plainStore.receipts, "a compressed rollout counts as its plain copy")
let packedItem = packedStore.receipt(on: first).projects.flatMap(\.items).first { $0.id == "Codex:zst" }
assert(packedItem?.requests == 1 && packedItem?.activity.commits == 1 && packedItem?.activity.inputTokens == 15)
let packedFile = try packedStore.parseCodex(packedRollout, modified: first, size: 0), plainFile = try plainStore.parseCodex(plainRollout, modified: first, size: 0)
assert(packedFile.contentSize == rolloutData.count && plainFile.contentSize == nil, "decompressed bytes")
let unnamed = try rollout("sessions/2026/09/22/rollout-unnamed.jsonl.zst", zstd(encode([codex("response_item", "2026-09-22T16:00:00Z",
    ["type": "message", "role": "user", "content": [["text": "PRIVATE UNNAMED"]]])])), home: packedHome)
let unnamedFile = try packedStore.parseCodex(unnamed, modified: first, size: 0)
assert(unnamedFile.session == "Codex:rollout-unnamed", "both extensions leave the name")

// Copies of one session compare by decompressed size. The compressed copy below holds one more request than the plain
// one yet is far smaller on disk (1 MiB of spaces between JSON tokens as RLE blocks), so it must win. Its last block
// expands past what the reader's output buffer has left, so the frame's output outlasts its input.
let copyHead = try encode([codex("session_meta", "2026-09-22T15:00:00Z", ["id": "copied", "cwd": "/Work/copied"]),
    codex("response_item", "2026-09-22T15:01:00Z", ["type": "message", "role": "user", "content": [["text": "PRIVATE FIRST"]]])])
    + Data("{\"type\":\"event_msg\",".utf8)
let copyPadding = Data("\"timestamp\":\"2026-09-22T15:02:00Z\"}\n".utf8)
let copyTail = try encode([codex("response_item", "2026-09-22T15:03:00Z", ["type": "message", "role": "user", "content": [["text": "PRIVATE SECOND"]]])])
    + Data(repeating: 32, count: 128 * 1024)  // trailing whitespace: not a record
let partialCopy = copyHead + Data(repeating: 32, count: 8 * 128 * 1024) + copyPadding
let fullerCopy = zstdFrame([.raw(copyHead)] + Array(repeating: ZstdBlock.rle(32, 128 * 1024), count: 8)
    + [.raw(copyPadding + copyTail.dropLast(128 * 1024)), .rle(32, 128 * 1024)])
assert(fullerCopy.count < 1000 && partialCopy.count > 1_000_000)
let copyHome = root.appendingPathComponent("zstd-copies")
let partialURL = try rollout("sessions/2026/09/22/rollout-copied.jsonl", partialCopy, home: copyHome)
let fullerURL = try rollout("archived_sessions/rollout-copied.jsonl.zst", fullerCopy, home: copyHome)
let copies = TranscriptStore(home: copyHome); copies.scan()
func copiedRequests() -> [Int] { copies.receipt(on: first).projects.flatMap(\.items).filter { $0.id == "Codex:copied" }.map(\.requests) }
assert(copies.warnings.isEmpty && copiedRequests() == [2], "the fuller compressed copy owns the session: \(copiedRequests())")
try (partialCopy + copyTail).write(to: partialURL)
copies.scan()
assert(copies.warnings.isEmpty && copiedRequests() == [2], "identical plain and compressed copies count once")
let fullerFile = try copies.parseCodex(fullerURL, modified: first, size: 0)
assert(fullerFile.contentSize == partialCopy.count + copyTail.count, "the decompressed size matches the plain copy")

// Damaged, truncated and oversized input: each file is refused with a warning and adds nothing. A zero-byte file has
// no frame, so it is truncated too, while a frame with no content is an empty rollout. A frame's window is bounded, and a line over 32 MiB once decompressed (from a file of about 1 KB) is
// refused like a plain one rather than held in memory.
let tiny = try tinyRollout("damaged"), tinyFrame = zstd(tiny, block: 64)
let brokenRollouts: [(String, Data)] = [
    ("not-zstd", tiny),
    ("reserved-block", tinyFrame.prefix(6) + Data([0x07, 0x00, 0x00])),  // block type 3 is reserved
    ("trailing-bytes", tinyFrame + Data("junk".utf8)),
    ("zero-bytes", Data()),
    ("cut-in-header", tinyFrame.prefix(5)),
    ("cut-in-block", tinyFrame.prefix(tinyFrame.count - 10)),
    ("cut-between-blocks", tinyFrame.prefix(6 + 3 + 64)),
    ("cut-in-second-frame", zstd(tiny, frames: 2).dropLast()),
    ("window-too-large", zstdFrame([.raw(tiny)], windowLog: 28)),  // 256 MiB
    ("oversized-line", zstdFrame([.raw(Data("{\"a\":\"".utf8))] + Array(repeating: ZstdBlock.rle(120, 128 * 1024), count: 257)))]
assert(brokenRollouts.last!.1.count < 1100)
let damagedHome = root.appendingPathComponent("zstd-damaged")
for (name, data) in brokenRollouts { _ = try rollout("sessions/2026/09/22/rollout-\(name).jsonl.zst", data, home: damagedHome) }
_ = try rollout("sessions/2026/09/22/rollout-empty.jsonl.zst", zstdFrame([.raw(Data())]), home: damagedHome)
let damagedStore = TranscriptStore(home: damagedHome); damagedStore.scan()
let damagedWarnings = Set(brokenRollouts.map { "Could not read Codex: rollout-\($0.0).jsonl.zst" + ($0.0 == "oversized-line" ? " (record exceeds 32 MiB)" : "") })
assert(Set(damagedStore.warnings) == damagedWarnings && damagedStore.warnings.count == brokenRollouts.count, "\(damagedStore.warnings)")
assert(damagedStore.receipts.isEmpty, "a damaged rollout adds nothing")
// A rollout that decoded before and is now cut short, or cut to zero bytes, keeps its last good parse, as plain history does.
let keptHome = root.appendingPathComponent("zstd-kept")
let keptURL = try rollout("sessions/2026/09/22/rollout-kept.jsonl.zst", zstd(try tinyRollout("kept")), home: keptHome)
let kept = TranscriptStore(home: keptHome); kept.scan()
for cut in [zstd(try tinyRollout("kept")).dropLast(2), Data()] {
    try cut.write(to: keptURL)
    kept.scan()
    assert(kept.warnings == ["Could not read Codex: rollout-kept.jsonl.zst"] && kept.receipt(on: first).projects.first?.items.first?.requests == 1,
        "cut to \(cut.count) bytes")
}

// A frame whose content is an exact multiple of the reader's 128 KiB output buffer ends with that buffer full; the
// reader must not then wait for another frame. RLE padding keeps each file's input inside one read, as compressed
// rollouts are, so the frame finishes in the call that fills the buffer. Checked alone and followed by another frame.
let bufferSize = Int(ZSTD_DStreamOutSize())
assert(bufferSize == 128 * 1024)
func exactFrame(_ id: String, _ length: Int) throws -> (plain: Data, frame: Data) {
    let lines = try tinyRollout(id), padding = length - lines.count - 1  // spaces, then a newline: not a record
    let runs = Array(repeating: 128 * 1024, count: padding / (128 * 1024)) + [padding % (128 * 1024)]
    let frame = zstdFrame([.raw(lines)] + runs.filter { $0 > 0 }.map { ZstdBlock.rle(32, $0) } + [.raw(Data([10]))])
    return (lines + Data(repeating: 32, count: padding) + Data([10]), frame)
}
let exactHome = root.appendingPathComponent("zstd-exact"), exactPlainHome = root.appendingPathComponent("zstd-exact-plain")
let one = try exactFrame("exact-one", bufferSize), two = try exactFrame("exact-two", 2 * bufferSize)
let lead = try exactFrame("exact-lead", bufferSize), next = try tinyRollout("exact-next")
for (name, plain, packed) in [("one", one.plain, one.frame), ("two", two.plain, two.frame),
                              ("followed", lead.plain + next, lead.frame + zstd(next))] {
    _ = try rollout("sessions/2026/09/22/rollout-\(name).jsonl", plain, home: exactPlainHome)
    let url = try rollout("sessions/2026/09/22/rollout-\(name).jsonl.zst", packed, home: exactHome)
    assert(packed.count < 1000, name)
    let decoded = (try? TranscriptStore.jsonLines(url) { _ in }) ?? -1
    assert(decoded == plain.count && decoded % bufferSize == (name == "followed" ? next.count : 0), "\(name): \(decoded)")
}
let exactStore = TranscriptStore(home: exactHome), exactPlain = TranscriptStore(home: exactPlainHome)
exactStore.scan(); exactPlain.scan()
assert(exactStore.warnings.isEmpty, "\(exactStore.warnings)")
let exactItems = exactStore.receipt(on: first).projects.flatMap(\.items)
assert(exactStore.receipts == exactPlain.receipts && exactItems.count == 3, "exact multiples count as plain copies")
assert(exactItems.first { $0.id == "Codex:exact-lead" }?.requests == 2, "the following frame's request is read")  // its first session_meta names the file

// The parse cache. A cache that predates compressed rollouts (no contentSize anywhere) is reused for its plain files;
// Codex then compresses a rollout and removes the plain copy, which changes no count; and a cached compressed rollout
// is not decompressed again. An unreadable file proves a store did not re-read it.
let cachedHome = root.appendingPathComponent("zstd-cache"), zstdCache = root.appendingPathComponent("zstd-cache/ParseCache.json")
let olderPlain = try rollout("sessions/2026/09/22/rollout-zst.jsonl", rolloutData, home: cachedHome)
func cachedStore() -> TranscriptStore { let store = TranscriptStore(home: cachedHome, cacheURL: zstdCache); store.scan(); return store }
func cacheJSON() throws -> String { String(decoding: try Data(contentsOf: zstdCache), as: UTF8.self) }
_ = cachedStore()
let olderCache = try cacheJSON()
assert(!olderCache.contains("contentSize"), "the cache as older builds wrote it")
let otherZst = try rollout("sessions/2026/09/22/rollout-other.jsonl.zst", zstd(try tinyRollout("other")), home: cachedHome)
try permit(olderPlain, 0)
let upgraded = cachedStore()
try permit(olderPlain, 0o644)
let coldCached = TranscriptStore(home: cachedHome); coldCached.scan()
assert(upgraded.warnings.isEmpty && upgraded.receipts == coldCached.receipts, "an older cache is reused: \(upgraded.warnings)")
let upgradedCache = try cacheJSON()
assert(upgradedCache.contains("contentSize"))
var negativeSize = try JSONDecoder().decode(ParseCache.self, from: Data(upgradedCache.utf8))
for key in negativeSize.files.keys where negativeSize.files[key]!.contentSize != nil { negativeSize.files[key]!.contentSize = -1 }
assert(!negativeSize.isValid, "a negative decompressed size rebuilds the cache")
try FileManager.default.removeItem(at: olderPlain)
let compressedURL = try rollout("sessions/2026/09/22/rollout-zst.jsonl.zst", zstd(rolloutData, frames: 2), home: cachedHome)
let replaced = cachedStore()
assert(replaced.warnings.isEmpty && replaced.receipts == upgraded.receipts, "compressing a rollout changes no count")
try permit(compressedURL, 0); try permit(otherZst, 0)
let reused = cachedStore()
try permit(compressedURL, 0o644); try permit(otherZst, 0o644)
assert(reused.warnings.isEmpty && reused.receipts == replaced.receipts, "a cached compressed rollout is not decompressed again")

// Compressed blocks (Huffman literals, FSE sequences): `zstd -19 --no-check` (zstd 1.6.0) of fixtureText, base64.
let fixtureText = #"""
{"timestamp":"2026-09-24T13:00:00Z","type":"session_meta","payload":{"id":"fixture","cwd":"/Work/fixture"}}
{"timestamp":"2026-09-24T13:01:00Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Compressed fixture request"}]}}
{"timestamp":"2026-09-24T13:02:00Z","type":"response_item","payload":{"type":"function_call","name":"exec_command","call_id":"c1","arguments":"{\"cmd\":\"git commit -m fixture\"}"}}
{"timestamp":"2026-09-24T13:03:00Z","type":"response_item","payload":{"type":"custom_tool_call","name":"apply_patch","call_id":"p1","input":"*** Begin Patch\n*** Update File: /Work/fixture/a.swift\n*** End Patch"}}
{"timestamp":"2026-09-24T13:04:00Z","type":"event_msg","payload":{"type":"agent_reasoning","text":"Reading the fixture files one by one and checking each count against the plain copy."}}
{"timestamp":"2026-09-24T13:05:00Z","type":"event_msg","payload":{"type":"agent_reasoning","text":"Reading the fixture files two by two and checking each total against the plain copy."}}
{"timestamp":"2026-09-24T13:06:00Z","type":"event_msg","payload":{"type":"agent_reasoning","text":"Reading the fixture lines one by one and checking each count against the plain copy."}}
{"timestamp":"2026-09-24T13:07:00Z","type":"event_msg","payload":{"type":"agent_reasoning","text":"Reading the fixture lines two by two and checking each total against the plain copy."}}
{"timestamp":"2026-09-24T13:08:00Z","type":"event_msg","payload":{"type":"agent_reasoning","text":"Comparing the compressed copy with the plain copy, line by line, before counting anything."}}
{"timestamp":"2026-09-24T13:09:00Z","type":"event_msg","payload":{"type":"agent_reasoning","text":"Comparing the plain copy with the compressed copy, block by block, before counting anything."}}
{"timestamp":"2026-09-24T13:10:00Z","type":"response_item","payload":{"type":"function_call","name":"exec_command","call_id":"c2","arguments":"{\"cmd\":\"swift build\"}"}}
{"timestamp":"2026-09-24T13:11:00Z","type":"token_usage_record","payload":{"response_id":"r1","usage":{"input_tokens":120,"output_tokens":45}}}
{"timestamp":"2026-09-24T13:12:00Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Second compressed fixture request"}]}}
{"timestamp":"2026-09-24T13:13:00Z","type":"token_usage_record","payload":{"response_id":"r2","usage":{"input_tokens":80,"output_tokens":30}}}

"""#
let fixtureZst = Data(base64Encoded: "KLUv/WCVCHUSABZcVB8gdR5ZrRZ2FMGKVuOemjc6GTTr3vzRtlCoi+oAkAGASwBJAEsAfrVIbdb3upT+8PI7ab1uKcC2ETqWVgigxxK71T4ENwx5ZDHWNIq69ru8JoX3+mWLvYqeJbZMk1WgJoZKsJgEiGqq2OIq+69L+DwKr7AxRgrcw4wxFmMw+Rgzuj9dapltlph68GKJsdlS0nc9D7nsGWO/f1PbVJmN/7rmcesc5ve6rZI22GKJP+R/vVYnvFj8039SG1Ojz3Fee+c557VI43xSdz065x3WHskmnPS226yzK6+f/nEDNh2/gaA7aIKzPMKH82+sUiYG4ibMnOECgUDlvO96iWKtHSn9S9K/WoBt26aCoqLPJdV2MLxGWZoqirKYpc/t5Vlf7ZreoU9tEWoaV01U59G44Lxotlu6cY2TJM5DkHu2FYkJIyL206egPwxENda/E3bW7gNroEEtY0pJMCMjSmEYA2BEqGh0DkZ4s22OmoQKBPxJ2PBaY+mbZlL8HtwXAwsPkVbyZENbDSwMn24tmuUn+4URZ+GScgF2OIBNw0hBuouu2wRi7frZr9QKThHDQQagXDCKHHbEFut2MccGYdaG3AIs+h8FSKjLJ6SZsHmdbkztn9Tp5ljhp/g8vgTkAxTA7xuWMAWecuztXjFzMqBN2I2gpax/Wa614Vo4LDhsE7uhDsUUCAbluGHx3YfkvVMe3YxhQLwLgbgKKDKQJxagIDVghv5pcEQUNj6mudGFd5UBFEMdoeyhIoTBH2CZX3+Z+zK0TgnQTwOoCqgq")!
let fixtureHome = root.appendingPathComponent("zstd-fixture"), fixturePlainHome = root.appendingPathComponent("zstd-fixture-plain")
let fixtureURL = try rollout("sessions/2026/09/24/rollout-fixture.jsonl.zst", fixtureZst, home: fixtureHome)
_ = try rollout("sessions/2026/09/24/rollout-fixture.jsonl", Data(fixtureText.utf8), home: fixturePlainHome)
let fixtureHandle = try FileHandle(forReadingFrom: fixtureURL), fixtureStream = try ZstdStream(fixtureHandle)
var fixtureDecoded = Data()
while let piece = try fixtureStream.read() { fixtureDecoded += piece }
try fixtureHandle.close()
assert(fixtureDecoded == Data(fixtureText.utf8), "the vendored decoder reproduces the encoder's input")
let fixtureStore = TranscriptStore(home: fixtureHome), fixturePlain = TranscriptStore(home: fixturePlainHome)
fixtureStore.scan(); fixturePlain.scan()
let fixtureDay = ReceiptDates.parse("2026-09-24")!, fixtureItem = fixtureStore.receipt(on: fixtureDay).projects.first?.items.first
assert(fixtureStore.warnings.isEmpty && fixtureStore.receipts == fixturePlain.receipts)
assert(fixtureItem?.requests == 2 && fixtureItem?.activity.commands == 2 && fixtureItem?.activity.commits == 1 && fixtureItem?.activity.edits == 1)
assert(fixtureItem?.activity.inputTokens == 200 && fixtureItem?.activity.outputTokens == 75)
print("Compressed Codex checks passed: plain and compressed copies match across frames and chunks, copies compare by content, damaged, truncated and oversized input is refused, and the parse cache is reused.")

if CommandLine.arguments.contains("--live") {
    let live = TranscriptStore(), start = Date()
    live.scan()
    var counts: [WorkSource: Int] = [:]
    for day in live.receipts.values {
        for project in day.projects { for item in project.items { counts[item.source, default: 0] += 1 } }
    }
    for source in WorkSource.allCases { print("Live \(source.rawValue): \(counts[source, default: 0]) session-days") }
    print("Live scan: \(Int(Date().timeIntervalSince(start))) seconds; \(live.warnings.count) warning(s)")
    for warning in live.warnings { print(warning) }
    fflush(stdout)
    assert(WorkSource.allCases.allSatisfy { counts[$0, default: 0] > 0 }, "each installed provider must yield actual local activity")
}
