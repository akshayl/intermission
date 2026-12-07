import Foundation

// Pause All: one save of the whole workspace, made on purpose before quitting Ghostty,
// kept apart from the autosave. There is one slot and the user names nothing. It pauses
// every Claude conversation and keeps the windows and tabs; Resume All reopens them, each
// conversation as it is now. `name` is the date and time, kept for the files' history.
struct SavedWorkspace: Codable, Equatable {
    var name: String
    var savedAt: TimeInterval
    // Captured at the click. Once the pauses finish, each conversation's
    // `paused` says whether it was actually wrapped up and exited.
    var snapshot: WorkspaceSnapshot
}

// The one slot, at workspace/saved.json. A save that replaces it, and Delete,
// first keep the old one in saved-history/, so nothing is lost by a slip.
final class SavedWorkspaceStore {
    enum Loaded: Equatable { case missing, unreadable, found(SavedWorkspace) }
    let directory: URL
    init(directory: URL = WorkspaceSnapshotStore.defaultDirectory) { self.directory = directory }

    var url: URL { directory.appendingPathComponent("saved.json") }
    var historyDirectory: URL { directory.appendingPathComponent("saved-history", isDirectory: true) }

    func load() -> Loaded {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(SavedWorkspace.self, from: data) else { return .unreadable }
        return .found(saved)
    }

    var current: SavedWorkspace? { if case .found(let saved) = load() { return saved } else { return nil } }

    // A new save: whatever was in the slot (even unreadable) goes to history
    // first; if that fails, nothing changes.
    func replace(with saved: SavedWorkspace, now: TimeInterval) throws {
        try keepOld(label: "replaced", now: now)
        try write(saved)
    }

    // The same save with its pause outcomes filled in.
    func update(_ saved: SavedWorkspace) throws { try write(saved) }

    func delete(now: TimeInterval) throws {
        try keepOld(label: "deleted", now: now)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private func keepOld(label: String, now: TimeInterval) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
        let stamp = String(format: "%.0f", now)
        try FileManager.default.copyItem(at: url, to: historyDirectory.appendingPathComponent(
            "\(label)-\(stamp)-\(UUID().uuidString.prefix(6)).json"))
    }

    private func write(_ saved: SavedWorkspace) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(saved).write(to: url, options: .atomic)
    }
}

// The Pause All flow: one click, a durable save, then every tab's Pause, then
// the outcome. It never says "Safe to quit Ghostty" unless that is true now.
@MainActor
final class WorkspaceSaver: ObservableObject {
    enum Phase: Equatable {
        case pausing(name: String, total: Int)
        case done(name: String, launch: TimeInterval?)
        case failed(String)
    }

    @Published private(set) var phase: Phase?
    let store: SavedWorkspaceStore
    // While Intermission can't keep its autosave current, nothing says safe.
    var autosaveFailing: () -> Bool = { false }
    // Why the slot can't be saved over now: its restore is running, or stopped with tabs
    // it can't confirm. Nil when it can.
    var replaceBlocked: () -> String? = { nil }

    init(store: SavedWorkspaceStore = SavedWorkspaceStore()) { self.store = store }

    // "Nov 18, 10:42 AM": the save's name on disk.
    static func defaultName(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, timeZone: timeZone)
        style = style.month(.abbreviated).day().hour().minute()
        // A plain space before AM/PM, as it would be typed.
        return date.formatted(style).replacingOccurrences(of: "\u{202F}", with: " ")
    }

    // Saves the workspace, durably, then pauses. `pauseAll` starts every
    // tab's Pause and calls back when they have finished; it returns how many
    // it queued. Nothing is paused unless the save is on disk first. The one
    // slot is replaced; the old save goes to saved-history.
    func save(snapshot: WorkspaceSnapshot?, now: Date = Date(),
              pauseAll: (@escaping @MainActor () -> Void) -> Int,
              operations: @escaping @MainActor () -> [String: PauseSnapshot],
              detachedJoins: @escaping @MainActor () -> [RemoteJoin] = { [] }) {
        if case .pausing = phase { return }
        // A resume of the last one may have stopped part-way.
        if let reason = replaceBlocked() { phase = .failed(reason); return }
        let name = Self.defaultName(now)
        guard let snapshot else {
            phase = .failed("Nothing saved: couldn’t reach Ghostty")
            return
        }
        let saved = SavedWorkspace(name: name, savedAt: now.timeIntervalSince1970, snapshot: snapshot)
        do { try store.replace(with: saved, now: now.timeIntervalSince1970) } catch {
            phase = .failed("Nothing saved: couldn’t write the tabs to disk")
            return
        }
        phase = .pausing(name: name, total: 0)
        let total = pauseAll { [weak self] in self?.finish(saved, operations: operations(), detached: detachedJoins()) }
        if case .pausing = phase { phase = .pausing(name: name, total: total) }
    }

    // Records which conversations actually paused. Best effort: if this write
    // fails, those tabs restore with the note that they weren't wrapped up.
    // Joined tabs it disconnected count as paused too, as on the autosave
    // ("6 tabs · 6 of 6 sessions paused").
    private func finish(_ saved: SavedWorkspace, operations: [String: PauseSnapshot], detached: [RemoteJoin] = []) {
        var updated = saved
        let paused = Set(operations.values.filter(\.confirmedPaused).compactMap { $0.identity?.sessionID })
        let joins = Set(detached.map(\.command))
        for w in updated.snapshot.windows.indices {
            for t in updated.snapshot.windows[w].tabs.indices {
                if let id = updated.snapshot.windows[w].tabs[t].conversation?.id, paused.contains(id) {
                    updated.snapshot.windows[w].tabs[t].conversation?.paused = true
                }
                if updated.snapshot.windows[w].tabs[t].conversation == nil,
                   let join = updated.snapshot.windows[w].tabs[t].rejoin, joins.contains(join.command) {
                    updated.snapshot.windows[w].tabs[t].detached = true
                }
            }
        }
        // Only if the slot still holds this save.
        if store.current?.savedAt == saved.savedAt, updated != saved { try? store.update(updated) }
        phase = .done(name: saved.name, launch: saved.snapshot.ghosttyLaunchedAt)
    }

    var saving: Bool { if case .pausing = phase { return true }; return false }

    // A session that didn't save and then did, by its own Save or Try Again,
    // while its tabs are still open as they were saved: the save says so.
    func record(_ current: WorkspaceSnapshot) {
        guard !saving, var saved = store.current, current.sameTabs(as: saved.snapshot),
              RestoreController.sameLaunch(current.ghosttyLaunchedAt, saved.snapshot.ghosttyLaunchedAt) else { return }
        let before = saved
        for (w, window) in current.windows.enumerated() {
            for (t, tab) in window.tabs.enumerated() {
                if tab.conversation?.paused == true { saved.snapshot.windows[w].tabs[t].conversation?.paused = true }
                if tab.detached == true { saved.snapshot.windows[w].tabs[t].detached = true }
            }
        }
        if saved != before { try? store.update(saved) }
    }

    // The outcome is about that one Pause All and ends with it: when Ghostty quits,
    // relaunches or has no windows left (they were closed, the job is done), and on any
    // Resume, Resume All or new Pause, so it is never re-read against what the user did
    // next.
    func refresh(ghosttyRunning: Bool, launch: TimeInterval?, windows: Int? = nil) {
        switch phase {
        case .done(_, let savedLaunch):
            if !ghosttyRunning || windows == 0
                || (launch != nil && savedLaunch != nil && abs(launch! - savedLaunch!) > 1) { phase = nil }
        case .failed:
            if !ghosttyRunning || windows == 0 { phase = nil }
        default: break
        }
    }

    // The user moved on (a Resume, Resume All or a single Pause): the last Pause All's
    // outcome no longer applies. A Pause All under way is kept.
    func endResult() {
        switch phase {
        case .done, .failed: phase = nil
        default: break
        }
    }

    // The line under the header. `stillRunning` is every tab with an agent
    // open now, by name, or nil when Ghostty can't be read right now;
    // `remaining` how many are still waiting or pausing.
    static func status(_ phase: Phase, stillRunning: [String]?, remaining: Int, autosaveFailing: Bool,
                       restarting: Bool = false) -> String {
        switch phase {
        case .failed(let message): return message
        case .pausing(_, let total):
            guard total > 0 else { return "Saving…" }
            return "Saving \(min(total, max(1, total - remaining + 1))) of \(total)…"
        case .done:
            if autosaveFailing {
                return "Not safe to quit: autosave isn’t working"
            }
            if restarting {
                return "Waiting for a restart to finish…"
            }
            guard let stillRunning else {
                // Unknown is never safe.
                return "Not safe to quit: can’t reach Ghostty"
            }
            // No tab names in the banner; the tab's own row says why.
            if !stillRunning.isEmpty {
                let n = stillRunning.count
                return n == 1 ? "1 tab didn’t save" : "\(n) tabs didn’t save"
            }
            // Short, outcome first, no full stop.
            return "Safe to quit Ghostty"
        }
    }

    static func isSafe(_ phase: Phase?, stillRunning: [String]?, autosaveFailing: Bool, restarting: Bool = false) -> Bool {
        guard case .done = phase, let stillRunning, !restarting else { return false }
        return stillRunning.isEmpty && !autosaveFailing
    }

    static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    // Tabs with Claude or Codex open right now: what quitting Ghostty would
    // cut off. Nil when that isn't known: no current read of a running Ghostty,
    // or the last reads failed.
    static func runningAgents(_ inventory: Inventory?, readError: String? = nil) -> [String]? {
        guard let inventory, inventory.running, readError == nil else { return nil }
        return inventory.windows.flatMap { window in
            window.tabs.filter { tab in tab.terminals.contains { $0.provider != nil } }.map { tab -> String in
                let provider = tab.terminals.first { $0.provider != nil }?.provider
                let name = WorkspaceSnapshot.cleanTitle(tab.nameOverride.flatMap { $0.isEmpty ? nil : $0 } ?? tab.displayName, provider: provider)
                return provider == .codex ? name + " (Codex)" : name
            }
        }
    }
}
