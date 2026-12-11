import AppKit
import Foundation

// Intermission's own save of the Ghostty workspace, in place of Ghostty's own save and
// restore, and aware of the agents running in it. Every background read
// is turned into a snapshot: windows, tab order, names, folders, and which
// conversation each tab holds. Restore rebuilds from the last snapshot of a
// Ghostty run that has ended, so an accidental quit, a crash or a restart
// can still be undone.
struct WorkspaceSnapshot: Codable, Equatable {
    struct Conversation: Codable, Equatable {
        let provider: AgentProvider
        let id: String
        // The conversation's own folder; the provider files it there.
        let cwd: String
        var executable: String? = nil
        // True when it was wrapped up and exited through Pause; false when it
        // was still running when last seen, so it resumes at its last saved turn.
        var paused: Bool
    }

    struct Tab: Codable, Equatable {
        var title: String
        var nameOverride: String? = nil
        var cwd: String
        // A recognised agent, even one whose conversation can't be identified
        // yet (Codex without the helper): Restore says so instead of guessing.
        var provider: AgentProvider? = nil
        var conversation: Conversation? = nil
        // A tab joined to a session elsewhere: Restore types its command again.
        var rejoin: RemoteJoin? = nil
        // That joined tab was disconnected by Pause All: its session counts as paused.
        var detached: Bool? = nil
        // The agent the far side reported for that joined tab (Claude, Codex), so a saved
        // remote tab shows its icon with the globe, as its open row does. Older saves have
        // none: a globe alone.
        var remoteAgent: AgentProvider? = nil
    }

    struct Window: Codable, Equatable {
        var tabs: [Tab]
        var selectedTab: Int? = nil
    }

    var version = 1
    var ghosttyLaunchedAt: TimeInterval? = nil
    // When this workspace was first seen; its identity and file name.
    var capturedAt: TimeInterval
    // On a filed run: when it was last seen, i.e. about when Ghostty closed.
    var endedAt: TimeInterval? = nil
    // On a filed run: how it ended, when that was known. Older files, and one filed on a
    // single wrong "not running" read, have none.
    var endReason: EndReason? = nil
    enum EndReason: String, Codable { case lastWindowClosed, processEnded }
    var windows: [Window]

    var tabCount: Int { windows.reduce(0) { $0 + $1.tabs.count } }
    var conversations: [Conversation] { windows.flatMap { $0.tabs.compactMap(\.conversation) } }
    // The same tabs, in the same windows and order: each tab the same conversation, the
    // same join, or a plain shell. Paused or running, a title or a plain shell's folder
    // don't count.
    func sameTabs(as other: WorkspaceSnapshot) -> Bool {
        func keys(_ snapshot: WorkspaceSnapshot) -> [[String]] {
            snapshot.windows.map { $0.tabs.map { tab in
                if let conversation = tab.conversation { return "c:" + conversation.provider.rawValue + ":" + conversation.id }
                if let join = tab.rejoin { return "r:" + join.command }
                if let provider = tab.provider { return "p:" + provider.rawValue + ":" + tab.cwd }
                return "shell"
            } }
        }
        return keys(self) == keys(other)
    }

    // An agent or a joined tab: more than plain shells to bring back.
    var hasSomethingToReopen: Bool {
        windows.contains { $0.tabs.contains { $0.conversation != nil || $0.provider != nil || $0.rejoin != nil } }
    }

    func sameWorkspace(as other: WorkspaceSnapshot) -> Bool {
        windows == other.windows && ghosttyLaunchedAt == other.ghosttyLaunchedAt
    }

    // Nil when there is nothing to save: Ghostty isn't running or has no
    // windows. An empty read never replaces a real workspace.
    static func capture(_ inventory: Inventory?, operations: [String: PauseSnapshot],
                        ghosttyLaunchedAt: TimeInterval?, now: TimeInterval) -> WorkspaceSnapshot? {
        guard let inventory, inventory.running, inventory.tabCount > 0 else { return nil }
        let windows = inventory.windows.filter { !$0.tabs.isEmpty }.map { window -> Window in
            let tabs = window.tabs.map { tab -> Tab in
                let terminal = tab.focusedTerminalID.flatMap { id in tab.terminals.first { $0.id == id } } ?? tab.terminals.first
                var saved = Tab(title: tab.name, nameOverride: tab.nameOverride, cwd: terminal?.cwd ?? "")
                guard let terminal else { return saved }
                // Claude's working/idle mark flips every few seconds; it isn't
                // part of the name, and keeping it would rewrite the save constantly.
                saved.title = cleanTitle(tab.name, provider: terminal.provider, remote: terminal.remote != nil)
                saved.provider = terminal.provider
                if terminal.provider == nil { saved.rejoin = terminal.remote }
                if terminal.provider == nil, terminal.remote != nil { saved.remoteAgent = terminal.remoteAgent }
                if terminal.provider == nil, terminal.remote != nil, terminal.detached == true { saved.detached = true }
                // A save lists its tabs as they were before the pause, not the bare
                // shell Ghostty shows after it ("~").
                if terminal.provider == nil, terminal.remote != nil, let held = terminal.detachedName, !held.isEmpty {
                    saved.title = cleanTitle(held, provider: nil, remote: true)
                }
                if let provider = terminal.provider, let id = terminal.sessionID {
                    saved.conversation = Conversation(provider: provider, id: id, cwd: terminal.sessionCwd ?? terminal.cwd,
                                                      executable: terminal.executable, paused: false)
                } else if let pause = operations.values
                            .filter({ $0.confirmedPaused && $0.identity != nil && $0.matchesRetainedShell(terminal, now: now) })
                            .max(by: { ($0.pausedAt ?? 0) < ($1.pausedAt ?? 0) }),
                          let identity = pause.identity {
                    // The paused conversation still owns its shell: that tab is it.
                    saved.provider = identity.provider
                    if let held = pause.name, !held.isEmpty { saved.title = cleanTitle(held, provider: identity.provider) }
                    saved.conversation = Conversation(provider: identity.provider, id: identity.sessionID, cwd: identity.cwd,
                                                      executable: identity.executable, paused: true)
                }
                return saved
            }
            return Window(tabs: tabs, selectedTab: window.selectedTabID.flatMap { id in window.tabs.firstIndex { $0.id == id } })
        }
        return WorkspaceSnapshot(ghosttyLaunchedAt: ghosttyLaunchedAt, capturedAt: now, windows: windows)
    }

    // A remote tab's title often carries the far side's Claude mark too ("◑ mobile on
    // server").
    static func cleanTitle(_ title: String, provider: AgentProvider?, remote: Bool = false) -> String {
        guard provider == .claude || remote, let first = title.first, SessionPanelRow.claudeTitleMarks.contains(first),
              title.dropFirst().first == " ", title.count > 2 else { return title }
        return String(title.dropFirst(2))
    }

    static func ghosttyLaunchDate() -> TimeInterval? {
        NSRunningApplication.runningApplications(withBundleIdentifier: GhosttyReader.bundleID)
            .compactMap(\.launchDate).min()?.timeIntervalSince1970
    }
}

// Keeps the current workspace on disk and, when a Ghostty run ends, files it
// under previous/ for Restore. A run ends when Ghostty quits or relaunches (a
// crash, an update, a Mac restart) or its last window closes.
//
// Quitting Ghostty can close windows one at a time while reads continue, so
// the last state seen may be only part of the workspace. What's filed is the
// fullest state seen in the last few seconds before the run ended; a smaller
// workspace that stayed put longer than that is what the user chose.
final class WorkspaceSnapshotStore {
    static let keptRuns = 10
    static let shrinkWindow: TimeInterval = 10

    // One distinct state of the workspace and when it was seen.
    struct Entry: Codable, Equatable {
        var snapshot: WorkspaceSnapshot
        var firstSeenAt: TimeInterval
        var lastSeenAt: TimeInterval
    }
    private struct Recent: Codable { var entries: [Entry] }

    let directory: URL
    // The states seen within the last few seconds, newest last; on disk only
    // once written. Nothing is taken as saved until its write succeeds.
    private(set) var recent: [Entry] = []
    // When the Ghostty run being recorded started.
    var recentLaunch: TimeInterval? { recent.last?.snapshot.ghosttyLaunchedAt }

    // A read with no workspace ends the run being recorded only when Ghostty
    // answered with no windows, or that run's Ghostty process is gone; and
    // says which, so the filed run can be offered by how it ended.
    static func ends(_ inventory: Inventory, recentLaunch: TimeInterval?,
                     runEnded: (TimeInterval?) -> Bool = { GhosttyRunning.runEnded(launchedAt: $0) }) -> WorkspaceSnapshot.EndReason? {
        if inventory.running { return .lastWindowClosed }
        return runEnded(recentLaunch) ? .processEnded : nil
    }

    // When Ghostty started: its own launch date, else the process table's.
    static func ghosttyLaunch() -> TimeInterval? {
        WorkspaceSnapshot.ghosttyLaunchDate() ?? GhosttyRunning.launchStart()
    }
    // The last write that failed, cleared by the next one that succeeds. While
    // set, nothing may claim it's safe to quit Ghostty.
    private(set) var lastSaveError: Error?
    var savingFailed: Bool { lastSaveError != nil }
    var current: WorkspaceSnapshot? { recent.last?.snapshot }
    // When the workspace on disk last changed: the newest state's first
    // sighting while Ghostty runs, else when the last run closed. Nil before
    // anything was ever saved. Shown on the menu's Autosaved row as "Today at 5:09 PM".
    var lastSavedAt: TimeInterval? { recent.last?.firstSeenAt ?? lastArchivedAt }
    private var lastArchivedAt: TimeInterval?

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Intermission/workspace", isDirectory: true)
    }

    init(directory: URL = WorkspaceSnapshotStore.defaultDirectory) {
        self.directory = directory
        if let data = try? Data(contentsOf: currentURL) {
            if let saved = try? JSONDecoder().decode(Recent.self, from: data) { recent = saved.entries }
            else if let snapshot = try? JSONDecoder().decode(WorkspaceSnapshot.self, from: data) {
                // An older file holds one bare snapshot.
                recent = [Entry(snapshot: snapshot, firstSeenAt: snapshot.capturedAt, lastSeenAt: snapshot.capturedAt)]
            }
        }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("before.json"))
        lastArchivedAt = previousRuns().first.map { $0.endedAt ?? $0.capturedAt }
    }

    private var currentURL: URL { directory.appendingPathComponent("current.json") }
    var previousDirectory: URL { directory.appendingPathComponent("previous", isDirectory: true) }

    // Called with every read: the workspace, or nil when Ghostty isn't running
    // or has no windows. Returns true when it wrote anything. A failed write
    // changes nothing in memory, so the next read tries again.
    @discardableResult
    func observe(_ snapshot: WorkspaceSnapshot?, endedBecause reason: WorkspaceSnapshot.EndReason? = nil) throws -> Bool {
        do {
            let wrote = try apply(snapshot, reason: reason)
            lastSaveError = nil
            return wrote
        } catch {
            lastSaveError = error
            throw error
        }
    }

    private func apply(_ snapshot: WorkspaceSnapshot?, reason: WorkspaceSnapshot.EndReason?) throws -> Bool {
        guard let snapshot else {
            // The run has ended: file it now, so restarting Intermission
            // before Ghostty opens a window again can't merge two runs.
            guard !recent.isEmpty else { return false }
            var ended = Self.restorable(recent)
            ended.endReason = reason
            try archive(ended)
            if FileManager.default.fileExists(atPath: currentURL.path) { try FileManager.default.removeItem(at: currentURL) }
            recent = []
            return true
        }
        var next = recent
        var archived: WorkspaceSnapshot?
        if let last = next.last, Self.differentRun(last.snapshot, snapshot) {
            // Ghostty relaunched between two reads (a crash, an update).
            archived = Self.restorable(next)
            archived?.endReason = .processEnded
            next = []
        }
        let now = snapshot.capturedAt
        if let last = next.last, last.snapshot.sameWorkspace(as: snapshot) {
            // Seen again: the time moves on in memory. Once that ages an older,
            // fuller state out of the window, the shorter list is written too,
            // so restarting Intermission can't bring the older state back.
            next[next.count - 1].lastSeenAt = max(last.lastSeenAt, now)
            let pruned = Self.prune(next, now: now)
            guard pruned.count < next.count else { recent = next; return false }
            try write(Recent(entries: pruned), to: currentURL)
            recent = pruned
            return true
        }
        next.append(Entry(snapshot: snapshot, firstSeenAt: now, lastSeenAt: now))
        next = Self.prune(next, now: now)
        if let archived { try archive(archived) }
        try write(Recent(entries: next), to: currentURL)
        recent = next
        return true
    }

    static func prune(_ entries: [Entry], now: TimeInterval) -> [Entry] {
        Array(entries.enumerated().filter { index, entry in
            index == entries.count - 1 || entry.lastSeenAt >= now - shrinkWindow
        }.map(\.element))
    }

    // The previous runs, newest first: what Restore offers.
    func previousRuns() -> [WorkspaceSnapshot] {
        let files = (try? FileManager.default.contentsOfDirectory(at: previousDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap(Self.load)
            .sorted { $0.capturedAt > $1.capturedAt }
    }

    static func differentRun(_ old: WorkspaceSnapshot, _ new: WorkspaceSnapshot) -> Bool {
        guard let a = old.ghosttyLaunchedAt, let b = new.ghosttyLaunchedAt else { return false }
        return abs(a - b) > 1
    }

    // The fullest state seen within the shrink window before the last sighting;
    // of equals, the latest.
    static func restorable(_ entries: [Entry]) -> WorkspaceSnapshot {
        let end = entries.map(\.lastSeenAt).max() ?? 0
        let candidates = entries.filter { $0.lastSeenAt >= end - shrinkWindow }
        var chosen = (candidates.last { entry in candidates.allSatisfy { $0.snapshot.tabCount <= entry.snapshot.tabCount } }
                ?? entries[entries.count - 1]).snapshot
        chosen.endedAt = end
        return chosen
    }

    private func archive(_ snapshot: WorkspaceSnapshot) throws {
        let name = String(format: "%.0f.json", snapshot.capturedAt)
        try write(snapshot, to: previousDirectory.appendingPathComponent(name))
        lastArchivedAt = snapshot.endedAt ?? snapshot.capturedAt
        let files = ((try? FileManager.default.contentsOfDirectory(at: previousDirectory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
        // Ten runs, plus any Saved Tabs could still offer however many plain-shell runs
        // came after it: the newest with sessions or joined tabs among runs filed with
        // how they ended, and every older file without an end reason that has them,
        // since whether one of those counts as ended depends on which Ghostty is
        // running. None are filed without a reason any more, so that set only shrinks.
        let loaded = files.map { ($0, Self.load($0)) }
        let newestEnded = loaded.first { $0.1?.endReason != nil && $0.1?.hasSomethingToReopen == true }?.0
        let legacy = Set(loaded.filter { $0.1?.endReason == nil && $0.1?.hasSomethingToReopen == true }.map(\.0))
        for stale in files.dropFirst(Self.keptRuns) where stale != newestEnded && !legacy.contains(stale) {
            try? FileManager.default.removeItem(at: stale)
        }
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    private static func load(_ url: URL) -> WorkspaceSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WorkspaceSnapshot.self, from: data)
    }
}

// What Restore will open, worked out before anything is touched, so it can be
// tested offline and shown before it runs. Windows open new, in saved order;
// existing windows and tabs are never changed.
struct RestorePlan: Codable, Equatable {
    struct Tab: Codable, Equatable {
        let title: String
        var nameOverride: String? = nil
        let folder: String
        // Typed into the tab's own shell, so leaving the agent returns there.
        var command: String? = nil
        var conversation: WorkspaceSnapshot.Conversation? = nil
        // Said in the menu when the tab comes back without its agent.
        var note: String? = nil
        // Its session was open when the plan was made: kept in the plan, so the saved tab
        // can still come back once that tab closes, but not sent unless it has.
        var alreadyOpen: Bool? = nil
    }
    struct Window: Codable, Equatable {
        var tabs: [Tab]
        var selectedTab: Int?
    }
    struct Skipped: Codable, Equatable {
        let title: String
        let reason: String
    }
    var windows: [Window]
    var skipped: [Skipped]

    var tabCount: Int { windows.reduce(0) { $0 + $1.tabs.count } }
    var resumes: Int { windows.reduce(0) { $0 + $1.tabs.filter { $0.conversation != nil }.count } }
    // Tabs that rejoin a session on another machine.
    var rejoins: Int { windows.reduce(0) { $0 + $1.tabs.filter { $0.command != nil && $0.conversation == nil }.count } }

    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func resumeCommand(_ conversation: WorkspaceSnapshot.Conversation) -> String {
        switch conversation.provider {
        case .claude: return quote(conversation.executable ?? "claude") + " --resume " + quote(conversation.id)
        case .codex: return quote(conversation.executable ?? "codex") + " resume " + quote(conversation.id)
        }
    }

    // `openJoins`: the commands of the joined tabs open now. Like a conversation, a join
    // that's already open is never opened again: joined tabs would each have come back
    // twice.
    static func make(_ snapshot: WorkspaceSnapshot, openConversations: Set<String>, openJoins: Set<String> = [],
                     home: String = NSHomeDirectory(),
                     folderExists: (String) -> Bool = { path in
                         var directory: ObjCBool = false
                         return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
                     },
                     rejoinCommands: [String] = AppSettings.rejoinCommands()) -> RestorePlan {
        var skipped: [Skipped] = []
        // Provider and ID already planned: one conversation saved in two tabs
        // comes back once.
        var scheduled: Set<String> = []
        let windows = snapshot.windows.compactMap { window -> Window? in
            var tabs: [Tab] = []
            var selected: Int?
            for (index, saved) in window.tabs.enumerated() {
                let name = displayName(saved)
                let folder = folderExists(saved.cwd) ? saved.cwd : home
                var tab = Tab(title: name, nameOverride: saved.nameOverride, folder: folder)
                if let conversation = saved.conversation {
                    let key = conversation.provider.rawValue + "/" + conversation.id
                    if scheduled.contains(key) {
                        skipped.append(Skipped(title: name, reason: "Already restored in another tab."))
                        continue
                    }
                    if folderExists(conversation.cwd) {
                        scheduled.insert(key)
                        tab = Tab(title: name, nameOverride: saved.nameOverride, folder: conversation.cwd,
                                  command: resumeCommand(conversation), conversation: conversation,
                                  note: conversation.paused ? nil : "Not wrapped up before Ghostty closed; it continues from its last reply.")
                        // Never a second copy of a conversation that's already open.
                        if openConversations.contains(conversation.id) { tab.alreadyOpen = true }
                    } else {
                        tab.note = "Its folder no longer exists, so the session couldn’t be restored."
                    }
                } else if let rejoin = saved.rejoin, saved.provider == nil, RemoteJoin.isSafeToType(rejoin.command, rejoinCommands: rejoinCommands) {
                    // Rejoined, not resumed: the session kept running over there. Nor a
                    // second join of one that's open.
                    tab.command = rejoin.command
                    if openJoins.contains(rejoin.command) { tab.alreadyOpen = true }
                    if folder != saved.cwd && !saved.cwd.isEmpty { tab.note = "Its folder no longer exists; opened in your home folder." }
                } else if saved.provider == .codex {
                    tab.note = "Codex couldn’t be identified, so it wasn’t restarted."
                } else if folder != saved.cwd && !saved.cwd.isEmpty {
                    tab.note = "Its folder no longer exists; opened in your home folder."
                }
                if window.selectedTab == index { selected = tabs.count }
                tabs.append(tab)
            }
            return tabs.isEmpty ? nil : Window(tabs: tabs, selectedTab: selected)
        }
        return RestorePlan(windows: windows, skipped: skipped)
    }

    // The menu's name for a saved tab: the hand-set name, else its title without
    // Claude's activity mark ("✳ mobile" is "mobile").
    static func displayName(_ tab: WorkspaceSnapshot.Tab) -> String {
        if let override = tab.nameOverride, !override.isEmpty { return override }
        let title = WorkspaceSnapshot.cleanTitle(tab.title, provider: tab.provider, remote: tab.rejoin != nil)
        return title.isEmpty ? "Untitled tab" : title
    }
}
