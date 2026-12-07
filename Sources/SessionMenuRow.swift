import AppKit

enum SessionStatus: String {
    case running = "Running", pausing = "Saving…", paused = "Saved"
    case resuming = "Restoring…", attention = "Needs attention"
    case restarting = "Restarting…", reconnecting = "Reconnecting…"

    // Status marks are dots and a spinner, never pause/play glyphs: those
    // belong to the action button beside the status, so the two never read alike.
    var inProgress: Bool { self == .pausing || self == .resuming || self == .restarting || self == .reconnecting }

    var color: NSColor {
        switch self {
        case .running: return .systemGreen
        case .paused: return .secondaryLabelColor
        case .pausing, .resuming, .restarting, .reconnecting: return .controlAccentColor
        case .attention: return .systemOrange
        }
    }

    static func resolve(liveProvider: AgentProvider?, phase: String?, operationIsNewer: Bool = false) -> SessionStatus? {
        switch phase {
        case "paused": return operationIsNewer || liveProvider == nil ? .paused : .attention
        case "preparing", "ready", "review", "stopping": return .pausing
        case "resuming": return .resuming
        case "attention": return .attention
        case "running": return operationIsNewer || liveProvider != nil ? .running : .attention
        default: return liveProvider == nil ? nil : .running
        }
    }
}
