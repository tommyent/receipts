import Foundation
import SQLite3

extension SessionDay {
    mutating func file(_ path: String, kind: String) {
        let name = URL(fileURLWithPath: path).lastPathComponent
        guard !name.isEmpty else { return }
        activity.files.insert(name)
        if kind == "read" { activity.reads += 1 } else if kind == "write" { activity.writes += 1 } else { activity.edits += 1 }
    }
    private static let commit = try! NSRegularExpression(pattern: #"\bgit\s+commit\b"#)
    private static let execTool = try! NSRegularExpression(pattern: #"tools\.(exec_command|apply_patch)\s*\("#)
    mutating func command(_ text: String) {
        activity.commands += 1
        if Self.commit.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { activity.commits += 1 }
    }
    mutating func recordTool(_ name: String, input: [String: Any], raw: String = "", kind: String = "") {
        let name = name.components(separatedBy: ".").last ?? name
        let path = (input["file_path"] ?? input["target_file"] ?? input["notebook_path"] ?? input["path"] ?? input["AbsolutePath"] ?? input["TargetFile"]) as? String
        if ["Read", "read_file", "view_file"].contains(name), let path { file(path, kind: "read") }
        else if ["Write", "write", "write_file", "create_file", "write_to_file"].contains(name), let path { file(path, kind: "write") }
        else if ["Edit", "MultiEdit", "NotebookEdit", "edit", "edit_file", "replace", "replace_file_content", "multi_replace_file_content"].contains(name), let path { file(path, kind: "edit") }
        else if name == "apply_patch" {
            let patch = (input["patch"] as? String ?? raw).replacingOccurrences(of: "\\n", with: "\n")
            var seen: Set<String> = []
            for line in patch.components(separatedBy: .newlines) {
                for (prefix, change) in [("*** Add File: ", "write"), ("*** Update File: ", "edit"), ("*** Delete File: ", "edit")] where line.hasPrefix(prefix) {
                    let path = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if seen.insert(path).inserted { file(path, kind: change) }
                }
            }
        } else if ["Bash", "exec_command", "shell_command", "run_terminal_command", "run_command", "shell"].contains(name) {
            command((input["command"] ?? input["cmd"] ?? input["CommandLine"]) as? String ?? raw)
        } else if name == "exec" {
            // ponytail: recognize literal Codex tool calls inside JS wrappers; a full JS parser is unnecessary for a work receipt.
            let code = input["code"] as? String ?? raw
            var patches = false
            for match in Self.execTool.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                if let range = Range(match.range(at: 1), in: code), code[range] == "exec_command" { command("") } else { patches = true }
            }
            // Patch text is often assigned before its call, so read the whole wrapper once rather than once per call.
            // ponytail: repeated patches to one file in one wrapper count as one edit; split per call if that matters.
            if patches { recordTool("apply_patch", input: [:], raw: code) }
        } else if let path, ["read", "write", "edit"].contains(kind) { file(path, kind: kind) }  // e.g. Grok search_replace
    }
}

extension TranscriptStore {
    func parseCodex(_ url: URL, modified: Date, size: Int) throws -> TranscriptFile {
        let compressed = url.pathExtension == "zst"  // rollout-….jsonl.zst
        var path = "/Unknown project", session = (compressed ? url.deletingPathExtension() : url).deletingPathExtension().lastPathComponent
        var buckets: [Date: SessionDay] = [:], seen: Set<String> = []
        var usage: [String: (Date, Int, Int)] = [:], fallbackUsage: [Date: Activity] = [:]
        var previousInput = 0, previousOutput = 0, responseUsers = false, named = false
        var role: SessionRole?, parent: String?, disputed = false
        var fallbackPrompts: [Date: (Date, Int, [Int])] = [:]
        let content = try Self.jsonLines(url) { object in
            let type = object["type"] as? String ?? "", payload = object["payload"] as? [String: Any] ?? [:]
            // A fork repeats its parent's session_meta after its own; only the first names this session.
            if type == "session_meta" && !named {
                named = true
                path = (payload["cwd"] as? String).map(Self.projectPath) ?? path
                session = payload["id"] as? String ?? payload["session_id"] as? String ?? session
                // Guardian approval reviews and spawned subagents are prompted by another agent, not the user. Only these
                // carry a parent; a user's fork (forked_from_id) is a session of its own.
                let subagent = (payload["source"] as? [String: Any])?["subagent"] as? [String: Any]
                if payload["thread_source"] as? String == "guardian_review" || subagent?["other"] as? String == "guardian" { role = .review }
                else if subagent != nil { role = .subagent }
                if role != nil {
                    // Two different parents in one record are ambiguous: link nothing.
                    let named = Set([payload["parent_thread_id"], (subagent?["thread_spawn"] as? [String: Any])?["parent_thread_id"]]
                        .compactMap { $0 as? String }.filter { !$0.isEmpty })
                    parent = named.count == 1 ? named.first : nil; disputed = named.count > 1
                }
            }
            let delegated = role != nil
            if type == "turn_context" {
                path = (payload["cwd"] as? String).map(Self.projectPath) ?? path
            }
            guard let time = timestamp(object["timestamp"]) else { return }
            let date = ReceiptDates.day(time), hour = Calendar.current.component(.hour, from: time)
            var bucket = buckets[date] ?? SessionDay(path: path, session: session, date: date, start: time, source: .codex)
            bucket.path = path; bucket.session = session
            if type == "response_item" {
                let itemType = payload["type"] as? String ?? ""
                if itemType == "message" && payload["role"] as? String == "user" {
                    responseUsers = true
                    let text = (payload["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: " ")
                    if Self.isWorkPrompt(text) {
                        if delegated { bucket.subagentPrompts += 1 } else { bucket.prompts += 1; bucket.activity.hours[hour] += 1 }
                        bucket.start = min(bucket.start, time)
                    }
                }
                if itemType == "function_call" || itemType == "custom_tool_call" {
                    let id = payload["call_id"] as? String ?? payload["id"] as? String ?? String(object["ordinal"] as? Int ?? 0) + time.description
                    if seen.insert(id).inserted {
                        let argument = payload["arguments"] as? String ?? ""
                        let input = (try? JSONSerialization.jsonObject(with: Data(argument.utf8)) as? [String: Any]) ?? [:]
                        bucket.recordTool(payload["name"] as? String ?? "", input: input, raw: payload["input"] as? String ?? argument)
                        bucket.activity.hours[hour] += 1
                    }
                }
            }
            if type == "token_usage_record", let values = payload["usage"] as? [String: Any] {
                let id = payload["response_id"] as? String ?? String(object["ordinal"] as? Int ?? 0) + time.description
                let prior = usage[id] ?? (date, 0, 0)
                usage[id] = (prior.0, max(prior.1, WorkCount.read(values["input_tokens"])), max(prior.2, WorkCount.read(values["output_tokens"])))
            }
            if type == "event_msg" {
                if payload["type"] as? String == "user_message", let text = payload["message"] as? String, Self.isWorkPrompt(text) {
                    var item = fallbackPrompts[date] ?? (time, 0, Array(repeating: 0, count: 24))
                    item.1 += 1; item.2[hour] += 1; fallbackPrompts[date] = item
                }
                if payload["type"] as? String == "token_count", let info = payload["info"] as? [String: Any], let values = info["total_token_usage"] as? [String: Any] {
                    let input = WorkCount.read(values["input_tokens"]), output = WorkCount.read(values["output_tokens"])
                    var activity = fallbackUsage[date] ?? Activity()
                    activity.inputTokens = WorkCount.add(activity.inputTokens, max(0, input - previousInput))
                    activity.outputTokens = WorkCount.add(activity.outputTokens, max(0, output - previousOutput))
                    previousInput = max(previousInput, input); previousOutput = max(previousOutput, output)
                    fallbackUsage[date] = activity
                }
            }
            buckets[date] = bucket
        }
        if !responseUsers {
            for (date, prompt) in fallbackPrompts {
                var bucket = buckets[date] ?? SessionDay(path: path, session: session, date: date, start: prompt.0, source: .codex)
                if role != nil { bucket.subagentPrompts += prompt.1 } else {
                    bucket.prompts += prompt.1
                    for hour in 0..<24 { bucket.activity.hours[hour] += prompt.2[hour] }
                }
                buckets[date] = bucket
            }
        }
        if usage.isEmpty {
            for (date, activity) in fallbackUsage { buckets[date]?.activity.add(activity) }
        } else {
            for (date, input, output) in usage.values {
                guard var bucket = buckets[date] else { continue }
                bucket.activity.inputTokens = WorkCount.add(bucket.activity.inputTokens, input)
                bucket.activity.outputTokens = WorkCount.add(bucket.activity.outputTokens, output)
                buckets[date] = bucket
            }
        }
        return TranscriptFile(modified: modified, size: size, buckets: Array(buckets.values), title: nil, delegated: role != nil,
            role: role, session: WorkSource.codex.rawValue + ":" + session, parent: parent.map { WorkSource.codex.rawValue + ":" + $0 }, disputed: disputed,
            contentSize: compressed ? content : nil)
    }

    /// `knownSubagent` is the last classification, kept when the session has no summary to say otherwise.
    func parseGrok(_ url: URL, modified: Date, size: Int, knownSubagent: Bool = false) throws -> TranscriptFile {
        let summaryURL = url.deletingLastPathComponent().appendingPathComponent("summary.json")
        var summary: [String: Any]?
        if FileManager.default.fileExists(atPath: summaryURL.path) {
            // An unreadable summary would silently drop the title and subagent flag; failing keeps the last good parse and warns.
            let data = try Self.boundedData(summaryURL)
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
            summary = object
        }
        let info = summary?["info"] as? [String: Any] ?? [:]
        let encoded = url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent.removingPercentEncoding ?? ""
        let path = Self.projectPath(info["cwd"] as? String ?? (encoded.hasPrefix("/") ? encoded : "/Grok"))
        let session = info["id"] as? String ?? url.deletingLastPathComponent().lastPathComponent
        let title = (summary?["generated_title"] as? String).flatMap(Self.safeTitle)
        // A subagent session's prompt comes from the parent agent, not the user. User sessions' summaries have no session_kind.
        let delegated = summary.map { $0["session_kind"] as? String == "subagent" } ?? knownSubagent
        var buckets: [Date: SessionDay] = [:], prompts: Set<String> = [], turns: Set<String> = [], children: Set<String> = []
        var tools: [String: (Date, [String: Any])] = [:]
        try Self.jsonLines(url) { object in
            guard let time = timestamp(object["timestamp"]), let params = object["params"] as? [String: Any],
                let update = params["update"] as? [String: Any] else { return }
            let date = ReceiptDates.day(time), kind = update["sessionUpdate"] as? String ?? ""
            // A spawned subagent is this session's child only when the event says this session spawned it.
            if kind == "subagent_spawned", update["parent_session_id"] as? String == session,
                let child = update["child_session_id"] as? String, !child.isEmpty { children.insert(WorkSource.grok.rawValue + ":" + child) }
            let meta = update["_meta"] as? [String: Any] ?? [:]
            var bucket = buckets[date] ?? SessionDay(path: path, session: session, date: date, start: time, source: .grok)
            if kind == "user_message_chunk", let content = update["content"] as? [String: Any],
                let text = content["text"] as? String, Self.isWorkPrompt(text) {
                let id = String(meta["promptIndex"] as? Int ?? -1) + ":" + ReceiptDates.iso(date)
                if prompts.insert(id).inserted {
                    if delegated { bucket.subagentPrompts += 1 } else { bucket.prompts += 1; bucket.activity.hours[Calendar.current.component(.hour, from: time)] += 1 }
                }
            }
            if kind == "tool_call" || kind == "tool_call_update", let id = update["toolCallId"] as? String {
                var value = tools[id] ?? (time, [:])
                let oldMeta = value.1["_meta"] as? [String: Any] ?? [:], newMeta = update["_meta"] as? [String: Any] ?? [:]
                var mergedMeta = oldMeta; mergedMeta.merge(newMeta) { _, new in new }
                var description = oldMeta["x.ai/tool"] as? [String: Any] ?? [:]
                description.merge(newMeta["x.ai/tool"] as? [String: Any] ?? [:]) { _, new in new }
                if !description.isEmpty { mergedMeta["x.ai/tool"] = description }
                value.1.merge(update) { _, new in new }; value.1["_meta"] = mergedMeta
                tools[id] = value
            }
            if kind == "turn_completed", let values = update["usage"] as? [String: Any] {
                let id = (update["prompt_id"] as? String) ?? (update["prompt_id"] as? Int).map(String.init) ?? time.description
                if turns.insert(id).inserted {
                    bucket.activity.inputTokens = WorkCount.add(bucket.activity.inputTokens, WorkCount.read(values["inputTokens"]))
                    bucket.activity.outputTokens = WorkCount.add(bucket.activity.outputTokens, WorkCount.read(values["outputTokens"]))
                }
            }
            buckets[date] = bucket
        }
        for (time, tool) in tools.values {
            let date = ReceiptDates.day(time), meta = tool["_meta"] as? [String: Any] ?? [:]
            let description = meta["x.ai/tool"] as? [String: Any] ?? [:]
            var input = description["input"] as? [String: Any] ?? tool["rawInput"] as? [String: Any] ?? [:]
            if let locations = tool["locations"] as? [[String: Any]], input["path"] == nil { input["path"] = locations.first?["path"] }
            buckets[date]?.recordTool(description["name"] as? String ?? "", input: input,
                kind: tool["kind"] as? String ?? description["kind"] as? String ?? "")
            buckets[date]?.activity.hours[Calendar.current.component(.hour, from: time)] += 1
        }
        return TranscriptFile(modified: modified, size: size, buckets: Array(buckets.values), title: title, delegated: delegated,
            session: WorkSource.grok.rawValue + ":" + session, children: children.sorted())
    }

    private static func sqliteSnapshot<T>(_ url: URL, read: (OpaquePointer) throws -> T) throws -> T {
        // Only this private copy is writable, allowing SQLite to recover a live WAL without touching history or SHM.
        return try ReceiptTemporary.withDirectory("receipts-agy-") { temporary in
        let fm = FileManager.default
        let snapshot = temporary.appendingPathComponent(url.lastPathComponent)
        let paths = [url, URL(fileURLWithPath: url.path + "-wal")].filter { fm.fileExists(atPath: $0.path) }
        let before = try paths.map { try $0.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) }
        for original in paths {
            let copy = temporary.appendingPathComponent(original.lastPathComponent)
            try fm.copyItem(at: original, to: copy)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
        }
        let after = try paths.map { try $0.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) }
        guard zip(before, after).allSatisfy({ $0.fileSize == $1.fileSize && $0.contentModificationDate == $1.contentModificationDate }) else { throw CocoaError(.fileReadUnknown) }
        var database: OpaquePointer?
        guard sqlite3_open_v2(snapshot.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let database else {
            sqlite3_close(database); throw CocoaError(.fileReadCorruptFile)
        }
        defer { sqlite3_close(database) }
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, Int32(Self.recordLimit))
        return try read(database)
        }
    }

    func antigravitySummaries(_ url: URL) throws -> [String: AntigravitySummary] {
        try Self.sqliteSnapshot(url) { database in
            var statement: OpaquePointer?
            // The nesting columns vary by version; read whichever exist, so older summaries keep their titles.
            var columns: Set<String> = []
            if sqlite3_prepare_v2(database, "PRAGMA table_info(conversation_summaries)", -1, &statement, nil) == SQLITE_OK {
                while sqlite3_step(statement) == SQLITE_ROW { if let name = sqlite3_column_text(statement, 1) { columns.insert(String(cString: name)) } }
            }
            sqlite3_finalize(statement)
            // Which fields this schema has: a field it lacks says nothing, and must not read as "top-level" or "no parent".
            let hasDepth = columns.contains("nesting_depth"), hasParent = columns.contains("parent_conversation_id")
            let depth = hasDepth ? "nesting_depth" : "0", parent = hasParent ? "parent_conversation_id" : "NULL"
            guard sqlite3_prepare_v2(database, "SELECT conversation_id, title, workspace_uris, \(depth), \(parent) FROM conversation_summaries",
                -1, &statement, nil) == SQLITE_OK else { throw CocoaError(.fileReadCorruptFile) }
            defer { sqlite3_finalize(statement) }
            func text(_ column: Int32) -> String? {
                sqlite3_column_text(statement, column).map { String(cString: $0) }
            }
            var summaries: [String: AntigravitySummary] = [:], result = sqlite3_step(statement)
            while result == SQLITE_ROW {
                if let id = text(0) {
                    let uris = text(2).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String] } ?? []
                    let workspace = uris.compactMap { URL(string: $0) }.first { $0.isFileURL }
                    let parent = text(4).flatMap { $0.isEmpty ? nil : $0 }
                    // Either signal alone proves nesting; proving the opposite takes both columns.
                    let nested = sqlite3_column_int(statement, 3) > 0 || parent != nil
                    summaries[id] = (text(1).flatMap(Self.safeTitle), workspace.map { Self.projectPath($0.path) }, nested, parent,
                        nested || (hasDepth && hasParent), hasParent)
                }
                result = sqlite3_step(statement)
            }
            if result == SQLITE_TOOBIG { throw HistoryReadError.tooLarge }
            guard result == SQLITE_DONE else { throw CocoaError(.fileReadCorruptFile) }
            return summaries
        }
    }

    /// `nested` marks a subagent conversation (from its summary): its task prompts come from the parent agent, not the user.
    func parseAntigravity(_ url: URL, modified: Date, size: Int, nested: Bool, parent: String? = nil) throws -> TranscriptFile {
        try Self.sqliteSnapshot(url) { database in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT step_type, metadata, step_payload FROM steps WHERE status = 3 ORDER BY idx", -1, &statement, nil) == SQLITE_OK else { throw CocoaError(.fileReadCorruptFile) }
            defer { sqlite3_finalize(statement) }
            var steps: [(Int, Date, ProtoFields, String?, [String: Any])] = [], path = "/Antigravity"
            func blob(_ column: Int32) -> Data {
                guard let pointer = sqlite3_column_blob(statement, column) else { return Data() }
                return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, column)))
            }
            var result = sqlite3_step(statement)
            while result == SQLITE_ROW {
                let metadata = ProtoFields(blob(1)), payload = ProtoFields(blob(2))
                let stamp = metadata.nested(1), seconds = stamp.integer(1)
                if seconds > 0 && seconds < 32_503_680_000 {
                    let time = Date(timeIntervalSince1970: Double(seconds) + Double(stamp.integer(2)) / 1e9)
                    let type = Int(sqlite3_column_int(statement, 0)), tool = metadata.nested(4)
                    let arguments = tool.string(3).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
                    // Retain only file/command metadata; never retain tool summaries, prompts, or file contents.
                    let input = arguments.filter { ["AbsolutePath", "TargetFile", "CommandLine", "Cwd"].contains($0.key) }
                    steps.append((type, time, payload, tool.string(2), input))
                    let cwd = type == 21 ? payload.nested(28).string(2) : input["Cwd"] as? String
                    if let cwd, cwd.hasPrefix("/"), !cwd.contains("/.gemini/antigravity/brain/") { path = Self.projectPath(cwd) }
                }
                result = sqlite3_step(statement)
            }
            if result == SQLITE_TOOBIG { throw HistoryReadError.tooLarge }
            guard result == SQLITE_DONE else { throw CocoaError(.fileReadCorruptFile) }
            var buckets: [Date: SessionDay] = [:]
            let session = url.deletingPathExtension().lastPathComponent
            for (type, time, payload, name, input) in steps {
                let date = ReceiptDates.day(time)
                var bucket = buckets[date] ?? SessionDay(path: path, session: session, date: date, start: time, source: .antigravity)
                var active = true
                // Verified completed steps: requests, file views, image output, shell commands, and current CLI tool calls.
                // ponytail: unknown step types stay uncounted; extend the map when their schema is verified.
                switch type {
                case 14 where nested: bucket.subagentPrompts += 1; buckets[date] = bucket; continue  // kept off the hourly strip
                case 14: bucket.prompts += 1
                case 9: if let file = payload.nested(15).string(1) { bucket.file(file, kind: "read") }
                case 91: if let file = payload.nested(104).string(2) { bucket.file(file, kind: "write") }
                case 21: bucket.command(payload.nested(28).string(23) ?? payload.nested(28).string(25) ?? "")
                case 132: bucket.recordTool(name ?? "", input: input)
                default: active = false
                }
                if active { bucket.activity.hours[Calendar.current.component(.hour, from: time)] += 1; buckets[date] = bucket }
            }
            return TranscriptFile(modified: modified, size: size, buckets: Array(buckets.values), title: nil, delegated: nested,
                session: WorkSource.antigravity.rawValue + ":" + session, parent: parent)
        }
    }

}

typealias AntigravitySummary = (title: String?, path: String?, nested: Bool, parent: String?, nestingKnown: Bool, parentKnown: Bool)

// The small protobuf wire reader only decodes numbered fields used above; it never searches arbitrary text for prompts or paths.
struct ProtoFields {
    private var bytes: [Int: Data] = [:]
    private var numbers: [Int: UInt64] = [:]
    init(_ data: Data) {
        let data = [UInt8](data); var position = 0
        func varint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: 0, to: 64, by: 7) {
                guard position < data.count else { return nil }
                let byte = data[position]; position += 1
                if shift == 63 && byte > 1 { return nil }
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value }
            }
            return nil
        }
        while position < data.count {
            guard let tag = varint(), tag >> 3 > 0, tag >> 3 <= UInt64(Int.max) else { return }
            let field = Int(tag >> 3)
            switch tag & 7 {
            case 0: guard let value = varint() else { return }; numbers[field] = value
            case 1: guard data.count - position >= 8 else { return }; position += 8
            case 2:
                guard let count = varint(), count <= UInt64(data.count - position) else { return }
                bytes[field] = Data(data[position..<position + Int(count)]); position += Int(count)
            case 5: guard data.count - position >= 4 else { return }; position += 4
            default: return
            }
        }
    }
    func integer(_ field: Int) -> UInt64 { numbers[field] ?? 0 }
    func string(_ field: Int) -> String? { bytes[field].flatMap { String(data: $0, encoding: .utf8) } }
    func nested(_ field: Int) -> ProtoFields { ProtoFields(bytes[field] ?? Data()) }
}
