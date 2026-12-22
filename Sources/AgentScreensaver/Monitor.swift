import CoreGraphics
import Foundation
import SQLite3

enum AgentStatus: Int, Comparable {
    case attention = 0   // Pending question / approval (or unseen failure) -> Coral-Ember breathing
    case unseenDone = 1  // Finished & not yet opened in T3 Code -> Steady Jade-Moss (beats working!)
    case working = 2     // Actively running in background -> Indigo/Amethyst/Teal breathing
    case failed = 3
    case done = 4

    static func < (lhs: AgentStatus, rhs: AgentStatus) -> Bool { lhs.rawValue < rhs.rawValue }
}

enum WorkPhase: Equatable {
    case thinking
    case editing
    case running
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
    var unseenDoneCount: Int { sessions.filter { $0.status == .unseenDone }.count }

    var globalStatus: AgentStatus? {
        if sessions.contains(where: { $0.status == .attention || $0.status == .failed }) { return .attention }
        if sessions.contains(where: { $0.status == .unseenDone }) { return .unseenDone }
        if sessions.contains(where: { $0.status == .working }) { return .working }
        return sessions.isEmpty ? nil : .done
    }

    var soloHeroSession: AgentSession? {
        if sessions.count == 1 { return sessions.first }
        let urgent = sessions.filter { $0.status == .attention || $0.status == .unseenDone }
        if urgent.count == 1 && activeSessions.isEmpty { return urgent.first }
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

    /// Only fetch git diff & daily token totals while the overlay is visible (zero wasted work in background).
    var isOverlayVisible = false {
        didSet {
            if isOverlayVisible { queue.async { [weak self] in self?.poll(force: true) } }
        }
    }

    private let home = FileManager.default.homeDirectoryForCurrentUser.path
    private var t3DbPath: String { "\(home)/.t3/userdata/statev2.sqlite" }
    private var ocDbPath: String { "\(home)/.local/share/opencode/opencode.db" }

    private let queue = DispatchQueue(label: "com.maxcodefaster.agentscreensaver.db", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var t3Db: OpaquePointer?
    private var ocDb: OpaquePointer?

    // Zero-I/O change detection & lightweight caches
    private var lastSignature: String = ""
    private var hasPendingGraceCompletion = false
    private var cachedAvgDay: Int64 = -1
    private var cachedAvg7dTokens: Int64 = 0
    private var partCache: [String: (updated: Int64, summary: ToolSummary)] = [:]
    private var gitCache: [String: (fetchedAt: Date, files: Int, add: Int, del: Int)] = [:]

    private static let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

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
            if let db = self?.t3Db { sqlite3_close(db); self?.t3Db = nil }
            if let db = self?.ocDb { sqlite3_close(db); self?.ocDb = nil }
        }
    }

    private func fileSig(_ path: String) -> String {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return "0:0" }
        let sz = (a[.size] as? NSNumber)?.int64Value ?? 0
        let mt = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(sz):\(Int64(mt * 1000))"
    }

    private func combinedSignature() -> String {
        "\(fileSig(t3DbPath))|\(fileSig(t3DbPath + "-wal"))|\(fileSig(ocDbPath))|\(fileSig(ocDbPath + "-wal"))"
    }

    private func openRO(_ path: String, into slot: inout OpaquePointer?) -> OpaquePointer? {
        if let existing = slot { return existing }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var handle: OpaquePointer?
        if sqlite3_open_v2("file:\(path)?mode=ro", &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI, nil) == SQLITE_OK, let handle {
            sqlite3_busy_timeout(handle, 250)
            slot = handle
            return handle
        }
        if let handle { sqlite3_close(handle) }
        return nil
    }

    private func poll(force: Bool) {
        let now = Date()
        let idleSeconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0) ?? .null)
        let lastHumanInputAt = now.addingTimeInterval(-idleSeconds)

        // Fast stat() gate: 0 bytes read & 0 SQLite queries when neither DB/WAL changed
        // (except when holding unseen-done and user just returned to keyboard/mouse so it clears immediately)
        let sig = combinedSignature()
        let userJustReturnedWithUnseen = (idleSeconds < 4.0 && snapshot.unseenDoneCount > 0)
        if !force && sig == lastSignature && !isOverlayVisible && !userJustReturnedWithUnseen && !hasPendingGraceCompletion { return }
        lastSignature = sig
        hasPendingGraceCompletion = false

        let oc = openRO(ocDbPath, into: &ocDb)
        let t3 = openRO(t3DbPath, into: &t3Db)

        let rawItems: [(session: AgentSession, project: String, title: String, isScratch: Bool)]
        if let t3 {
            rawItems = queryT3Threads(t3: t3, oc: oc, now: now, lastHumanInputAt: lastHumanInputAt)
        } else if let oc {
            rawItems = queryOpenCodeFallback(oc: oc, now: now)
        } else {
            return
        }

        let sorted = rawItems.sorted {
            $0.session.status != $1.session.status ? $0.session.status < $1.session.status : $0.session.updatedAt > $1.session.updatedAt
        }
        let top = Array(sorted.prefix(3))

        // Auto-disambiguate when 2+ visible sessions share the same project -> show session titles
        var projectCounts: [String: Int] = [:]
        for item in top where !item.isScratch { projectCounts[item.project, default: 0] += 1 }
        let sharedProject: String? = (top.count >= 2 && !top[0].isScratch && projectCounts[top[0].project] == top.count) ? top[0].project : nil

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

        // 7-day average computed ONCE per calendar day; today's tokens only while overlay is visible
        var todayTokens = snapshot.todayTokens
        if let oc {
            let dayStartMs = Int64(Calendar.current.startOfDay(for: now).timeIntervalSince1970 * 1000)
            if cachedAvgDay != dayStartMs {
                cachedAvgDay = dayStartMs
                let weekAgoMs = dayStartMs - Int64(7 * 24 * 3600 * 1000)
                cachedAvg7dTokens = querySum(oc, sql: "SELECT COALESCE(SUM(COALESCE(tokens_input,0)+COALESCE(tokens_output,0)+COALESCE(tokens_reasoning,0)),0) FROM session_v2 WHERE time_created >= ? AND time_created < ?", binds: [weekAgoMs, dayStartMs]) / 7
            }
            if isOverlayVisible {
                todayTokens = querySum(oc, sql: "SELECT COALESCE(SUM(COALESCE(tokens_input,0)+COALESCE(tokens_output,0)+COALESCE(tokens_reasoning,0)),0) FROM session_v2 WHERE time_created >= ?", binds: [dayStartMs])
            }
        }

        let next = MonitorSnapshot(sessions: limited, sharedProjectHeader: sharedProject, todayTokens: todayTokens, avg7dTokens: cachedAvg7dTokens)
        DispatchQueue.main.async {
            if self.snapshot != next { self.snapshot = next }
        }
    }

    // MARK: - Primary Source: T3 Code statev2.sqlite (~0.6ms!)

    private func queryT3Threads(t3: OpaquePointer, oc: OpaquePointer?, now: Date, lastHumanInputAt: Date) -> [(session: AgentSession, project: String, title: String, isScratch: Bool)] {
        let sql = """
        SELECT
          t.thread_id,
          COALESCE(t.title, ''),
          COALESCE(p.title, ''),
          COALESCE(p.workspace_root, ''),
          json_extract(pt.payload_json, '$.nativeThreadRef.nativeId'),
          t.updated_at,
          json_extract(t.payload_json, '$.lastVisitedAt'),
          json_extract(t.payload_json, '$.settledAt'),
          r.status,
          r.requested_at,
          r.completed_at,
          (SELECT count(*) FROM orchestration_v2_projection_runtime_requests req
           WHERE req.thread_id = t.thread_id AND req.status = 'pending'),
          (SELECT count(*) FROM orchestration_v2_projection_subagents sub
           WHERE sub.thread_id = t.thread_id
             AND (sub.completed_at IS NULL OR sub.status IN ('running', 'pending', 'starting'))),
          COALESCE(json_array_length(json_extract(pt.payload_json, '$.pendingBackgroundTasks')), 0)
        FROM orchestration_v2_projection_threads t
        LEFT JOIN projection_projects p ON p.project_id = t.project_id
        LEFT JOIN orchestration_v2_projection_provider_threads pt
          ON pt.provider_thread_id = t.active_provider_thread_id
        LEFT JOIN orchestration_v2_projection_runs r
          ON r.thread_id = t.thread_id
          AND r.ordinal = (SELECT MAX(ordinal) FROM orchestration_v2_projection_runs r2 WHERE r2.thread_id = t.thread_id)
        WHERE t.deleted_at IS NULL
          AND t.archived_at IS NULL
          AND json_extract(t.payload_json, '$.lineage.relationshipToParent') IS NULL
          AND COALESCE(json_extract(t.payload_json, '$.lineage.sideChat'), 0) = 0
        ORDER BY t.updated_at DESC
        LIMIT 25
        """

        var items: [(AgentSession, String, String, Bool)] = []
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(t3, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            let tid = str(stmt, 0)
            let title = str(stmt, 1).trimmingCharacters(in: .whitespacesAndNewlines)
            let projTitle = str(stmt, 2).trimmingCharacters(in: .whitespacesAndNewlines)
            let workspaceRoot = str(stmt, 3)
            let ocSessionId = optStr(stmt, 4)
            let updatedAt = parseISO(str(stmt, 5)) ?? now
            let lastVisitedAt = optStr(stmt, 6).flatMap(parseISO)
            let settledAt = optStr(stmt, 7).flatMap(parseISO)
            let runStatus = optStr(stmt, 8) ?? ""
            let runStartedAt = optStr(stmt, 9).flatMap(parseISO)
            let runCompletedAt = optStr(stmt, 10).flatMap(parseISO)
            let pendingReqs = Int(sqlite3_column_int(stmt, 11))
            let t3ActiveSubs = Int(sqlite3_column_int(stmt, 12))
            let pendingBgTasks = Int(sqlite3_column_int(stmt, 13))

            // Also check active OpenCode native child sessions (indexed by parent_id)
            let ocActiveSubs: Int = {
                guard let oc, let sid = ocSessionId, !sid.isEmpty else { return 0 }
                return countActiveOpenCodeSubagents(oc: oc, parentId: sid, now: now)
            }()
            let activeSubs = max(t3ActiveSubs, ocActiveSubs)
            let isRunning = (runStatus == "running") || activeSubs > 0 || pendingBgTasks > 0

            // Unseen completion: ONLY when truly finished (no running subagents/bg tasks + 4s handoff grace!)
            // 1) Never opened in T3 since completion (works across Mac & iPhone), OR
            // 2) Started on THIS Mac (keyboard active near runStartedAt), then user walked away while T3 auto-stamped the open tab
            //    (clears as soon as you move the Mac mouse OR later open it on your iPhone!)
            let isUnseenDone: Bool = {
                guard !isRunning, runStatus == "completed" || runStatus == "failed", let comp = runCompletedAt else { return false }
                let age = now.timeIntervalSince(comp)
                if age < 4.0 {
                    hasPendingGraceCompletion = true
                    return false
                }
                guard age < 24 * 3600 else { return false }
                if let settled = settledAt, settled >= comp { return false }

                let unvisitedInT3 = lastVisitedAt.map { $0.timeIntervalSince(comp) < -2.0 } ?? true
                let autoStampedAtCompletion = lastVisitedAt.map { abs($0.timeIntervalSince(comp)) <= 2.0 } ?? false
                let startedOnThisMac = runStartedAt.map { lastHumanInputAt.timeIntervalSince($0) >= -30.0 } ?? false
                let walkedAwayFromOpenMacTab = autoStampedAtCompletion && startedOnThisMac && comp.timeIntervalSince(lastHumanInputAt) > 10.0

                return unvisitedInT3 || walkedAwayFromOpenMacTab
            }()

            // Only surface threads that actually matter: pending input, unseen finished, or actively running
            guard pendingReqs > 0 || isUnseenDone || isRunning else { continue }

            // Enrich running OpenCode threads with live phase, tool step & tokens (fast indexed PK lookup)
            var ocTokens: Int64 = 0
            var toolSummary = ToolSummary(waitingQuestion: nil, latestStep: nil, phase: .thinking)
            if let oc, let sid = ocSessionId, !sid.isEmpty {
                let (toks, ocUpd) = fetchOpenCodeMeta(oc: oc, sessionId: sid)
                ocTokens = toks
                if isRunning || pendingReqs > 0 {
                    toolSummary = latestToolSummary(db: oc, sessionId: sid, updated: ocUpd)
                }
            }

            let status: AgentStatus
            let step: String
            if pendingReqs > 0 || (isRunning && toolSummary.waitingQuestion != nil) {
                status = .attention
                step = toolSummary.waitingQuestion ?? "Wartet auf deine Freigabe"
            } else if isUnseenDone && runStatus == "failed" {
                status = .failed
                step = "Mit Fehler gestoppt · neu"
            } else if isUnseenDone {
                status = .unseenDone
                step = "Fertig · wartet auf dein Review"
            } else if runStatus != "running" && activeSubs > 0 {
                status = .working
                step = "\(activeSubs) Subagent\(activeSubs > 1 ? "s" : "") arbeiten…"
            } else if runStatus != "running" && pendingBgTasks > 0 {
                status = .working
                step = "Hintergrund-Task läuft…"
            } else {
                status = .working
                let base = toolSummary.latestStep ?? "Arbeitet…"
                step = activeSubs > 0 ? "\(base) · +\(activeSubs) Subagent\(activeSubs > 1 ? "s" : "")" : base
            }

            let isScratch = workspaceRoot.isEmpty || workspaceRoot.contains("/.t3/scratch/") || projTitle.caseInsensitiveCompare("No project") == .orderedSame
            let project = isScratch ? "Scratch" : (projTitle.isEmpty ? URL(fileURLWithPath: workspaceRoot).lastPathComponent : projTitle)
            let primary = isScratch ? (title.isEmpty ? "Scratch" : title) : project

            items.append((
                AgentSession(
                    id: tid, directory: workspaceRoot, primaryName: primary,
                    status: status, phase: toolSummary.phase, currentStep: step,
                    totalFilesChanged: 0, totalAdded: 0, totalDeleted: 0,
                    startedBusyAt: runStartedAt,
                    finishedAt: runCompletedAt ?? updatedAt,
                    updatedAt: updatedAt,
                    tokens: ocTokens
                ),
                project, title, isScratch
            ))
        }
        return items
    }

    // MARK: - Fallback for standalone OpenCode users without T3 Code

    private func queryOpenCodeFallback(oc: OpaquePointer, now: Date) -> [(session: AgentSession, project: String, title: String, isScratch: Bool)] {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let cutoffMs = nowMs - Int64(30 * 60 * 1000)
        let sql = """
        SELECT id, COALESCE(title,''), COALESCE(directory,''),
               COALESCE(tokens_input,0)+COALESCE(tokens_output,0)+COALESCE(tokens_reasoning,0),
               time_updated, time_busy, time_idle, idle_outcome
        FROM session_v2
        WHERE time_archived IS NULL AND parent_id IS NULL
          AND (time_updated >= ? OR (time_busy IS NOT NULL AND (time_idle IS NULL OR time_busy > time_idle)))
        ORDER BY time_updated DESC LIMIT 20
        """
        var items: [(AgentSession, String, String, Bool)] = []
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(oc, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, cutoffMs)

        while sqlite3_step(stmt) == SQLITE_ROW {
            let sid = str(stmt, 0), title = str(stmt, 1).trimmingCharacters(in: .whitespacesAndNewlines), dir = str(stmt, 2)
            let tokens = sqlite3_column_int64(stmt, 3), upd = sqlite3_column_int64(stmt, 4)
            let busy = optInt64(stmt, 5), idle = optInt64(stmt, 6), outcome = optStr(stmt, 7)
            let isBusy = busy.map { b in (nowMs - upd < 6 * 3600 * 1000) && (idle.map { b > $0 } ?? true) } ?? false
            let finishMs = idle ?? upd
            if !isBusy && finishMs < cutoffMs { continue }

            let summary = isBusy ? latestToolSummary(db: oc, sessionId: sid, updated: upd) : ToolSummary(waitingQuestion: nil, latestStep: nil, phase: .thinking)
            let status: AgentStatus = (isBusy && summary.waitingQuestion != nil) ? .attention : (isBusy ? .working : (outcome == "failed" ? .failed : .done))
            let step = (status == .attention ? (summary.waitingQuestion ?? "Wartet") : (isBusy ? (summary.latestStep ?? "Arbeitet…") : (outcome == "failed" ? "Mit Fehler gestoppt" : "Fertig")))
            let isScratch = dir.isEmpty || dir.contains("/.t3/scratch/")
            let project = isScratch ? "Scratch" : URL(fileURLWithPath: dir).lastPathComponent
            let primary = isScratch ? (title.isEmpty ? "Scratch" : title) : project

            items.append((
                AgentSession(
                    id: sid, directory: dir, primaryName: primary,
                    status: status, phase: summary.phase, currentStep: step,
                    totalFilesChanged: 0, totalAdded: 0, totalDeleted: 0,
                    startedBusyAt: busy.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                    finishedAt: Date(timeIntervalSince1970: Double(finishMs) / 1000),
                    updatedAt: Date(timeIntervalSince1970: Double(upd) / 1000),
                    tokens: tokens
                ),
                project, title, isScratch
            ))
        }
        return items
    }

    // MARK: - Fast Helpers

    private func countActiveOpenCodeSubagents(oc: OpaquePointer, parentId: String, now: Date) -> Int {
        let staleMs = Int64((now.timeIntervalSince1970 - 6 * 3600) * 1000)
        var stmt: OpaquePointer?
        var count = 0
        let sql = """
        SELECT count(*) FROM session_v2
        WHERE parent_id = ? AND time_archived IS NULL
          AND time_busy IS NOT NULL AND (time_idle IS NULL OR time_busy > time_idle)
          AND time_updated >= ?
        """
        if sqlite3_prepare_v2(oc, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_text(stmt, 1, (parentId as NSString).utf8String, -1, nil)
            sqlite3_bind_int64(stmt, 2, staleMs)
            if sqlite3_step(stmt) == SQLITE_ROW { count = Int(sqlite3_column_int(stmt, 0)) }
            sqlite3_finalize(stmt)
        }
        return count
    }

    private func fetchOpenCodeMeta(oc: OpaquePointer, sessionId: String) -> (tokens: Int64, updated: Int64) {
        var stmt: OpaquePointer?
        var out: (Int64, Int64) = (0, 0)
        if sqlite3_prepare_v2(oc, "SELECT COALESCE(tokens_input,0)+COALESCE(tokens_output,0)+COALESCE(tokens_reasoning,0), COALESCE(time_updated,0) FROM session_v2 WHERE id = ?", -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
            if sqlite3_step(stmt) == SQLITE_ROW {
                out = (sqlite3_column_int64(stmt, 0), sqlite3_column_int64(stmt, 1))
            }
            sqlite3_finalize(stmt)
        }
        return out
    }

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

        if partCache.count > 40 { partCache.removeAll() }
        partCache[sessionId] = (updated, result)
        return result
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

    private func parseISO(_ s: String) -> Date? {
        Self.isoWithFrac.date(from: s) ?? Self.isoPlain.date(from: s)
    }

    private func str(_ stmt: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
    private func optStr(_ stmt: OpaquePointer, _ i: Int32) -> String? { sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : str(stmt, i) }
    private func optInt64(_ stmt: OpaquePointer, _ i: Int32) -> Int64? { sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, i) }
}
