import AppKit
import SwiftUI
import CodeIslandCore

// MARK: - Density

/// How much of each session the expanded list shows (Settings → Appearance).
enum SessionListDensity: String, CaseIterable {
    /// One card per session: status chip, prompt, reply, running tool.
    case comfortable
    /// One ~34pt row per session; only a session that needs you opens up to
    /// show its request and the inline actions.
    case compact

    /// Unknown or missing values read as the default.
    init(storedValue: String?) {
        self = storedValue.flatMap(SessionListDensity.init(rawValue:)) ?? .comfortable
    }

    var titleKey: String {
        switch self {
        case .comfortable: return "density_comfortable"
        case .compact: return "density_compact"
        }
    }
}

// MARK: - Status word

/// The status a session card spells out in its chip and colours its edge
/// rail with. The word carries the meaning; the hue only repeats it.
enum SessionCardStatus: Equatable, CaseIterable {
    /// An approval or a question is waiting on the user.
    case needsYou
    /// A tool is running.
    case working
    /// The model is thinking (no tool yet).
    case thinking
    /// Idle after a finished turn.
    case done
    /// Idle and nothing has happened yet.
    case idle
    /// The user interrupted the last turn.
    case stopped
    /// The last turn ended on an error (rate limit, overload, a failed stream).
    case error

    init(_ session: SessionSnapshot) {
        switch session.status {
        case .waitingApproval, .waitingQuestion:
            self = .needsYou
        case .running:
            self = .working
        case .processing:
            self = .thinking
        case .idle:
            if session.lastTurnFailed {
                self = .error
            } else if session.interrupted {
                self = .stopped
            } else if session.lastAssistantMessage != nil
                        || session.lastUserPrompt != nil
                        || !session.recentMessages.isEmpty {
                self = .done
            } else {
                self = .idle
            }
        }
    }

    var labelKey: String {
        switch self {
        case .needsYou: return "session_status_needs_you"
        case .working: return "session_status_working"
        case .thinking: return "session_status_thinking"
        case .done: return "session_status_done"
        case .idle: return "session_status_idle"
        case .stopped: return "session_status_stopped"
        case .error: return "session_status_error"
        }
    }

    var label: String { L10n.shared[labelKey] }

    /// Chip text and edge-rail colour using Apple's dark-mode semantic
    /// hierarchy: active work reads at `.primary`, resting states step back to
    /// `.secondary`, and chromatic system colours stay reserved for states
    /// that need attention or failed.
    var color: Color {
        switch self {
        case .needsYou: return .orange
        case .working, .thinking: return .primary
        case .done, .idle: return .secondary
        case .stopped: return .yellow
        case .error: return .red
        }
    }

    var isActive: Bool {
        self == .working || self == .thinking
    }

    var isResting: Bool {
        self == .done || self == .idle
    }

    /// Only states that interrupt or need attention draw a leading edge rail;
    /// normal running and resting cards omit the rail so cards stay clean and
    /// alerts stand out immediately.
    var railColor: Color {
        switch self {
        case .needsYou, .stopped, .error: return color
        case .working, .thinking, .done, .idle: return .clear
        }
    }

    /// Sort tier: what needs you, then what is working, then the rest.
    var tier: Int {
        switch self {
        case .needsYou: return 0
        case .working, .thinking: return 1
        case .done, .idle, .stopped, .error: return 2
        }
    }
}

// MARK: - Ordering

/// The expanded list's order: sessions that need you first (most recent
/// first), then the ones working (newest session first — a working session's activity changes
/// every few seconds, and sorting on it would shuffle the cards constantly),
/// then the rest by most recent activity.
enum SessionListOrdering {
    static func order(_ sessions: [String: SessionSnapshot]) -> [String] {
        let tiers = sessions.mapValues { SessionCardStatus($0).tier }
        return sessions.keys.sorted { a, b in
            guard let sa = sessions[a], let sb = sessions[b] else { return a < b }
            let ta = tiers[a] ?? 2, tb = tiers[b] ?? 2
            if ta != tb { return ta < tb }
            switch ta {
            case 0:
                if sa.lastActivity != sb.lastActivity { return sa.lastActivity > sb.lastActivity }
            case 1:
                if sa.startTime != sb.startTime { return sa.startTime > sb.startTime }
            default:
                if sa.lastActivity != sb.lastActivity { return sa.lastActivity > sb.lastActivity }
            }
            return a < b
        }
    }
}

/// Holds the list's order while the pointer is over it, so a card never
/// moves out from under the cursor when a session changes status; the list
/// re-sorts when the pointer leaves.
struct SessionOrderFreeze: Equatable {
    private(set) var frozen: [String]?

    /// How long the pointer may be off the list before it re-sorts — enough
    /// to cross the panel's edge and come back.
    static let releaseDelay: UInt64 = 250_000_000

    var isFrozen: Bool { frozen != nil }

    /// Pointer entered: keep what is on screen now. A second call while
    /// already frozen keeps the first order.
    mutating func freeze(_ current: [String]) {
        guard frozen == nil else { return }
        frozen = current
    }

    /// Pointer left: back to the live order.
    mutating func thaw() {
        frozen = nil
    }

    /// The order to show. While frozen, sessions keep their places; a session
    /// that ended drops out and one that started joins at the end, so nothing
    /// already on screen moves.
    func apply(_ live: [String]) -> [String] {
        guard let frozen else { return live }
        let liveSet = Set(live)
        let kept = frozen.filter { liveSet.contains($0) }
        let keptSet = Set(kept)
        return kept + live.filter { !keptSet.contains($0) }
    }
}

extension AppState {
    /// Session ids in the expanded list's live (unfrozen) order.
    func sessionListOrder() -> [String] {
        SessionListOrdering.order(sessions)
    }
}

// MARK: - Compact metrics

enum CompactSessionRowMetrics {
    /// Height of one collapsed row.
    static let rowHeight: CGFloat = 34
    /// Gap between compact rows (none — proximity + hover pill separate rows).
    static let spacing: CGFloat = 0

    /// Longest reply excerpt a row's tooltip carries; the completion card is
    /// where a whole reply is read.
    static let tooltipCharacters = 280

    /// "<name>\n<latest reply, cut to tooltipCharacters>".
    static func tooltip(name: String, latest: String?) -> String {
        guard let latest = latest?.trimmingCharacters(in: .whitespacesAndNewlines), !latest.isEmpty else {
            return name
        }
        let excerpt = latest.count > tooltipCharacters
            ? latest.prefix(tooltipCharacters).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
            : latest
        return "\(name)\n\(excerpt)"
    }

    /// The status word, a little smaller than the row's text.
    static func statusFontSize(_ contentFontSize: CGFloat) -> CGFloat {
        max(8.5, contentFontSize - 2)
    }

    /// Width of the status-word column: the widest word in the current
    /// language, so the words line up in a column whatever the language.
    static func statusColumnWidth(fontSize: CGFloat) -> CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
        let widest = SessionCardStatus.allCases
            .map { ($0.label as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 0
        return (widest + 2).rounded(.up)
    }

    /// Most the project column takes: ~16 characters at the default size,
    /// growing a little with the text so large sizes still leave the
    /// activity most of the row.
    static func projectColumnCap(fontSize: CGFloat) -> CGFloat {
        min(160 * fontSize / 11, 180)
    }

    /// Width of the project column: the widest name on screen, capped so the
    /// activity keeps most of the row.
    static func projectColumnWidth(names: [String], fontSize: CGFloat, cap: CGFloat) -> CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
        let widest = names
            .map { ($0 as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 0
        return min(max(48, (widest + 2).rounded(.up)), cap)
    }
}
