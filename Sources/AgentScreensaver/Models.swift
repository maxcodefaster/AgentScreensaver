import Foundation

enum AgentStatus: Int, Comparable {
    case attention = 0
    case working = 1
    case failed = 2
    case done = 3

    static func < (lhs: AgentStatus, rhs: AgentStatus) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct AgentSession: Identifiable, Equatable {
    let id: String
    let projectName: String
    let title: String
    let isScratch: Bool
    let status: AgentStatus
    let currentStep: String
    let editedFiles: [String]
    let startedBusyAt: Date?
    let finishedAt: Date?
    let updatedAt: Date
    let tokens: Int64
    let toolCalls: Int
    let activeSubagents: Int

    var displayPrimaryName: String {
        if isScratch {
            return title.isEmpty ? "Scratch" : title
        }
        return projectName
    }

    var displaySecondaryTitle: String? {
        if isScratch { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.caseInsensitiveCompare(projectName) == .orderedSame {
            return nil
        }
        return trimmed
    }
}

struct MonitorSnapshot: Equatable {
    let sessions: [AgentSession]
    let todayTokens: Int64
    let activeCount: Int
    let attentionCount: Int
    let dbAvailable: Bool

    static let empty = MonitorSnapshot(
        sessions: [],
        todayTokens: 0,
        activeCount: 0,
        attentionCount: 0,
        dbAvailable: false
    )

    var globalStatus: AgentStatus? {
        if attentionCount > 0 { return .attention }
        if activeCount > 0 { return .working }
        if sessions.contains(where: { $0.status == .failed }) { return .failed }
        if !sessions.isEmpty { return .done }
        return nil
    }
}

enum Formatters {
    static func tokens(_ count: Int64) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            return String(format: "%.1fk", Double(count) / 1_000.0)
        } else {
            return "\(count)"
        }
    }

    static func elapsed(since start: Date, now: Date) -> String {
        let secs = max(0, Int(now.timeIntervalSince(start)))
        let h = secs / 3600
        let m = (secs % 3600) / 60
        let s = secs % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    static func relativeFinished(since end: Date, now: Date) -> String {
        let secs = max(0, Int(now.timeIntervalSince(end)))
        if secs < 60 { return "gerade eben" }
        let mins = secs / 60
        if mins < 60 { return "vor \(mins)m" }
        let hrs = mins / 60
        return "vor \(hrs)h"
    }
}
