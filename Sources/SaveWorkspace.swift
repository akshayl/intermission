import Foundation

// Save All: a named set of the whole workspace, made on purpose before quitting Ghostty,
// kept apart from the autosave. Saving under a set's name replaces that set; a new name
// makes a new one. It saves every Claude conversation and keeps the windows and tabs;
// Restore All reopens them, each conversation as it is now.
struct SavedWorkspace: Codable, Equatable {
    // Which set. The one save made before sets had names has none, and is "saved".
    var id: String? = nil
    var name: String
    var savedAt: TimeInterval
    // Captured at the click. Once the saves finish, each conversation's
    // `paused` says whether it was actually wrapped up and exited.
    var snapshot: WorkspaceSnapshot
    // A name the user gave it. Saves from before sets had names carry the date as
    // their name, and are called Workspace 1.
    var named: Bool? = nil
    // When Save All finished with it: the time the card gives. Until then (or if it was
    // cut short) the time it started.
    var finishedAt: TimeInterval? = nil
    var shownAt: TimeInterval { finishedAt ?? savedAt }
    var setID: String { id ?? SavedWorkspaceStore.firstSetID }
    var displayName: String { named == true ? name : SavedWorkspace.defaultName }
    static let defaultName = "Workspace 1"
}

// The sets: the first at workspace/saved.json (where the one save always was), the rest
// at workspace/sets/<id>.json. Replacing or deleting one first keeps the old file in
// saved-history/, so nothing is lost by a slip.
final class SavedWorkspaceStore {
    enum Loaded: Equatable { case missing, unreadable, found(SavedWorkspace) }
    static let firstSetID = "saved"
    let directory: URL
    init(directory: URL = WorkspaceSnapshotStore.defaultDirectory) { self.directory = directory }

    var url: URL { url(for: Self.firstSetID) }
    var setsDirectory: URL { directory.appendingPathComponent("sets", isDirectory: true) }
    var historyDirectory: URL { directory.appendingPathComponent("saved-history", isDirectory: true) }
    func url(for id: String) -> URL {
        id == Self.firstSetID ? directory.appendingPathComponent("saved.json") : setsDirectory.appendingPathComponent(id + ".json")
    }

    func load(id: String = firstSetID) -> Loaded {
        let url = url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url),
              var saved = try? JSONDecoder().decode(SavedWorkspace.self, from: data) else { return .unreadable }
        saved.id = id == Self.firstSetID ? nil : id
        return .found(saved)
    }
    func load() -> Loaded { load(id: Self.firstSetID) }

    // Every set's id, the first one included when it exists.
    var ids: [String] {
        var ids: [String] = []
        if FileManager.default.fileExists(atPath: url.path) { ids.append(Self.firstSetID) }
        let files = (try? FileManager.default.contentsOfDirectory(at: setsDirectory, includingPropertiesForKeys: nil)) ?? []
        ids += files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
        return ids
    }
    // The readable sets, newest first.
    var sets: [SavedWorkspace] {
        ids.compactMap { if case .found(let saved) = load(id: $0) { return saved } else { return nil } }
            .sorted { $0.savedAt > $1.savedAt }
    }
    // The newest set.
    var current: SavedWorkspace? { sets.first }
    // The set with this name, ignoring case and spaces at the ends.
    func set(named name: String) -> SavedWorkspace? {
        let key = Self.key(name)
        return sets.first { Self.key($0.displayName) == key }
    }
    // What the name box starts with: the newest set's name, or Workspace 1.
    var suggestedName: String { current?.displayName ?? SavedWorkspace.defaultName }
    static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    static func newID() -> String { "set-" + UUID().uuidString.prefix(8).lowercased() }

    // A save into its set: whatever that set held (even unreadable) goes to history
    // first; if that fails, nothing changes.
    func replace(with saved: SavedWorkspace, now: TimeInterval) throws {
        try keepOld(saved.setID, label: "replaced", now: now)
        try write(saved)
    }

    // The same save with its outcomes filled in.
    func update(_ saved: SavedWorkspace) throws { try write(saved) }

    enum Renamed: Equatable { case renamed, unchanged, taken, missing }
    // A set's new name, typed on its card. Blank or the same name changes nothing; another
    // set's name (ignoring case and spaces at the ends) is refused, so a rename never makes
    // two sets that Save All couldn't tell apart. The old file goes to history first.
    func rename(id: String, to name: String, now: TimeInterval) throws -> Renamed {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .found(var saved) = load(id: id) else { return .missing }
        if name.isEmpty || name == saved.displayName { return .unchanged }
        if let other = set(named: name), other.setID != saved.setID { return .taken }
        try keepOld(id, label: "renamed", now: now)
        saved.name = name
        saved.named = true
        try write(saved)
        return .renamed
    }

    func delete(id: String = firstSetID, now: TimeInterval) throws {
        try keepOld(id, label: "deleted", now: now)
        let url = url(for: id)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
    func delete(now: TimeInterval) throws { try delete(id: Self.firstSetID, now: now) }

    private func keepOld(_ id: String, label: String, now: TimeInterval) throws {
        let url = url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
        let stamp = String(format: "%.0f", now)
        try FileManager.default.copyItem(at: url, to: historyDirectory.appendingPathComponent(
            "\(label)-\(id)-\(stamp)-\(UUID().uuidString.prefix(6)).json"))
    }

    private func write(_ saved: SavedWorkspace) throws {
        let url = url(for: saved.setID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var stored = saved
        if stored.setID == Self.firstSetID { stored.id = nil }
        try encoder.encode(stored).write(to: url, options: .atomic)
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
    // The set Save All is writing, while it runs: its card says so instead of "Saved".
    private(set) var savingSetID: String?
    let store: SavedWorkspaceStore
    // While Intermission can't keep its autosave current, nothing says safe.
    var autosaveFailing: () -> Bool = { false }
    // Why a set can't be saved over now: its restore is running, or stopped with tabs it
    // can't confirm. Nil when it can.
    var replaceBlocked: (String) -> String? = { _ in nil }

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
    // Which set a name saves into: the set already called that, or a new one. No name
    // is the first set, as before sets had names.
    func target(_ name: String?) -> (id: String, name: String, replaces: SavedWorkspace?) {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return (SavedWorkspaceStore.firstSetID, "", store.current.flatMap { $0.setID == SavedWorkspaceStore.firstSetID ? $0 : nil })
        }
        if let existing = store.set(named: name) { return (existing.setID, name, existing) }
        // Workspace 1 is the first set's name when there's no set at all yet.
        if SavedWorkspaceStore.key(name) == SavedWorkspaceStore.key(SavedWorkspace.defaultName),
           store.load(id: SavedWorkspaceStore.firstSetID) == .missing { return (SavedWorkspaceStore.firstSetID, name, nil) }
        return (SavedWorkspaceStore.newID(), name, nil)
    }

    func save(snapshot: WorkspaceSnapshot?, named name: String? = nil, now: Date = Date(),
              pauseAll: (@escaping @MainActor () -> Void) -> Int,
              operations: @escaping @MainActor () -> [String: PauseSnapshot],
              detachedJoins: @escaping @MainActor () -> [RemoteJoin] = { [] }) {
        if case .pausing = phase { return }
        let target = target(name)
        // A restore of the set it replaces may have stopped part-way.
        if let reason = replaceBlocked(target.id) { phase = .failed(reason); return }
        let name = target.name.isEmpty ? Self.defaultName(now) : target.name
        guard let snapshot else {
            phase = .failed("Nothing saved: couldn’t reach Ghostty")
            return
        }
        let saved = SavedWorkspace(id: target.id == SavedWorkspaceStore.firstSetID ? nil : target.id,
                                   name: name, savedAt: now.timeIntervalSince1970, snapshot: snapshot,
                                   named: target.name.isEmpty ? nil : true)
        do { try store.replace(with: saved, now: now.timeIntervalSince1970) } catch {
            phase = .failed("Nothing saved: couldn’t write the tabs to disk")
            return
        }
        savingSetID = saved.setID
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
        updated.finishedAt = Date().timeIntervalSince1970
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
        // Only if its set still holds this save.
        if case .found(let now) = store.load(id: saved.setID), now.savedAt == saved.savedAt, updated != saved { try? store.update(updated) }
        savingSetID = nil
        phase = .done(name: saved.name, launch: saved.snapshot.ghosttyLaunchedAt)
    }

    var saving: Bool { if case .pausing = phase { return true }; return false }

    // A session that didn't save and then did, by its own Save or Try Again,
    // while its tabs are still open as they were saved: the save says so.
    func record(_ current: WorkspaceSnapshot) {
        guard !saving else { return }
        for var saved in store.sets where current.sameTabs(as: saved.snapshot)
            && RestoreController.sameLaunch(current.ghosttyLaunchedAt, saved.snapshot.ghosttyLaunchedAt) {
            let before = saved
            for (w, window) in current.windows.enumerated() {
                for (t, tab) in window.tabs.enumerated() {
                    if tab.conversation?.paused == true { saved.snapshot.windows[w].tabs[t].conversation?.paused = true }
                    if tab.detached == true { saved.snapshot.windows[w].tabs[t].detached = true }
                }
            }
            if saved != before { try? store.update(saved) }
        }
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
