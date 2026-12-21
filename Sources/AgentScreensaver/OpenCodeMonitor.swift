import Foundation
import SQLite3

final class OpenCodeMonitor: ObservableObject {
    @Published private(set) var snapshot: MonitorSnapshot = .empty

    /// Keep finished sessions visible for 30 minutes.
    private let finishedRetentionSeconds: TimeInterval = 30 * 60
    private let maxDisplayedSessions = 5

    private let dbPath: String
    private let queue = DispatchQueue(label: "com.agentscreensaver.monitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var db: OpaquePointer?

    private struct CachedPartSummary {
        let timeUpdated: Int64
        let isWaitingQuestion: Bool
        let questionText: String?
        let latestStep: String?
        let editedFiles: [String]
        let recentToolCount: Int
    }

    private var partCache: [String: CachedPartSummary] = [:]

    init(dbPath: String? = nil) {
        if let dbPath {
            self.dbPath = dbPath
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            self.dbPath = "\(home)/.local/share/opencode/opencode.db"
        }
    }

    deinit {
        stop()
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.openIfNeeded()
            self.poll()

            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 1.5, repeating: 1.5, leeway: .milliseconds(250))
            t.setEventHandler { [weak self] in
                self?.poll()
            }
            self.timer = t
            t.resume()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.timer?.cancel()
            self?.timer = nil
            if let db = self?.db {
                sqlite3_close(db)
                self?.db = nil
            }
        }
    }

    private func openIfNeeded() {
        guard db == nil else { return }
        guard FileManager.default.fileExists(atPath: dbPath) else { return }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI
        let uri = "file:\(dbPath)?mode=ro"
        if sqlite3_open_v2(uri, &handle, flags, nil) == SQLITE_OK, let handle {
            sqlite3_busy_timeout(handle, 250)
            self.db = handle
        } else if let handle {
            sqlite3_close(handle)
        }
    }

    private func poll() {
        openIfNeeded()
        guard let db else {
            DispatchQueue.main.async {
                self.snapshot = .empty
            }
            return
        }

        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let cutoffMs = nowMs - Int64(finishedRetentionSeconds * 1000)

        // 1. Fetch recently updated sessions (small bounded query)
        struct RawSession {
            let id: String
            let title: String
            let directory: String
            let parentId: String?
            let tokens: Int64
            let timeUpdated: Int64
            let timeBusy: Int64?
            let timeIdle: Int64?
            let idleOutcome: String?
            let doorbell: Bool
        }

        var rawSessions: [RawSession] = []
        let sql = """
        SELECT id, COALESCE(title, ''), COALESCE(directory, ''), parent_id,
               COALESCE(tokens_input, 0) + COALESCE(tokens_output, 0) + COALESCE(tokens_reasoning, 0),
               time_updated, time_busy, time_idle, idle_outcome, COALESCE(doorbell, 0)
        FROM session_v2
        WHERE time_archived IS NULL
          AND (
            time_updated >= ?
            OR (time_busy IS NOT NULL AND (time_idle IS NULL OR time_busy > time_idle))
            OR doorbell = 1
          )
        ORDER BY time_updated DESC
        LIMIT 60
        """

        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_int64(stmt, 1, cutoffMs)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = columnText(stmt, 0)
                let title = columnText(stmt, 1)
                let directory = columnText(stmt, 2)
                let parentId = columnOptionalText(stmt, 3)
                let tokens = sqlite3_column_int64(stmt, 4)
                let timeUpdated = sqlite3_column_int64(stmt, 5)
                let timeBusy = columnOptionalInt64(stmt, 6)
                let timeIdle = columnOptionalInt64(stmt, 7)
                let idleOutcome = columnOptionalText(stmt, 8)
                let doorbell = sqlite3_column_int(stmt, 9) != 0

                rawSessions.append(RawSession(
                    id: id,
                    title: title,
                    directory: directory,
                    parentId: parentId,
                    tokens: tokens,
                    timeUpdated: timeUpdated,
                    timeBusy: timeBusy,
                    timeIdle: timeIdle,
                    idleOutcome: idleOutcome,
                    doorbell: doorbell
                ))
            }
            sqlite3_finalize(stmt)
        }

        // Count active subagents per parent session
        var activeSubagentsByParent: [String: Int] = [:]
        for s in rawSessions {
            guard let pid = s.parentId, !pid.isEmpty else { continue }
            if isSessionBusy(timeBusy: s.timeBusy, timeIdle: s.timeIdle, timeUpdated: s.timeUpdated, nowMs: nowMs) {
                activeSubagentsByParent[pid, default: 0] += 1
            }
        }

        // 2. Build top-level agent sessions
        var built: [AgentSession] = []
        var activeCount = 0
        var attentionCount = 0

        for s in rawSessions {
            if let pid = s.parentId, !pid.isEmpty { continue }

            let subCount = activeSubagentsByParent[s.id, default: 0]
            let directlyBusy = isSessionBusy(timeBusy: s.timeBusy, timeIdle: s.timeIdle, timeUpdated: s.timeUpdated, nowMs: nowMs)
            let isBusy = directlyBusy || subCount > 0

            // Skip finished sessions older than retention window
            if !isBusy && !s.doorbell {
                let finishMs = s.timeIdle ?? s.timeUpdated
                if finishMs < cutoffMs { continue }
            }

            let summary = fetchPartSummary(db: db, sessionId: s.id, timeUpdated: s.timeUpdated)

            let status: AgentStatus
            if s.doorbell || summary.isWaitingQuestion {
                status = .attention
                attentionCount += 1
            } else if isBusy {
                status = .working
                activeCount += 1
            } else if s.idleOutcome == "failed" {
                status = .failed
            } else {
                status = .done
            }

            let step: String
            switch status {
            case .attention:
                if let q = summary.questionText, !q.isEmpty {
                    step = q
                } else {
                    step = "Wartet auf deine Antwort"
                }
            case .working:
                if let latest = summary.latestStep, !latest.isEmpty {
                    step = subCount > 0 ? "\(latest) · +\(subCount) Subagent\(subCount > 1 ? "s" : "")" : latest
                } else if subCount > 0 {
                    step = "Koordiniert \(subCount) Subagent\(subCount > 1 ? "s" : "")…"
                } else {
                    step = "Denkt nach…"
                }
            case .failed:
                step = "Mit Fehler gestoppt"
            case .done:
                if s.idleOutcome == "interrupted" {
                    step = "Pausiert"
                } else {
                    step = "Fertig"
                }
            }

            let (projectName, isScratch) = extractProjectName(from: s.directory)

            let startedDate = s.timeBusy.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
            let finishedDate = (s.timeIdle ?? s.timeUpdated)
            let endDate = Date(timeIntervalSince1970: Double(finishedDate) / 1000.0)
            let updatedDate = Date(timeIntervalSince1970: Double(s.timeUpdated) / 1000.0)

            built.append(AgentSession(
                id: s.id,
                projectName: projectName,
                title: s.title,
                isScratch: isScratch,
                status: status,
                currentStep: step,
                editedFiles: summary.editedFiles,
                startedBusyAt: startedDate,
                finishedAt: endDate,
                updatedAt: updatedDate,
                tokens: s.tokens,
                toolCalls: summary.recentToolCount,
                activeSubagents: subCount
            ))
        }

        // Sort: attention first, then working, then failed/done by recency
        built.sort { a, b in
            if a.status != b.status {
                return a.status < b.status
            }
            return a.updatedAt > b.updatedAt
        }

        let limited = Array(built.prefix(maxDisplayedSessions))

        // 3. Today's token total (fast indexed/small table scan ~1ms)
        let startOfDay = Calendar.current.startOfDay(for: now)
        let startOfDayMs = Int64(startOfDay.timeIntervalSince1970 * 1000)
        var todayTokens: Int64 = 0
        let tokSql = """
        SELECT COALESCE(SUM(COALESCE(tokens_input,0) + COALESCE(tokens_output,0) + COALESCE(tokens_reasoning,0)), 0)
        FROM session_v2
        WHERE time_updated >= ?
        """
        var tokStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, tokSql, -1, &tokStmt, nil) == SQLITE_OK, let tokStmt {
            sqlite3_bind_int64(tokStmt, 1, startOfDayMs)
            if sqlite3_step(tokStmt) == SQLITE_ROW {
                todayTokens = sqlite3_column_int64(tokStmt, 0)
            }
            sqlite3_finalize(tokStmt)
        }

        // Prune stale cache entries
        let activeIds = Set(rawSessions.map(\.id))
        if partCache.count > 80 {
            partCache = partCache.filter { activeIds.contains($0.key) }
        }

        let nextSnapshot = MonitorSnapshot(
            sessions: limited,
            todayTokens: todayTokens,
            activeCount: activeCount,
            attentionCount: attentionCount,
            dbAvailable: true
        )

        DispatchQueue.main.async {
            if self.snapshot != nextSnapshot {
                self.snapshot = nextSnapshot
            }
        }
    }

    private func isSessionBusy(timeBusy: Int64?, timeIdle: Int64?, timeUpdated: Int64, nowMs: Int64) -> Bool {
        guard let busy = timeBusy else { return false }
        // Guard against orphaned busy timestamps from crashed processes (> 6 hours stale without any update)
        if nowMs - timeUpdated > 6 * 3600 * 1000 {
            return false
        }
        guard let idle = timeIdle else { return true }
        return busy > idle
    }

    /// Fast index-only lookup via session_message (session_id, seq) -> session_part (session_id, message_id, ordinal)
    private func fetchPartSummary(db: OpaquePointer, sessionId: String, timeUpdated: Int64) -> CachedPartSummary {
        if let cached = partCache[sessionId], cached.timeUpdated == timeUpdated {
            return cached
        }

        var messageIds: [String] = []
        let msgSql = """
        SELECT id FROM session_message
        WHERE session_id = ?
        ORDER BY seq DESC
        LIMIT 14
        """
        var msgStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, msgSql, -1, &msgStmt, nil) == SQLITE_OK, let msgStmt {
            sqlite3_bind_text(msgStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(msgStmt) == SQLITE_ROW {
                messageIds.append(columnText(msgStmt, 0))
            }
            sqlite3_finalize(msgStmt)
        }

        var isWaitingQuestion = false
        var questionText: String?
        var latestStep: String?
        var editedFiles: [String] = []
        var seenFiles: Set<String> = []
        var toolCount = 0

        if !messageIds.isEmpty {
            let placeholders = Array(repeating: "?", count: messageIds.count).joined(separator: ",")
            let partSql = """
            SELECT data FROM session_part
            WHERE session_id = ? AND message_id IN (\(placeholders)) AND type = 'tool'
            ORDER BY time_updated DESC
            LIMIT 40
            """
            var partStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, partSql, -1, &partStmt, nil) == SQLITE_OK, let partStmt {
                sqlite3_bind_text(partStmt, 1, (sessionId as NSString).utf8String, -1, nil)
                for (idx, mid) in messageIds.enumerated() {
                    sqlite3_bind_text(partStmt, Int32(idx + 2), (mid as NSString).utf8String, -1, nil)
                }

                while sqlite3_step(partStmt) == SQLITE_ROW {
                    toolCount += 1
                    let raw = columnText(partStmt, 0)
                    guard let jsonData = raw.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                        continue
                    }

                    let name = (obj["name"] as? String) ?? ""
                    let state = obj["state"] as? [String: Any]
                    let toolStatus = (state?["status"] as? String) ?? ""
                    let input = state?["input"] as? [String: Any]

                    // Check if agent is waiting on user question/secret
                    if (toolStatus == "running" || toolStatus == "pending") &&
                        (name == "question" || name == "request_secret") {
                        isWaitingQuestion = true
                        if questionText == nil {
                            questionText = extractQuestion(from: input, toolName: name)
                        }
                    }

                    // Capture the most recent human-friendly step
                    if latestStep == nil {
                        latestStep = describeTool(name: name, input: input)
                    }

                    // Collect up to 3 most recently edited/written files
                    if editedFiles.count < 3 && (name == "edit" || name == "write") {
                        let path = (input?["path"] as? String) ?? (input?["filePath"] as? String)
                        if let path, !path.isEmpty {
                            let fileName = URL(fileURLWithPath: path).lastPathComponent
                            if !fileName.isEmpty && !seenFiles.contains(fileName) {
                                seenFiles.insert(fileName)
                                editedFiles.append(fileName)
                            }
                        }
                    }
                }
                sqlite3_finalize(partStmt)
            }
        }

        let summary = CachedPartSummary(
            timeUpdated: timeUpdated,
            isWaitingQuestion: isWaitingQuestion,
            questionText: questionText,
            latestStep: latestStep,
            editedFiles: editedFiles,
            recentToolCount: toolCount
        )
        partCache[sessionId] = summary
        return summary
    }

    private func extractQuestion(from input: [String: Any]?, toolName: String) -> String? {
        if toolName == "request_secret" {
            return "Wartet auf Zugangsdaten / Secret"
        }
        if let questions = input?["questions"] as? [[String: Any]], let first = questions.first {
            if let q = first["question"] as? String, !q.isEmpty {
                return q
            }
            if let h = first["header"] as? String, !h.isEmpty {
                return h
            }
        }
        return nil
    }

    private func describeTool(name: String, input: [String: Any]?) -> String {
        switch name {
        case "edit":
            if let p = (input?["path"] as? String) ?? (input?["filePath"] as? String) {
                return "Bearbeitet \(URL(fileURLWithPath: p).lastPathComponent)"
            }
            return "Bearbeitet Datei"
        case "write":
            if let p = (input?["path"] as? String) ?? (input?["filePath"] as? String) {
                return "Erstellt \(URL(fileURLWithPath: p).lastPathComponent)"
            }
            return "Schreibt Datei"
        case "read":
            if let p = (input?["path"] as? String) ?? (input?["filePath"] as? String) {
                return "Liest \(URL(fileURLWithPath: p).lastPathComponent)"
            }
            return "Liest Code"
        case "shell":
            if let cmd = input?["command"] as? String {
                let firstLine = cmd.split(separator: "\n").first.map(String.init) ?? cmd
                let clean = firstLine.trimmingCharacters(in: .whitespaces)
                let short = clean.count > 44 ? String(clean.prefix(44)) + "…" : clean
                return "Führt aus: \(short)"
            }
            return "Führt Terminal-Befehl aus"
        case "grep", "glob":
            return "Durchsucht Codebase"
        case "websearch", "webfetch":
            return "Recherchiert im Web"
        case "subagent":
            if let desc = input?["description"] as? String, !desc.isEmpty {
                return "Subagent: \(desc)"
            }
            return "Startet Subagent"
        case "execute":
            return "Führt Skript aus"
        default:
            return name.isEmpty ? "Arbeitet…" : "Tool: \(name)"
        }
    }

    private func extractProjectName(from directory: String) -> (String, Bool) {
        if directory.isEmpty { return ("OpenCode", true) }
        if directory.contains("/.t3/scratch/") {
            return ("Scratch", true)
        }
        let name = URL(fileURLWithPath: directory).lastPathComponent
        if name.isEmpty || name == "/" {
            return ("OpenCode", true)
        }
        return (name, false)
    }

    private func columnText(_ stmt: OpaquePointer, _ idx: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: cStr)
    }

    private func columnOptionalText(_ stmt: OpaquePointer, _ idx: Int32) -> String? {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, idx) else { return nil }
        return String(cString: cStr)
    }

    private func columnOptionalInt64(_ stmt: OpaquePointer, _ idx: Int32) -> Int64? {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(stmt, idx)
    }
}
