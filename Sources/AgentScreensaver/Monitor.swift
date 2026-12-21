import Foundation
import SQLite3

enum AgentStatus: Int, Comparable {
    case attention = 0
    case working = 1
    case failed = 2
    case done = 3

    static func < (lhs: AgentStatus, rhs: AgentStatus) -> Bool { lhs.rawValue < rhs.rawValue }
}

enum WorkPhase: Equatable {
    case thinking // read, grep, glob, web, reasoning
    case editing  // edit, write
    case running  // shell, execute
}

struct AgentSession: Identifiable, Equatable {
    let id: String
    let directory: String
    let primaryName: String
    let status: AgentStatus
    let phase: WorkPhase
    let currentStep: String
    let totalFilesChanged: Int
    let totalAdded: Int
    let totalDeleted: Int
    let startedBusyAt: Date?
    let finishedAt: Date
    let updatedAt: Date
    let tokens: Int64

    var isActive: Bool { status == .attention || status == .working }
}

struct MonitorSnapshot: Equatable {
    let sessions: [AgentSession]
    let sharedProjectHeader: String?
    let todayTokens: Int64
    let avg7dTokens: Int64

    static let empty = MonitorSnapshot(sessions: [], sharedProjectHeader: nil, todayTokens: 0, avg7dTokens: 0)

    var activeSessions: [AgentSession] { sessions.filter(\.isActive) }

    var globalStatus: AgentStatus? {
        if sessions.contains(where: { $0.status == .attention }) { return .attention }
        if sessions.contains(where: { $0.status == .working }) { return .working }
        if sessions.contains(where: { $0.status == .failed }) { return .failed }
        return sessions.isEmpty ? nil : .done
    }

    var soloHeroSession: AgentSession? {
        let active = activeSessions
        if active.count == 1 { return active.first }
        if active.isEmpty && sessions.count == 1 { return sessions.first }
        return nil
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

    /// Only fetch git diff stats while the screensaver overlay is actually visible (0 subprocesses in background).
    var isOverlayVisible = false {
        didSet {
            if isOverlayVisible { queue.async { [weak self] in self?.poll(force: true) } }
        }
    }

    private let retentionSeconds: TimeInterval = 30 * 60
    private let dbPath = "\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/share/opencode/opencode.db"
    private let queue = DispatchQueue(label: "com.maxcodefaster.agentscreensaver.db", qos: .utility)

    private var timer: DispatchSourceTimer?
    private var db: OpaquePointer?

    // Zero-I/O change detection & caches
    private var lastDbSignature: String = ""
    private var cachedAvgDay: Int64 = -1
    private var cachedAvg7dTokens: Int64 = 0
    private var partCache: [String: (updated: Int64, summary: ToolSummary)] = [:]
    private var gitCache: [String: (fetchedAt: Date, files: Int, add: Int, del: Int)] = [:]

    private struct ToolSummary {
        let waitingQuestion: String?
        let latestStep: String?
        let phase: WorkPhase
    }

    deinit { stop() }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.poll(force: true)
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 1.5, repeating: 1.5, leeway: .milliseconds(250))
            t.setEventHandler { [weak self] in self?.poll(force: false) }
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

    private func dbFileSignature() -> String {
        let fm = FileManager.default
        func sig(_ path: String) -> String {
            guard let a = try? fm.attributesOfItem(atPath: path) else { return "0:0" }
            let sz = (a[.size] as? NSNumber)?.int64Value ?? 0
            let mt = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(sz):\(Int64(mt * 1000))"
        }
        return "\(sig(dbPath))|\(sig(dbPath + "-wal"))"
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

    private func poll(force: Bool) {
        // Fast stat() gate: skip 100% of SQLite I/O when neither db nor WAL changed
        let sig = dbFileSignature()
        if !force && sig == lastDbSignature && !isOverlayVisible { return }
        lastDbSignature = sig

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
        ORDER BY time_updated DESC LIMIT 40
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_int64(stmt, 1, cutoffMs)
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(Row(
                    id: str(stmt, 0), title: str(stmt, 1), dir: str(stmt, 2),
                    parentId: optStr(stmt, 3), outcome: optStr(stmt, 8),
                    tokens: sqlite3_column_int64(stmt, 4), updated: sqlite3_column_int64(stmt, 5),
                    busy: optInt64(stmt, 6), idle: optInt64(stmt, 7)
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

        var sessions: [(session: AgentSession, project: String, title: String, isScratch: Bool)] = []
        for r in rows where r.parentId == nil {
            let subs = activeChildren[r.id, default: 0]
            let busy = isBusy(r) || subs > 0
            let finishMs = r.idle ?? r.updated
            if !busy && finishMs < cutoffMs { continue }

            // Only query latest tool part for busy sessions (finished sessions don't need part I/O at all!)
            let summary = busy ? latestToolSummary(db: db, sessionId: r.id, updated: r.updated) : ToolSummary(waitingQuestion: nil, latestStep: nil, phase: .thinking)

            let status: AgentStatus
            let step: String
            if busy, let q = summary.waitingQuestion {
                status = .attention
                step = q
            } else if busy {
                status = .working
                let base = summary.latestStep ?? "Denkt nach…"
                step = subs > 0 ? "\(base) · +\(subs) Subagents" : base
            } else if r.outcome == "failed" {
                status = .failed
                step = "Mit Fehler gestoppt"
            } else {
                status = .done
                step = r.outcome == "interrupted" ? "Pausiert" : "Fertig"
            }

            let isScratch = r.dir.isEmpty || r.dir.contains("/.t3/scratch/")
            let folder = URL(fileURLWithPath: r.dir).lastPathComponent
            let project = isScratch ? "Scratch" : (folder.isEmpty ? "OpenCode" : folder)
            let cleanTitle = r.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let primary = isScratch ? (cleanTitle.isEmpty ? "Scratch" : cleanTitle) : project

            sessions.append((
                AgentSession(
                    id: r.id, directory: r.dir, primaryName: primary,
                    status: status, phase: summary.phase, currentStep: step,
                    totalFilesChanged: 0, totalAdded: 0, totalDeleted: 0,
                    startedBusyAt: r.busy.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                    finishedAt: Date(timeIntervalSince1970: Double(finishMs) / 1000),
                    updatedAt: Date(timeIntervalSince1970: Double(r.updated) / 1000),
                    tokens: r.tokens
                ),
                project, cleanTitle, isScratch
            ))
        }

        sessions.sort { $0.session.status != $1.session.status ? $0.session.status < $1.session.status : $0.session.updatedAt > $1.session.updatedAt }
        let top = Array(sessions.prefix(3))

        // Auto-disambiguate when 2+ visible sessions share the same project -> show session titles instead
        var projectCounts: [String: Int] = [:]
        for item in top where !item.isScratch { projectCounts[item.project, default: 0] += 1 }
        let allSameProject: String? = (top.count >= 2 && !top[0].isScratch && projectCounts[top[0].project] == top.count) ? top[0].project : nil

        var limited: [AgentSession] = top.map { item in
            let s = item.session
            guard !item.isScratch, (projectCounts[item.project] ?? 0) >= 2, !item.title.isEmpty else { return s }
            return AgentSession(
                id: s.id, directory: s.directory, primaryName: item.title,
                status: s.status, phase: s.phase, currentStep: s.currentStep,
                totalFilesChanged: s.totalFilesChanged, totalAdded: s.totalAdded, totalDeleted: s.totalDeleted,
                startedBusyAt: s.startedBusyAt, finishedAt: s.finishedAt,
                updatedAt: s.updatedAt, tokens: s.tokens
            )
        }

        // Only run lightweight `git diff --shortstat` while overlay is actually on screen
        if isOverlayVisible {
            for i in limited.indices.prefix(2) {
                if let g = gitShortstat(for: limited[i].directory, now: now), g.files > 0 {
                    let s = limited[i]
                    limited[i] = AgentSession(
                        id: s.id, directory: s.directory, primaryName: s.primaryName,
                        status: s.status, phase: s.phase, currentStep: s.currentStep,
                        totalFilesChanged: g.files, totalAdded: g.add, totalDeleted: g.del,
                        startedBusyAt: s.startedBusyAt, finishedAt: s.finishedAt,
                        updatedAt: s.updatedAt, tokens: s.tokens
                    )
                }
            }
        }

        // Compute 7-day average only ONCE per calendar day (previous 7 days never change!)
        let dayStartMs = Int64(Calendar.current.startOfDay(for: now).timeIntervalSince1970 * 1000)
        if cachedAvgDay != dayStartMs {
            cachedAvgDay = dayStartMs
            let weekAgoMs = dayStartMs - Int64(7 * 24 * 3600 * 1000)
            cachedAvg7dTokens = querySum(db, sql: "SELECT COALESCE(SUM(COALESCE(tokens_input,0)+COALESCE(tokens_output,0)+COALESCE(tokens_reasoning,0)),0) FROM session_v2 WHERE time_created >= ? AND time_created < ?", binds: [weekAgoMs, dayStartMs]) / 7
        }
        let todayTokens = isOverlayVisible
            ? querySum(db, sql: "SELECT COALESCE(SUM(COALESCE(tokens_input,0)+COALESCE(tokens_output,0)+COALESCE(tokens_reasoning,0)),0) FROM session_v2 WHERE time_created >= ?", binds: [dayStartMs])
            : snapshot.todayTokens

        if partCache.count > 40 {
            let keep = Set(rows.map(\.id))
            partCache = partCache.filter { keep.contains($0.key) }
        }

        let next = MonitorSnapshot(sessions: limited, sharedProjectHeader: allSameProject, todayTokens: todayTokens, avg7dTokens: cachedAvg7dTokens)
        DispatchQueue.main.async {
            if self.snapshot != next { self.snapshot = next }
        }
    }

    private func querySum(_ db: OpaquePointer, sql: String, binds: [Int64]) -> Int64 {
        var stmt: OpaquePointer?
        var val: Int64 = 0
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            for (i, b) in binds.enumerated() { sqlite3_bind_int64(stmt, Int32(i + 1), b) }
            if sqlite3_step(stmt) == SQLITE_ROW { val = sqlite3_column_int64(stmt, 0) }
            sqlite3_finalize(stmt)
        }
        return val
    }

    /// Reads ONLY the single latest tool call from the most recent messages (~95% less JSON transferred).
    private func latestToolSummary(db: OpaquePointer, sessionId: String, updated: Int64) -> ToolSummary {
        if let hit = partCache[sessionId], hit.updated == updated { return hit.summary }

        var result = ToolSummary(waitingQuestion: nil, latestStep: nil, phase: .thinking)
        let sql = """
        SELECT p.data FROM session_part p
        JOIN (SELECT id FROM session_message WHERE session_id = ? ORDER BY seq DESC LIMIT 4) m
          ON p.message_id = m.id
        WHERE p.session_id = ? AND p.type = 'tool'
        ORDER BY p.time_updated DESC LIMIT 1
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (sessionId as NSString).utf8String, -1, nil)
            if sqlite3_step(stmt) == SQLITE_ROW,
               let data = str(stmt, 0).data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let name = obj["name"] as? String ?? ""
                let state = obj["state"] as? [String: Any]
                let toolStatus = state?["status"] as? String ?? ""
                let input = state?["input"] as? [String: Any]

                var q: String?
                if (toolStatus == "running" || toolStatus == "pending") && (name == "question" || name == "request_secret") {
                    if name == "request_secret" {
                        q = "Wartet auf Zugangsdaten"
                    } else if let first = (input?["questions"] as? [[String: Any]])?.first {
                        q = (first["question"] as? String) ?? (first["header"] as? String) ?? "Wartet auf deine Antwort"
                    } else {
                        q = "Wartet auf deine Antwort"
                    }
                }
                let phase: WorkPhase = switch name {
                case "edit", "write": .editing
                case "shell", "execute": .running
                default: .thinking
                }
                result = ToolSummary(waitingQuestion: q, latestStep: describeTool(name, input), phase: phase)
            }
            sqlite3_finalize(stmt)
        }

        partCache[sessionId] = (updated, result)
        return result
    }

    /// Tiny ~40-byte `git diff --shortstat HEAD` (cached 6s, only called when overlay is visible).
    private func gitShortstat(for dir: String, now: Date) -> (files: Int, add: Int, del: Int)? {
        guard !dir.isEmpty, FileManager.default.fileExists(atPath: dir) else { return nil }
        if let hit = gitCache[dir], now.timeIntervalSince(hit.fetchedAt) < 6 { return (hit.files, hit.add, hit.del) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["-C", dir, "diff", "--shortstat", "HEAD"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) else { return nil }

        func extract(_ keyword: String) -> Int {
            guard let r = out.range(of: "\\d+(?= \(keyword))", options: .regularExpression) else { return 0 }
            return Int(out[r]) ?? 0
        }
        let res = (files: extract("file"), add: extract("insertion"), del: extract("deletion"))
        gitCache[dir] = (now, res.files, res.add, res.del)
        return res
    }

    private func describeTool(_ name: String, _ input: [String: Any]?) -> String {
        let file = ((input?["path"] as? String) ?? (input?["filePath"] as? String)).map { URL(fileURLWithPath: $0).lastPathComponent }
        switch name {
        case "edit": return file.map { "Bearbeitet \($0)" } ?? "Bearbeitet Datei"
        case "write": return file.map { "Erstellt \($0)" } ?? "Schreibt Datei"
        case "read": return file.map { "Liest \($0)" } ?? "Liest Code"
        case "shell":
            let cmd = ((input?["command"] as? String)?.split(separator: "\n").first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
            return cmd.isEmpty ? "Terminal-Befehl" : "Führt aus: \(cmd.count > 38 ? String(cmd.prefix(38)) + "…" : cmd)"
        case "grep", "glob": return file.map { "Durchsucht \($0)" } ?? "Durchsucht Codebase"
        case "websearch", "webfetch": return "Recherchiert im Web"
        case "subagent": return (input?["description"] as? String).map { "Subagent: \($0)" } ?? "Startet Subagent"
        default: return name.isEmpty ? "Arbeitet…" : name
        }
    }

    private func str(_ stmt: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
    private func optStr(_ stmt: OpaquePointer, _ i: Int32) -> String? { sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : str(stmt, i) }
    private func optInt64(_ stmt: OpaquePointer, _ i: Int32) -> Int64? { sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, i) }
}
