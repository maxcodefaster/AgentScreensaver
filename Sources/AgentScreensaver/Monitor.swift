import Foundation
import SQLite3

enum AgentStatus: Int, Comparable {
    case attention = 0
    case working = 1
    case failed = 2
    case done = 3

    static func < (lhs: AgentStatus, rhs: AgentStatus) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct AgentSession: Identifiable, Equatable {
    let id: String
    let primaryName: String
    let secondaryTitle: String?
    let status: AgentStatus
    let currentStep: String
    let editedFiles: [String]
    let startedBusyAt: Date?
    let finishedAt: Date
    let updatedAt: Date
    let tokens: Int64
}

struct MonitorSnapshot: Equatable {
    let sessions: [AgentSession]
    let todayTokens: Int64
    let avg7dTokens: Int64

    static let empty = MonitorSnapshot(sessions: [], todayTokens: 0, avg7dTokens: 0)

    var globalStatus: AgentStatus? {
        if sessions.contains(where: { $0.status == .attention }) { return .attention }
        if sessions.contains(where: { $0.status == .working }) { return .working }
        if sessions.contains(where: { $0.status == .failed }) { return .failed }
        return sessions.isEmpty ? nil : .done
    }
}

enum Format {
    static func tokens(_ n: Int64) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000) }
        return "\(n)"
    }

    static func elapsed(since start: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(start)))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    static func relative(since end: Date, now: Date) -> String {
        let mins = max(0, Int(now.timeIntervalSince(end))) / 60
        if mins == 0 { return "gerade eben" }
        return mins < 60 ? "vor \(mins)m" : "vor \(mins / 60)h"
    }
}

final class OpenCodeMonitor: ObservableObject {
    @Published private(set) var snapshot: MonitorSnapshot = .empty

    private let retentionSeconds: TimeInterval = 30 * 60
    private let maxVisible = 5
    private let dbPath = "\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/share/opencode/opencode.db"
    private let queue = DispatchQueue(label: "com.maxcodefaster.agentscreensaver.db", qos: .utility)

    private var timer: DispatchSourceTimer?
    private var db: OpaquePointer?
    private var cache: [String: (updated: Int64, summary: PartSummary)] = [:]

    private struct PartSummary {
        let waitingQuestion: String?
        let latestStep: String?
        let editedFiles: [String]
    }

    deinit { stop() }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.poll()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 1.5, repeating: 1.5, leeway: .milliseconds(250))
            t.setEventHandler { [weak self] in self?.poll() }
            self.timer = t
            t.resume()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.timer?.cancel()
            self?.timer = nil
            if let db = self?.db { sqlite3_close(db); self?.db = nil }
        }
    }

    private func openIfNeeded() -> OpaquePointer? {
        if let db { return db }
        guard FileManager.default.fileExists(atPath: dbPath) else { return nil }
        var handle: OpaquePointer?
        if sqlite3_open_v2("file:\(dbPath)?mode=ro", &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI, nil) == SQLITE_OK, let handle {
            sqlite3_busy_timeout(handle, 250)
            db = handle
            return handle
        }
        if let handle { sqlite3_close(handle) }
        return nil
    }

    private func poll() {
        guard let db = openIfNeeded() else { return }
        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let cutoffMs = nowMs - Int64(retentionSeconds * 1000)

        struct Row {
            let id, title, dir: String
            let parentId, outcome: String?
            let tokens, updated: Int64
            let busy, idle: Int64?
        }

        var rows: [Row] = []
        let sql = """
        SELECT id, COALESCE(title,''), COALESCE(directory,''), parent_id,
               COALESCE(tokens_input,0)+COALESCE(tokens_output,0)+COALESCE(tokens_reasoning,0),
               time_updated, time_busy, time_idle, idle_outcome
        FROM session_v2
        WHERE time_archived IS NULL
          AND (time_updated >= ? OR (time_busy IS NOT NULL AND (time_idle IS NULL OR time_busy > time_idle)))
        ORDER BY time_updated DESC LIMIT 60
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_int64(stmt, 1, cutoffMs)
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(Row(
                    id: str(stmt, 0),
                    title: str(stmt, 1),
                    dir: str(stmt, 2),
                    parentId: optStr(stmt, 3),
                    outcome: optStr(stmt, 8),
                    tokens: sqlite3_column_int64(stmt, 4),
                    updated: sqlite3_column_int64(stmt, 5),
                    busy: optInt64(stmt, 6),
                    idle: optInt64(stmt, 7)
                ))
            }
            sqlite3_finalize(stmt)
        }

        func isBusy(_ r: Row) -> Bool {
            guard let b = r.busy, nowMs - r.updated < 6 * 3600 * 1000 else { return false }
            return r.idle.map { b > $0 } ?? true
        }

        var activeChildren: [String: Int] = [:]
        for r in rows where r.parentId != nil && isBusy(r) {
            activeChildren[r.parentId!, default: 0] += 1
        }

        var sessions: [AgentSession] = []
        for r in rows where r.parentId == nil {
            let subs = activeChildren[r.id, default: 0]
            let busy = isBusy(r) || subs > 0
            let finishMs = r.idle ?? r.updated
            if !busy && finishMs < cutoffMs { continue }

            let summary = partSummary(db: db, sessionId: r.id, updated: r.updated)

            // Only truly active question/secret prompts trigger attention (never stale doorbell flags)
            let status: AgentStatus
            let step: String
            if busy, let q = summary.waitingQuestion {
                status = .attention
                step = q
            } else if busy {
                status = .working
                let base = summary.latestStep ?? "Denkt nach…"
                step = subs > 0 ? "\(base) · +\(subs) Subagent\(subs > 1 ? "s" : "")" : base
            } else if r.outcome == "failed" {
                status = .failed
                step = "Mit Fehler gestoppt"
            } else {
                status = .done
                step = r.outcome == "interrupted" ? "Pausiert" : "Fertig"
            }

            let isScratch = r.dir.isEmpty || r.dir.contains("/.t3/scratch/")
            let folder = URL(fileURLWithPath: r.dir).lastPathComponent
            let primary = isScratch ? (r.title.isEmpty ? "Scratch" : r.title) : (folder.isEmpty ? "OpenCode" : folder)
            let trimmedTitle = r.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let secondary = (isScratch || trimmedTitle.isEmpty || trimmedTitle.caseInsensitiveCompare(primary) == .orderedSame) ? nil : trimmedTitle

            sessions.append(AgentSession(
                id: r.id,
                primaryName: primary,
                secondaryTitle: secondary,
                status: status,
                currentStep: step,
                editedFiles: summary.editedFiles,
                startedBusyAt: r.busy.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                finishedAt: Date(timeIntervalSince1970: Double(finishMs) / 1000),
                updatedAt: Date(timeIntervalSince1970: Double(r.updated) / 1000),
                tokens: r.tokens
            ))
        }

        sessions.sort { $0.status != $1.status ? $0.status < $1.status : $0.updatedAt > $1.updatedAt }

        let startOfToday = Calendar.current.startOfDay(for: now)
        let dayStartMs = Int64(startOfToday.timeIntervalSince1970 * 1000)
        let sevenDaysAgoMs = dayStartMs - Int64(7 * 24 * 3600 * 1000)
        var todayTokens: Int64 = 0
        var avg7dTokens: Int64 = 0
        var tokStmt: OpaquePointer?
        let tokSql = """
        SELECT
          COALESCE(SUM(CASE WHEN time_created >= ? THEN COALESCE(tokens_input,0)+COALESCE(tokens_output,0)+COALESCE(tokens_reasoning,0) ELSE 0 END), 0),
          COALESCE(SUM(CASE WHEN time_created >= ? AND time_created < ? THEN COALESCE(tokens_input,0)+COALESCE(tokens_output,0)+COALESCE(tokens_reasoning,0) ELSE 0 END), 0)
        FROM session_v2
        WHERE time_created >= ?
        """
        if sqlite3_prepare_v2(db, tokSql, -1, &tokStmt, nil) == SQLITE_OK, let tokStmt {
            sqlite3_bind_int64(tokStmt, 1, dayStartMs)
            sqlite3_bind_int64(tokStmt, 2, sevenDaysAgoMs)
            sqlite3_bind_int64(tokStmt, 3, dayStartMs)
            sqlite3_bind_int64(tokStmt, 4, sevenDaysAgoMs)
            if sqlite3_step(tokStmt) == SQLITE_ROW {
                todayTokens = sqlite3_column_int64(tokStmt, 0)
                avg7dTokens = sqlite3_column_int64(tokStmt, 1) / 7
            }
            sqlite3_finalize(tokStmt)
        }

        if cache.count > 80 {
            let keep = Set(rows.map(\.id))
            cache = cache.filter { keep.contains($0.key) }
        }

        let next = MonitorSnapshot(sessions: Array(sessions.prefix(maxVisible)), todayTokens: todayTokens, avg7dTokens: avg7dTokens)
        DispatchQueue.main.async {
            if self.snapshot != next { self.snapshot = next }
        }
    }

    private func partSummary(db: OpaquePointer, sessionId: String, updated: Int64) -> PartSummary {
        if let hit = cache[sessionId], hit.updated == updated { return hit.summary }

        var msgIds: [String] = []
        var mStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id FROM session_message WHERE session_id = ? ORDER BY seq DESC LIMIT 12", -1, &mStmt, nil) == SQLITE_OK, let mStmt {
            sqlite3_bind_text(mStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(mStmt) == SQLITE_ROW { msgIds.append(str(mStmt, 0)) }
            sqlite3_finalize(mStmt)
        }

        var waitingQuestion: String?
        var latestStep: String?
        var files: [String] = []
        var seenFiles: Set<String> = []

        if !msgIds.isEmpty {
            let marks = Array(repeating: "?", count: msgIds.count).joined(separator: ",")
            var pStmt: OpaquePointer?
            let sql = "SELECT data FROM session_part WHERE session_id = ? AND message_id IN (\(marks)) AND type = 'tool' ORDER BY time_updated DESC LIMIT 36"
            if sqlite3_prepare_v2(db, sql, -1, &pStmt, nil) == SQLITE_OK, let pStmt {
                sqlite3_bind_text(pStmt, 1, (sessionId as NSString).utf8String, -1, nil)
                for (i, mid) in msgIds.enumerated() {
                    sqlite3_bind_text(pStmt, Int32(i + 2), (mid as NSString).utf8String, -1, nil)
                }
                while sqlite3_step(pStmt) == SQLITE_ROW {
                    guard let data = str(pStmt, 0).data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    let name = obj["name"] as? String ?? ""
                    let state = obj["state"] as? [String: Any]
                    let toolStatus = state?["status"] as? String ?? ""
                    let input = state?["input"] as? [String: Any]

                    if waitingQuestion == nil && (toolStatus == "running" || toolStatus == "pending") && (name == "question" || name == "request_secret") {
                        if name == "request_secret" {
                            waitingQuestion = "Wartet auf Zugangsdaten"
                        } else if let qs = input?["questions"] as? [[String: Any]], let first = qs.first {
                            waitingQuestion = (first["question"] as? String) ?? (first["header"] as? String) ?? "Wartet auf deine Antwort"
                        } else {
                            waitingQuestion = "Wartet auf deine Antwort"
                        }
                    }

                    if latestStep == nil { latestStep = describeTool(name, input) }

                    if files.count < 3 && (name == "edit" || name == "write"),
                       let p = (input?["path"] as? String) ?? (input?["filePath"] as? String) {
                        let f = URL(fileURLWithPath: p).lastPathComponent
                        if !f.isEmpty && seenFiles.insert(f).inserted { files.append(f) }
                    }
                }
                sqlite3_finalize(pStmt)
            }
        }

        let summary = PartSummary(waitingQuestion: waitingQuestion, latestStep: latestStep, editedFiles: files)
        cache[sessionId] = (updated, summary)
        return summary
    }

    private func describeTool(_ name: String, _ input: [String: Any]?) -> String {
        let file = ((input?["path"] as? String) ?? (input?["filePath"] as? String)).map { URL(fileURLWithPath: $0).lastPathComponent }
        switch name {
        case "edit": return file.map { "Bearbeitet \($0)" } ?? "Bearbeitet Datei"
        case "write": return file.map { "Erstellt \($0)" } ?? "Schreibt Datei"
        case "read": return file.map { "Liest \($0)" } ?? "Liest Code"
        case "shell":
            let cmd = ((input?["command"] as? String)?.split(separator: "\n").first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
            return cmd.isEmpty ? "Terminal-Befehl" : "Führt aus: \(cmd.count > 44 ? String(cmd.prefix(44)) + "…" : cmd)"
        case "grep", "glob": return "Durchsucht Codebase"
        case "websearch", "webfetch": return "Recherchiert im Web"
        case "subagent": return (input?["description"] as? String).map { "Subagent: \($0)" } ?? "Startet Subagent"
        default: return name.isEmpty ? "Arbeitet…" : name
        }
    }

    private func str(_ stmt: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? ""
    }
    private func optStr(_ stmt: OpaquePointer, _ i: Int32) -> String? {
        sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : str(stmt, i)
    }
    private func optInt64(_ stmt: OpaquePointer, _ i: Int32) -> Int64? {
        sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, i)
    }
}
