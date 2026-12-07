import AppKit
import SwiftUI
import Darwin

enum PythonRuntime {
    static func find() -> URL? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let candidates = [home.appendingPathComponent(".local/bin/python3").path,
                          "/opt/homebrew/bin/python3", "/usr/local/bin/python3",
                          home.appendingPathComponent("anaconda3/bin/python3").path,
                          "/Library/Developer/CommandLineTools/usr/bin/python3"]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            let probe = Process()
            probe.executableURL = URL(fileURLWithPath: candidate)
            probe.arguments = ["-c", "import sys; assert sys.version_info >= (3, 9)"]
            probe.standardOutput = FileHandle.nullDevice
            probe.standardError = FileHandle.nullDevice
            do { try probe.run() } catch { continue }
            let deadline = Date().addingTimeInterval(3)
            while probe.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
            if probe.isRunning { probe.terminate(); continue }
            if probe.terminationStatus == 0 { return probe.executableURL }
        }
        return nil
    }
}

struct PauseActivity: Codable, Identifiable {
    let id: String
    let label: String
    let status: String
    let detail: String
}

struct PauseIdentity: Codable {
    let provider: AgentProvider
    let sessionID: String
    let cwd: String
    var executable: String? = nil

    var resumeCommand: String? {
        guard provider == .claude else { return nil }
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return "cd -- " + quote(cwd) + " && " + quote(executable ?? "claude") + " --resume " + quote(sessionID)
    }
}

struct PauseShell: Codable {
    var pid: Int32? = nil
    var tty: String? = nil
    var start: String? = nil
    var command: String? = nil
}

extension Terminal {
    // Enough was read to tell one process from another.
    var processKnown: Bool { pid != nil && tty != nil && processStart != nil && processCommand != nil }
}

struct PauseSnapshot: Codable {
    let surfaceID: String
    var phase: String
    let activities: [PauseActivity]
    let summary: String
    var detail: String
    var name: String?
    var identity: PauseIdentity?
    var updatedAt: TimeInterval? = nil
    var requestID: String? = nil
    var retryStage: String? = nil
    var terminalID: String? = nil
    var pausedAt: TimeInterval? = nil
    var shell: PauseShell? = nil
    var exitShell: PauseShell? = nil
    var notice: String? = nil
    // Restart: exit and resume the same conversation in its tab, no wrap-up.
    var restart: Bool? = nil
    var isRestart: Bool { restart == true }
    var confirmedPaused: Bool {
        phase == "paused" || (phase == "attention" && retryStage == "stop"
            && activities.contains { $0.id == "exit" && $0.status == "success" })
    }
    private func couldHoldShell(_ terminal: Terminal) -> Bool {
        // A tab disconnected from a session elsewhere is that join's, whatever
        // was saved in its shell before: starting an agent there ends the join.
        (confirmedPaused || phase == "resuming" || (phase == "attention" && retryStage == "resume"))
            && identity != nil && terminal.id == currentTerminalID
            && terminal.provider == nil && terminal.sessionID == nil && terminal.detached != true
    }
    private func justPaused(_ now: TimeInterval) -> Bool {
        guard confirmedPaused, let pausedAt else { return false }
        return now - pausedAt >= 0 && now - pausedAt < 10
    }
    func matchesRetainedShell(_ terminal: Terminal, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        guard couldHoldShell(terminal) else { return false }
        // Just after Claude exits, Ghostty can report a passing foreground process
        // (Claude on its way out, a prompt hook) for one refresh, which would briefly move
        // the row into Saved sessions. For a few seconds the same terminal with no agent
        // counts as the same tab; this is display only, since Resume verifies the shell
        // itself.
        if justPaused(now) { return true }
        return isRetainedShell(terminal)
    }
    private func isRetainedShell(_ terminal: Terminal) -> Bool {
        guard let saved = shell ?? exitShell, let pid = saved.pid,
              let tty = saved.tty, let start = saved.start, let command = saved.command,
              !start.isEmpty, tty.hasPrefix("/dev/"),
              terminal.pid == pid, terminal.tty == tty,
              terminal.processStart == start, terminal.processCommand == command else { return false }
        return ["zsh", "bash", "fish"].contains((command.trimmingCharacters(in: CharacterSet(charactersIn: "-")) as NSString).lastPathComponent)
    }
    // For deciding whether to open another tab, never from the display's few seconds of
    // grace: nil when it can't be told, because the terminal couldn't be read in full,
    // or something is in front just after the exit that may be passing.
    func holdsShell(_ terminal: Terminal, now: TimeInterval = Date().timeIntervalSince1970) -> Bool? {
        guard couldHoldShell(terminal) else { return false }
        if isRetainedShell(terminal) { return true }
        return !terminal.processKnown || justPaused(now) ? nil : false
    }
    // Several saves can share one shell; the last of these is the one in it
    // now. An active operation owns its progress, then the most recent pause.
    static func ownsLess(_ lhs: PauseSnapshot, _ rhs: PauseSnapshot) -> Bool {
        let active = ["preparing", "ready", "stopping", "resuming"]
        let left = active.contains(lhs.phase), right = active.contains(rhs.phase)
        if left != right { return !left }
        let leftTime = lhs.pausedAt ?? 0, rightTime = rhs.pausedAt ?? 0
        if leftTime != rightTime { return leftTime < rightTime }
        return (lhs.updatedAt ?? 0) < (rhs.updatedAt ?? 0)
    }
    func matches(_ terminal: Terminal) -> Bool {
        if identity == nil {
            // New placeholders are keyed by the expected conversation ID.
            // A legacy terminal-keyed error must not follow a replacement agent.
            return phase != "running" && currentTerminalID == terminal.id
                && (terminal.sessionID == nil || terminal.sessionID == surfaceID)
        }
        if let identity, let sessionID = terminal.sessionID {
            return identity.provider == terminal.provider && identity.sessionID == sessionID
        }
        if (phase == "resuming" || (phase == "attention" && retryStage == "resume")),
           currentTerminalID == terminal.id, terminal.sessionID == nil,
           terminal.provider == identity?.provider { return true }
        if matchesRetainedShell(terminal) { return true }
        // While a new operation is starting or exiting, its foreground process
        // may not yet have provider metadata. Never attach a completed save to
        // a shell or a replacement conversation merely because the tab matches.
        return !confirmedPaused && phase != "running" && phase != "resuming" && retryStage != "resume" && currentTerminalID == terminal.id
            && terminal.sessionID == nil
    }
    var currentTerminalID: String { terminalID ?? surfaceID }

    var canCancel: Bool {
        requestID != nil && ["preparing", "attention", "ready"].contains(phase)
            && ["identify", "wrapup", "checkpoint", "restart-wait"].contains(retryStage ?? "")
    }
    var showsActivity: Bool { !["running", "paused"].contains(phase) }

    var canClear: Bool { ["attention", "review", "paused", "running"].contains(phase) }
    var needsDiscardConfirmation: Bool { ["paused", "attention", "review"].contains(phase) }
    var clearLabel: String {
        needsDiscardConfirmation ? "Discard saved session…" : (phase == "review" ? "Cancel save" : "Clear status")
    }
}

struct DiscardConfirmation {
    let identity: PauseIdentity?
    let savedData: Data?
    let memoryData: Data?
}

@MainActor
final class PauseCoordinator: ObservableObject {
    @Published private(set) var operations: [String: PauseSnapshot] = [:]
    @Published private(set) var busy: Set<String> = []
    @Published private(set) var queued: [String: String] = [:]
    @Published private(set) var batchInProgress = false
    // What the running batch does to each queued row: Pause All's pauses,
    // Resume All's resumes, or Restart All's restarts.
    enum BatchKind { case pause, resume, restart }
    @Published private(set) var batchKind: BatchKind = .pause
    // The last thing a row was asked to start, so Try Again after a refused
    // start repeats it (a refused Restart never turns into a Pause).
    private var startActions: [String: String] = [:]
    private var expectedSessions: [String: String] = [:]
    private var targetTerminals: [String: String] = [:]
    var hasWork: Bool { !busy.isEmpty || batchInProgress || !remoteRestarts.isEmpty || !detaching.isEmpty }
    @Published private(set) var cancelling: Set<String> = []
    @Published private(set) var preflightErrors: [String: String] = [:]
    @Published private(set) var discards: [String: DiscardConfirmation] = [:]
    // Conversations Restore is opening: no Resume or Pause may start on them.
    @Published private(set) var reserved: Set<String> = []
    // A joined tab's Restart reconnects it: the join in that tab is ended and typed
    // again, never touching the far side. By tab: the reconnects under way, and the last
    // failure's one line.
    @Published private(set) var remoteRestarts: Set<String> = []
    @Published private(set) var remoteNotes: [String: String] = [:]
    // The join commands the user allows to be typed again (settings).
    var rejoinCommands: () -> [String] = { AppSettings.rejoinCommands() }
    // How a reconnect is carried out; the real tab by default.
    var reconnector: @Sendable (Reconnect) async -> ReconnectOutcome = { await Reconnect.run($0) }
    // Pause All disconnects joined tabs; Resume types the join back. By terminal ID: the
    // detaches under way, and the tabs left at their prompt, kept on disk.
    var detacher: @Sendable (Reconnect) async -> DetachOutcome = { await Reconnect.detach($0) }
    var rejoiner: @Sendable (DetachedJoin) async -> ReconnectOutcome = { record in
        guard let shell = record.shell else { return .failed(Reconnect.otherPrompt) }
        return await Reconnect.rejoin(terminalID: record.terminalID, tty: record.tty, shell: shell, command: record.join.command)
    }
    // After a disconnect, the app writes the autosave again with the join kept before
    // Pause All may say it's safe to quit.
    var afterDetach: (() -> Void)?
    @Published private(set) var detaching: Set<String> = []
    @Published private(set) var detached: [String: DetachedJoin] = [:]
    private var detachedFile: URL { operationDirectory.appendingPathComponent("detached.joins") }
    private var workers: [String: Process] = [:]

    private var retryActions: [String: String] = [:]
    private var interpreter: URL?
    private let operationDirectory: URL
    private let helperURL: URL?

    init(directory suppliedDirectory: URL? = nil, helperURL: URL? = nil, interpreter: URL? = nil) {
        let directory = suppliedDirectory ?? SettingsStore.directory.appendingPathComponent("operations")
        self.operationDirectory = directory
        self.helperURL = helperURL ?? Bundle.main.url(forResource: "session_control", withExtension: "py")
        self.interpreter = interpreter
        if let data = try? Data(contentsOf: directory.appendingPathComponent("detached.joins")),
           let saved = try? JSONDecoder().decode([String: DetachedJoin].self, from: data) { detached = saved }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file), var snapshot = try? JSONDecoder().decode(PauseSnapshot.self, from: data) {
                if ["preparing", "ready", "review", "stopping", "resuming"].contains(snapshot.phase) {
                    if snapshot.phase == "review" { snapshot.retryStage = "checkpoint" }
                    snapshot.phase = "attention"
                    snapshot.detail = "Intermission restarted partway through. Open the tab to check it."
                }
                operations[snapshot.surfaceID] = snapshot
            }
        }
    }

    func terminal(in tab: GhosttyTab) -> Terminal? {
        tab.terminals.first { $0.id == tab.focusedTerminalID } ?? (tab.terminals.count == 1 ? tab.terminals.first : nil)
    }

    func available(_ terminal: Terminal, settings: SettingsStore) -> Bool {
        operation(for: terminal) != nil || (terminal.provider == .claude && terminal.sessionID != nil && settings.error == nil)
    }

    func operation(for terminal: Terminal) -> PauseSnapshot? {
        operations.values.first { $0.matches(terminal) }
    }

    func canPrepare(_ session: PanelSession, settings: SettingsStore) -> Bool {
        guard session.present, settings.error == nil, let terminal = terminal(in: session.tab),
              terminal.provider == .claude, let conversation = terminal.sessionID, !reserved.contains(conversation),
              !busy.contains(session.controlID), queued[session.controlID] == nil,
              preflightErrors[session.controlID] == nil else { return false }
        return operations[session.controlID] == nil || operations[session.controlID]?.phase == "running"
            || (operations[session.controlID]?.confirmedPaused == true && terminal.sessionID == operations[session.controlID]?.identity?.sessionID)
    }

    // Restart exits and resumes a running Claude conversation in its own tab, with no
    // wrap-up. Only a live, identified, idle-or-busy Claude tab with no pause or restart
    // of its own under way; never a saved one.
    func canRestart(_ session: PanelSession) -> Bool {
        // Not while Pause All or Resume All is going through the tabs.
        guard !(batchInProgress && batchKind != .restart) else { return false }
        guard session.present, !session.saved, let terminal = terminal(in: session.tab),
              terminal.provider == .claude, let conversation = terminal.sessionID, !reserved.contains(conversation),
              !busy.contains(session.controlID), queued[session.controlID] == nil else { return false }
        guard let operation = operations[session.controlID] else { return true }
        // A paused record whose conversation is running again here is history: this tab
        // can restart like any other.
        if operation.confirmedPaused { return operation.identity?.sessionID == conversation }
        return operation.phase == "running" && operation.identity.map { $0.sessionID == conversation } != false
    }

    // Returns how many were queued; `completion` runs once all have finished
    // (at once when there was nothing to pause, never when a batch was
    // already running).
    @discardableResult
    func pauseAll(_ sessions: [PanelSession], settings: SettingsStore,
                  completion: (@MainActor () -> Void)? = nil) -> Int {
        // Joined tabs are disconnected at once, alongside the local queue; it
        // is done (and only then "Safe to quit") when both are.
        let detaches = sessions.filter { canDetach($0) }
        for session in detaches { detach(session) }
        let local = runBatch(.pause, sessions, completion: { [weak self] in
            guard let self, !self.detaching.isEmpty else { completion?(); return }
            Task { @MainActor in
                while !self.detaching.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
                completion?()
            }
        }) { self.canPrepare($0, settings: settings) }
        return local + detaches.count
    }

    // A joined tab Pause All can disconnect: the same safe target as Restart.
    func canDetach(_ session: PanelSession) -> Bool {
        guard let target = remoteReconnect(session) else { return false }
        return !detaching.contains(target.terminalID) && !remoteRestarts.contains(target.terminalID)
    }

    func detach(_ session: PanelSession) {
        guard canDetach(session), let target = remoteReconnect(session),
              let terminal = session.tab.terminals.first(where: { $0.id == target.terminalID }), let join = terminal.remote else { return }
        let key = target.terminalID
        detaching.insert(key)
        remoteNotes[key] = nil
        remoteNoteGeneration[key, default: 0] += 1
        let generation = remoteNoteGeneration[key]!
        let detacher = self.detacher
        let agent = terminal.remoteAgent
        // Recorded before anything is ended, so every read in between (and an
        // Intermission restart) still keeps this tab's join in the autosave.
        detached[key] = DetachedJoin(terminalID: key, tty: target.tty, join: join, agent: agent,
                                     name: session.tab.terminals.count == 1 && !session.tab.name.isEmpty ? session.tab.name : nil,
                                     joinPID: target.foreground, joinStart: target.processStart,
                                     changedAt: Date().timeIntervalSince1970)
        saveDetached()
        Task {
            let outcome = await detacher(target)
            switch outcome {
            case .done(let shell):
                detached[key]?.shell = shell
                detached[key]?.changedAt = Date().timeIntervalSince1970
                saveDetached()
                afterDetach?()
            case .failed(let note):
                detached[key] = nil
                saveDetached()
                showNote(note, key: key, generation: generation)
            }
            detaching.remove(key)
        }
    }

    // A joined tab's own Pause: exactly what Pause All does for that one tab, a
    // disconnect, never a wrap-up; not while Pause All runs.
    func canPauseRemote(_ session: PanelSession) -> Bool {
        !batchInProgress && queued[session.controlID] == nil && canDetach(session)
    }

    func pauseRemote(_ session: PanelSession) {
        guard canPauseRemote(session) else { return }
        // A Pause by the user, like a local one: the last Pause All's line ends.
        onUserAction?("prepare")
        detach(session)
    }

    // A detached tab's Resume: type its join back at that prompt.
    func canRejoin(_ session: PanelSession) -> Bool {
        guard session.present, let key = stableKey(session), let record = detached[key], record.shell != nil,
              let terminal = session.tab.terminals.first(where: { $0.id == key }), terminal.detached == true, record.matches(terminal),
              !remoteRestarts.contains(key), !detaching.contains(key) else { return false }
        return RemoteJoin.isSafeToType(record.join.command, rejoinCommands: rejoinCommands())
    }

    func rejoin(_ session: PanelSession) {
        guard canRejoin(session), let key = stableKey(session), let record = detached[key] else { return }
        // A Resume by the user: the last Pause All's line ends.
        onUserAction?("resume")
        remoteRestarts.insert(key)
        remoteNotes[key] = nil
        remoteNoteGeneration[key, default: 0] += 1
        let generation = remoteNoteGeneration[key]!
        let rejoiner = self.rejoiner
        Task {
            let outcome = await rejoiner(record)
            if case .failed(let note) = outcome { showNote(note, key: key, generation: generation) }
            else { detached[key] = nil; saveDetached() }
            remoteRestarts.remove(key)
        }
    }

    // Read with every inventory: a detached tab is shown as its paused join
    // while its shell is still the one left at the prompt; a record whose tab
    // closed, or whose shell ran something else, is dropped.
    func decorateDetached(_ inventory: Inventory) -> Inventory {
        guard !detached.isEmpty else { return inventory }
        let live = Dictionary(inventory.windows.flatMap { $0.tabs.flatMap(\.terminals) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var changed = false
        for (key, record) in detached where !remoteRestarts.contains(key) && !detaching.contains(key) {
            if Self.dropsDetached(record, live[key], running: inventory.running, readAt: inventory.capturedAt) {
                detached[key] = nil; changed = true
            }
        }
        if changed { saveDetached() }
        let windows = inventory.windows.map { window in
            GhosttyWindow(id: window.id, tabs: window.tabs.map { tab in
                // The tab keeps Ghostty's own title ("~"): a row's name is always what
                // its tab shows. The joined title rides along on the terminal for the
                // second line.
                GhosttyTab(id: tab.id, name: tab.name, terminals: tab.terminals.map { terminal in
                    guard let record = detached[terminal.id], terminal.remote == nil, terminal.provider == nil else { return terminal }
                    var shown = terminal
                    // The join stays this tab's, for the autosave and its row,
                    // while it is being disconnected and after.
                    shown.remote = record.join; shown.remoteAgent = record.agent
                    shown.detachedName = record.name
                    if !detaching.contains(terminal.id) { shown.detached = true }
                    return shown
                }, focusedTerminalID: tab.focusedTerminalID, nameOverride: tab.nameOverride)
            }, selectedTabID: window.selectedTabID)
        }
        var decorated = Inventory(running: inventory.running, windows: windows, capturedAt: inventory.capturedAt)
        decorated.claudeIdentityComplete = inventory.claudeIdentityComplete
        decorated.unresolvedTerminals = inventory.unresolvedTerminals
        decorated.installedClaudeVersion = inventory.installedClaudeVersion
        return decorated
    }

    // The one rule for when a read may drop a disconnected tab's record: the
    // read was captured after the record's last change, and it shows,
    // completely, something that isn't that tab's join or shell: the tab
    // gone, an agent in front, a different job (its own pid and start), or a
    // different shell. A stale read, or a partial one (no start or program),
    // never drops it; it only keeps Resume off until the shell is verified.
    nonisolated static func dropsDetached(_ record: DetachedJoin, _ terminal: Terminal?, running: Bool, readAt: TimeInterval?) -> Bool {
        guard let readAt, readAt > record.changedAt else { return false }
        guard let terminal else { return running }
        if terminal.provider != nil { return true }
        if record.isOriginalJoin(terminal) { return false }
        guard terminal.pid != nil, terminal.processStart != nil, terminal.tty != nil else { return false }
        // Another join: its own pid and start are enough.
        if terminal.remote != nil { return true }
        guard let command = terminal.processCommand else { return false }
        if record.shell != nil { return !record.matches(terminal) }
        return !Reconnect.shells.contains(Reconnect.shellName(command))
    }

    // Whether that tab is still the disconnected one, by the same rule; nil
    // when too little of it was read to tell.
    nonisolated static func holdsDetached(_ record: DetachedJoin, _ terminal: Terminal) -> Bool? {
        if dropsDetached(record, terminal, running: true, readAt: .infinity) { return false }
        return terminal.remote != nil || terminal.processKnown ? true : nil
    }

    private func saveDetached() {
        try? FileManager.default.createDirectory(at: operationDirectory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(detached) { try? data.write(to: detachedFile, options: .atomic) }
    }

    private func showNote(_ note: String, key: String, generation: Int) {
        remoteNotes[key] = note
        Task {
            try? await Task.sleep(nanoseconds: UInt64(Self.remoteNoteSeconds * 1_000_000_000))
            if remoteNoteGeneration[key] == generation, !remoteRestarts.contains(key), !detaching.contains(key) { remoteNotes[key] = nil }
        }
    }

    // In-flight work and its note are found by the tab's own terminal, so they stay on
    // the row when the tab turns back into a shell. A row for a tab joined to a session
    // elsewhere, as it is now or while Intermission disconnects, reconnects or holds it
    // paused. Its actions never fall back to a local pause, restart or resume.
    func isRemoteRow(_ session: PanelSession) -> Bool {
        if session.tab.provider != nil { return false }
        if session.tab.terminals.contains(where: { $0.remote != nil }) { return true }
        guard let key = stableKey(session) else { return false }
        return detached[key] != nil || detaching.contains(key) || remoteRestarts.contains(key)
    }

    func stableKey(_ session: PanelSession) -> String? {
        session.tab.terminals.first(where: { $0.remote != nil })?.id ?? session.tab.terminals.first?.id
    }

    // Resume All: the row's Resume on every tab that is paused in place, its shell still
    // there, after Pause All. Saves with no tab of their own are left alone: they belong
    // to closed tabs.
    func canResume(_ session: PanelSession) -> Bool {
        guard session.present, !session.saved, !busy.contains(session.controlID), queued[session.controlID] == nil,
              let operation = operations[session.controlID], operation.confirmedPaused,
              let conversation = operation.identity?.sessionID, !reserved.contains(conversation),
              let terminal = terminal(in: session.tab), terminal.provider == nil else { return false }
        return true
    }

    @discardableResult
    func resumeAll(_ sessions: [PanelSession], completion: (@MainActor () -> Void)? = nil) -> Int {
        onUserAction?("resume")
        // Detached joined tabs reconnect alongside the local resumes.
        let rejoins = sessions.filter { canRejoin($0) }
        for session in rejoins { rejoin(session) }
        return runBatch(.resume, sessions, completion: completion) { self.canResume($0) } + rejoins.count
    }

    // A restart (one tab or Restart Sessions) is under way: Pause All,
    // and its "Safe to quit", wait for it.
    var restartInProgress: Bool {
        (batchInProgress && batchKind == .restart)
            || busy.contains { operations[$0]?.isRestart == true } || !remoteRestarts.isEmpty
    }

    // Any tab joined to a session elsewhere (Claude, Codex or not known) can
    // be reconnected, when its recorded join is one Resume All would type.
    func remoteReconnect(_ session: PanelSession) -> Reconnect? {
        guard session.present, !session.saved, session.tab.provider == nil,
              let terminal = session.tab.terminals.first(where: { $0.remote != nil }), terminal.detached != true, let join = terminal.remote,
              let pid = terminal.pid, let tty = terminal.tty, let start = terminal.processStart,
              RemoteJoin.isSafeToType(join.command, rejoinCommands: rejoinCommands()) else { return nil }
        return Reconnect(terminalID: terminal.id, tty: tty, foreground: pid, command: join.command, processStart: start, host: join.host)
    }

    // By tab: each joined tab reconnects on its own.
    func remoteRestartKey(_ session: PanelSession) -> String? { remoteReconnect(session)?.terminalID }

    func canRestartRemote(_ session: PanelSession) -> Bool {
        guard !(batchInProgress && batchKind != .restart), !busy.contains(session.controlID),
              queued[session.controlID] == nil, let key = remoteRestartKey(session) else { return false }
        return !remoteRestarts.contains(key) && !detaching.contains(key)
    }

    func isRestartingRemote(_ session: PanelSession) -> Bool {
        stableKey(session).map(remoteRestarts.contains) ?? false
    }

    func isDetaching(_ session: PanelSession) -> Bool {
        stableKey(session).map(detaching.contains) ?? false
    }

    func remoteNote(_ session: PanelSession) -> String? {
        stableKey(session).flatMap { remoteNotes[$0] }
    }

    // Never repeated by itself: a restart whose outcome is unknown is left for the user
    // to check.
    func restartRemote(_ session: PanelSession) {
        guard canRestartRemote(session), let target = remoteReconnect(session), let key = remoteRestartKey(session),
              !remoteRestarts.contains(key) else { return }
        remoteRestarts.insert(key)
        remoteNotes[key] = nil
        // Each restart owns its note: an older restart's fade never clears a newer one,
        // even with the same words.
        remoteNoteGeneration[key, default: 0] += 1
        let generation = remoteNoteGeneration[key]!
        let reconnector = self.reconnector
        Task {
            let outcome = await reconnector(target)
            // The note is about that one reconnect, so it fades.
            if case .failed(let note) = outcome { showNote(note, key: key, generation: generation) }
            remoteRestarts.remove(key)
        }
    }

    static var remoteNoteSeconds: Double = 300
    private var remoteNoteGeneration: [String: Int] = [:]


    // Restart All: every eligible Claude tab starts at the click and restarts on its own
    // as soon as its conversation is idle, all in parallel. A tab still working (a
    // reply, a background agent) holds up nobody else.
    @discardableResult
    func restartAll(_ sessions: [PanelSession], completion: (@MainActor () -> Void)? = nil) -> Int {
        guard !batchInProgress else { return 0 }
        var seen = Set<String>()
        var remoteKeys = Set<String>()
        // One request per remote target, however many tabs are joined to it.
        let targets = sessions.filter { session in
            guard seen.insert(session.controlID).inserted else { return false }
            if canRestart(session) { return true }
            guard canRestartRemote(session), let key = remoteRestartKey(session) else { return false }
            return remoteKeys.insert(key).inserted
        }
        guard !targets.isEmpty else { completion?(); return 0 }
        let remote = Set(targets.filter { canRestartRemote($0) }.map(\.controlID))
        batchInProgress = true
        batchKind = .restart
        queued = Dictionary(uniqueKeysWithValues: targets.map { ($0.controlID, $0.tab.displayName) })
        for target in targets {
            if remote.contains(target.controlID) {
                queued.removeValue(forKey: target.controlID)
                restartRemote(target)
            } else { startRestart(target) }
        }
        Task {
            while targets.contains(where: { busy.contains($0.controlID) }) || !remoteKeys.isDisjoint(with: remoteRestarts) {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            batchInProgress = false
            completion?()
        }
        return targets.count
    }

    private func startRestart(_ target: PanelSession) {
        guard queued.removeValue(forKey: target.controlID) != nil, let terminal = terminal(in: target.tab) else { return }
        // The helper checks this exact conversation again before anything.
        run("restart", surface: target.controlID, name: target.tab.displayName,
            expectedSessionID: terminal.sessionID, terminalID: terminal.id)
    }

    private func runBatch(_ kind: BatchKind, _ sessions: [PanelSession], completion: (@MainActor () -> Void)?,
                          eligible: (PanelSession) -> Bool) -> Int {
        guard !batchInProgress else { return 0 }
        var seen = Set<String>()
        let targets = sessions.filter { eligible($0) && seen.insert($0.controlID).inserted }
        guard !targets.isEmpty else { completion?(); return 0 }
        batchInProgress = true
        batchKind = kind
        queued = Dictionary(uniqueKeysWithValues: targets.map { ($0.controlID, $0.tab.displayName) })
        Task {
            for target in targets {
                while !busy.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
                guard queued.removeValue(forKey: target.controlID) != nil else { continue }
                guard let terminal = terminal(in: target.tab) else { continue }
                if kind == .resume {
                    // As the row's Resume: the saved conversation, in its shell.
                    run("resume", surface: target.controlID, name: target.tab.displayName)
                } else {
                    // The helper checks this exact conversation again at execution.
                    run("prepare", surface: target.controlID, name: target.tab.displayName,
                        expectedSessionID: terminal.sessionID, terminalID: terminal.id)
                }
                while busy.contains(target.controlID) { try? await Task.sleep(nanoseconds: 100_000_000) }
            }
            batchInProgress = false
            completion?()
        }
        return targets.count
    }

    func cancel(_ surface: String) {
        if queued.removeValue(forKey: surface) != nil { return }
        guard busy.contains(surface), !cancelling.contains(surface),
              let snapshot = operations[surface], snapshot.canCancel,
              let requestID = snapshot.requestID, let interpreter,
              let script = helperURL else { return }
        cancelling.insert(surface)
        let dataDirectory = operationDirectory.deletingLastPathComponent().path
        Task {
            // A separate cooperative request, never a signal to the user's agent.
            // The helper serializes acceptance against the start of normal exit.
            let accepted = await Task.detached {
                let child = Process()
                child.executableURL = interpreter
                child.arguments = [script.path, "cancel", surface, "--request-id", requestID]
                child.environment = ProcessInfo.processInfo.environment.merging(["INTERMISSION_DATA_DIR": dataDirectory]) { _, new in new }
                child.standardOutput = FileHandle.nullDevice
                child.standardError = FileHandle.nullDevice
                do { try child.run(); child.waitUntilExit(); return child.terminationStatus == 0 }
                catch { return false }
            }.value
            guard accepted else { self.cancelling.remove(surface); return }
            // The monitor can finish with a blocker just as cancellation is
            // accepted. Once it releases the operation lock, consume the same
            // request's cancel marker through retry (identity check, no resend).
            while self.busy.contains(surface) { try? await Task.sleep(nanoseconds: 50_000_000) }
            if let current = self.operations[surface], current.requestID == requestID,
               current.canCancel {
                self.run("retry", surface: surface, name: current.name ?? "Session")
            }
        }
    }

    // Told when the user starts a Resume or a single Pause, so Pause All's outcome line
    // can end.
    var onUserAction: ((String) -> Void)?

    func run(_ requestedAction: String, surface: String, name: String, expectedSessionID: String? = nil, terminalID: String? = nil) {
        AppLog.write("\(requestedAction) \(name) [\(surface.prefix(8))]: asked")
        if ["resume", "prepare"].contains(requestedAction), !batchInProgress { onUserAction?(requestedAction) }
        guard !busy.contains(surface), queued[surface] == nil else { return }
        if requestedAction != "dismiss", let conversation = operations[surface]?.identity?.sessionID ?? expectedSessionID,
           reserved.contains(conversation) {
            preflightErrors[surface] = "Restore All is opening this session."
            return
        }
        if let expectedSessionID { expectedSessions[surface] = expectedSessionID }
        if let terminalID { targetTerminals[surface] = terminalID }
        let action: String
        if requestedAction == "retry", let previousAction = retryActions[surface] { action = previousAction }
        else if requestedAction == "retry", preflightErrors[surface] != nil,
                operations[surface] == nil || operations[surface]?.phase == "running" || operations[surface]?.confirmedPaused == true {
            action = startActions[surface] == "restart" ? "restart" : "prepare"
        }
        else { action = requestedAction }
        if action == "prepare" || action == "restart" { startActions[surface] = action }
        preflightErrors.removeValue(forKey: surface)
        if action == "dismiss" { clearStatus(surface); return }
        busy.insert(surface)
        if action == "restart" {
            let target = targetTerminals[surface] ?? operations[surface]?.currentTerminalID
            operations[surface] = PauseSnapshot(surfaceID: surface, phase: "preparing", activities: [], summary: "", detail: "Waiting to restart…",
                                                name: name, identity: operations[surface]?.identity, terminalID: target, restart: true)
        } else if operations[surface] == nil || action == "prepare" {
            let target = targetTerminals[surface] ?? operations[surface]?.currentTerminalID
            operations[surface] = PauseSnapshot(surfaceID: surface, phase: "preparing", activities: [], summary: "", detail: "Getting ready…", name: name, terminalID: target)
        } else if action == "resume", var snapshot = operations[surface] {
            snapshot.phase = "resuming"
            snapshot.retryStage = "resume"
            snapshot.detail = "Checking the saved session and its tab…"
            operations[surface] = snapshot
        } else if action == "retry", var snapshot = operations[surface] {
            snapshot.phase = snapshot.retryStage == "resume" ? "resuming" : "preparing"
            snapshot.detail = "Checking the session before continuing…"
            operations[surface] = snapshot
        }
        discards.removeValue(forKey: surface)
        Task {
            let interpreter: URL?
            if let cached = self.interpreter { interpreter = cached }
            else { interpreter = await Task.detached { PythonRuntime.find() }.value }
            guard let interpreter else {
                self.busy.remove(surface)
                if self.operations[surface] == nil {
                    self.operations[surface] = PauseSnapshot(surfaceID: surface, phase: "attention", activities: [], summary: "", detail: "", name: name)
                }
                self.retryActions[surface] = action
                self.fail(surface, "Intermission needs Python 3.9 or newer, and couldn’t find it. Nothing was changed.")
                return
            }
            self.interpreter = interpreter
            self.launch(action, surface: surface, name: name, interpreter: interpreter)
        }
    }

    func keepResumePoint(_ surface: String) { discards.removeValue(forKey: surface) }
    func discardResumePoint(_ surface: String) { clearStatus(surface, confirmed: true) }

    private func clearStatus(_ surface: String, confirmed: Bool = false) {
        guard operations[surface]?.canClear == true, !busy.contains(surface) else { return }
        let directory = operationDirectory
        let path = directory.appendingPathComponent(surface + ".json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let descriptor = Darwin.open(directory.appendingPathComponent(surface + ".lock").path, O_CREAT | O_RDWR, 0o600)
            guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
            defer { Darwin.close(descriptor) }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                fail(surface, "This is still under way. Wait for it to finish.")
                return
            }
            defer { flock(descriptor, LOCK_UN) }
            let savedData = try? Data(contentsOf: path)
            let saved = savedData.flatMap { try? JSONDecoder().decode(PauseSnapshot.self, from: $0) }
            guard saved?.canClear != false else {
                fail(surface, "This changed meanwhile. Open the tab to check it.")
                return
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let memoryData = operations[surface].flatMap { try? encoder.encode($0) }
            // A transient native failure can be attention in memory while disk
            // still holds a valid paused resume point. Protect either version.
            if operations[surface]?.needsDiscardConfirmation == true || saved?.needsDiscardConfirmation == true {
                let identity = saved?.identity ?? operations[surface]?.identity
                guard confirmed, let confirmation = discards[surface],
                      confirmation.savedData == savedData, confirmation.memoryData == memoryData else {
                    discards[surface] = DiscardConfirmation(identity: identity, savedData: savedData, memoryData: memoryData)
                    return
                }
            }
            if FileManager.default.fileExists(atPath: path.path) {
                let history = operationDirectory.deletingLastPathComponent().appendingPathComponent("history")
                try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: path, to: history.appendingPathComponent(surface + "-" + UUID().uuidString + ".json"))
            }
            operations.removeValue(forKey: surface)
            discards.removeValue(forKey: surface)
            retryActions.removeValue(forKey: surface)
            expectedSessions.removeValue(forKey: surface)
            targetTerminals.removeValue(forKey: surface)
            preflightErrors.removeValue(forKey: surface)

        } catch { fail(surface, "This couldn’t be cleared. No session was changed.") }
    }

    private func launch(_ action: String, surface: String, name: String, interpreter: URL) {
        guard let script = helperURL else {
            busy.remove(surface)
            retryActions[surface] = action
            fail(surface, "Part of Intermission is missing; install it again. Nothing was changed.")
            return
        }
        let child = Process()
        let output = Pipe()
        child.executableURL = interpreter
        child.arguments = [script.path, action, surface]
        if action == "prepare" || action == "restart", let expected = expectedSessions[surface] {
            child.arguments! += ["--expected-session", expected]
        }
        if action == "prepare" || action == "restart", let target = targetTerminals[surface] { child.arguments! += ["--terminal", target] }
        child.environment = ProcessInfo.processInfo.environment.merging(["INTERMISSION_DATA_DIR": operationDirectory.deletingLastPathComponent().path]) { _, new in new }
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        if operations[surface] == nil || action == "prepare" {
            let target = targetTerminals[surface] ?? operations[surface]?.currentTerminalID
            operations[surface] = PauseSnapshot(surfaceID: surface, phase: "preparing", activities: [], summary: "", detail: "Checking the tab…", name: name, terminalID: target)
        }
        do { try child.run() }
        catch {
            self.interpreter = nil
            busy.remove(surface)
            retryActions[surface] = action
            fail(surface, "Part of Intermission couldn’t start. Nothing was changed.")
            return
        }
        retryActions.removeValue(forKey: surface)
        busy.insert(surface)
        workers[surface] = child
        DispatchQueue.global(qos: .utility).async {
            var pending = Data()
            while true {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let newline = pending.firstIndex(of: 10) {
                    let line = Data(pending[..<newline])
                    pending.removeSubrange(...newline)
                    if let snapshot = try? JSONDecoder().decode(PauseSnapshot.self, from: line), snapshot.surfaceID == surface {
                        DispatchQueue.main.async {
                            self.receive(snapshot)
                        }
                    } else if let payload = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                              let error = payload["error"] as? String {
                        if payload["preflight"] as? Bool == true {
                            let previous = (payload["previous"] as? [String: Any]).flatMap { value in
                                (try? JSONSerialization.data(withJSONObject: value)).flatMap { try? JSONDecoder().decode(PauseSnapshot.self, from: $0) }
                            }
                            DispatchQueue.main.async {
                                self.operations[surface] = previous
                                self.preflightErrors[surface] = error
                                AppLog.write("\(name) [\(surface.prefix(8))]: refused: \(error)")
                            }
                        } else {
                            DispatchQueue.main.async { self.fail(surface, error) }
                        }
                    }
                }
            }
            child.waitUntilExit()
            DispatchQueue.main.async {
                self.busy.remove(surface)
                self.cancelling.remove(surface)
                self.workers.removeValue(forKey: surface)
                if let phase = self.operations[surface]?.phase, ["preparing", "ready", "stopping", "resuming"].contains(phase) {
                    self.fail(surface, "This ended without a clear result. Open the tab to check it.")
                }
            }
        }
    }

    func receive(_ snapshot: PauseSnapshot) {
        let before = operations[snapshot.surfaceID]
        if before?.phase != snapshot.phase || before?.detail != snapshot.detail {
            AppLog.write("\(snapshot.isRestart ? "restart" : "pause") \(snapshot.name ?? snapshot.surfaceID) [\(snapshot.surfaceID.prefix(8))]: \(snapshot.phase) — \(snapshot.detail)"
                         + (snapshot.notice.map { " (\($0))" } ?? ""))
        }
        if snapshot.phase == "cleared" { operations.removeValue(forKey: snapshot.surfaceID) }
        else { operations[snapshot.surfaceID] = snapshot }
    }

    private func fail(_ surface: String, _ detail: String) {
        guard var value = operations[surface] else { return }
        value.phase = "attention"
        value.detail = detail
        operations[surface] = value
    }

}

extension PauseCoordinator: ConversationReserving {
    // Reserves each conversation with no pause or resume under way; returns
    // those that have one, which Restore then leaves alone.
    func reserve(_ conversations: Set<String>) -> Set<String> {
        // A pause just started has no identity on its operation yet; the
        // conversation it was asked for is kept in expectedSessions, and a
        // queued or new row's key is its conversation ID.
        var active = Set(operations.values.filter { operation in
            busy.contains(operation.surfaceID) || queued[operation.surfaceID] != nil
                || ["preparing", "ready", "stopping", "resuming"].contains(operation.phase)
        }.compactMap { $0.identity?.sessionID })
        for surface in busy.union(queued.keys) {
            active.insert(surface)
            if let expected = expectedSessions[surface] { active.insert(expected) }
            if let id = operations[surface]?.identity?.sessionID { active.insert(id) }
        }
        let conflicts = conversations.intersection(active)
        reserved.formUnion(conversations.subtracting(conflicts))
        return conflicts
    }

    func release(_ conversations: Set<String>) { reserved.subtract(conversations) }

    // Every saved conversation and disconnected join; which of them are still
    // in an open tab is checked against what Ghostty shows.
    var savedInPlace: SavedInPlace { SavedInPlace(operations: Array(operations.values), detached: Array(detached.values)) }
}


// A joined tab's Restart: end the join running in that one tab, wait for its shell's
// prompt, and type the same recorded join again. Pause All does the first half only
// (detach), and the tab's Resume the second. Nothing is sent to the far side, and
// nothing outside that tab is ever signalled.
enum ReconnectOutcome: Equatable, Sendable { case done, failed(String) }
// The shell left at the prompt, as identified when the join ended: its pid,
// start time and program, so nothing is ever typed into anything else.
struct ShellIdentity: Codable, Equatable, Sendable { let pid: Int32; let start: String; let name: String }
enum DetachOutcome: Equatable, Sendable { case done(ShellIdentity), failed(String) }

struct Reconnect: Equatable, Sendable {
    let terminalID: String
    let tty: String
    let foreground: Int32
    let command: String
    // The join's own process start, as read with the tab: a reused pid is never taken
    // for it.
    var processStart: String? = nil
    // The machine it joins, when known: asked to let its own client go.
    var host: String? = nil

    struct Row: Equatable { let pid: Int32, ppid: Int32, pgid: Int32; let stat: String, start: String, tty: String, args: String }

    static let unclear = "Couldn’t tell which program to end in that tab, so nothing was changed."
    static let stuck = "Couldn’t end the old connection in that tab."
    static let noPrompt = "That tab didn’t come back to its prompt, so nothing was typed."
    static let notTyped = "Couldn’t reconnect that tab."
    static let unconfirmed = "Reconnect didn’t confirm; check that tab."

    static func shortTTY(_ tty: String) -> String { tty.hasPrefix("/dev/") ? String(tty.dropFirst(5)) : tty }
    static func sameStart(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return a.split(separator: " ") == b.split(separator: " ")
    }
    static let shells: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh"]
    // "-/bin/zsh", "-zsh", "/bin/zsh" → "zsh".
    static func shellName(_ word: String) -> String {
        RemoteJoin.name(word.trimmingCharacters(in: CharacterSet(charactersIn: "-")))
    }
    static func identity(of row: Row) -> ShellIdentity? {
        guard let first = row.args.split(separator: " ").first, shells.contains(shellName(String(first))) else { return nil }
        return ShellIdentity(pid: row.pid, start: row.start, name: shellName(String(first)))
    }
    // That exact shell, still in front on this terminal.
    static func atPrompt(_ rows: [Row], shell: ShellIdentity, tty: String) -> Bool {
        guard let row = rows.first(where: { $0.pid == shell.pid }), row.tty == shortTTY(tty), row.stat.contains("+"),
              sameStart(row.start, shell.start), identity(of: row)?.name == shell.name else { return false }
        return true
    }

    // `ps -A -o pid=,ppid=,pgid=,stat=,lstart=,tty=,args=` (lstart is five words).
    static func parse(_ output: String) -> [Row] {
        output.split(separator: "\n").compactMap { line in
            let f = line.split(maxSplits: 10, whereSeparator: { $0 == " " || $0 == "\t" })
            guard f.count >= 10, let pid = Int32(f[0]), let ppid = Int32(f[1]), let pgid = Int32(f[2]) else { return nil }
            return Row(pid: pid, ppid: ppid, pgid: pgid, stat: String(f[3]), start: f[4...8].joined(separator: " "),
                       tty: String(f[9]), args: f.count > 10 ? f[10].trimmingCharacters(in: .whitespaces) : "")
        }
    }

    // The running program is the recorded join: the same words, or the same words run by
    // a shell (a script such as hop), or the same program by another path.
    static func runs(_ args: String, _ command: String) -> Bool {
        let a = args.split(separator: " ").map(String.init), c = command.split(separator: " ").map(String.init)
        guard !a.isEmpty, !c.isEmpty else { return false }
        if a == c { return true }
        if a.count == c.count + 1, shells.contains(RemoteJoin.name(a[0])), Array(a.dropFirst()) == c { return true }
        return RemoteJoin.name(a[0]) == RemoteJoin.name(c[0]) && Array(a.dropFirst()) == Array(c.dropFirst())
    }

    // Which process group to end: the tab's foreground job, only when it is
    // still the very join read with the tab (same pid, start time and
    // program), leads its own group, every member is on this tab's terminal,
    // and its parent is the tab's own shell, in another group. Anything else:
    // nothing.
    static func plan(_ rows: [Row], target: Reconnect) -> (group: Int32, shell: Int32)? {
        let t = shortTTY(target.tty)
        guard let leader = rows.first(where: { $0.pid == target.foreground }), leader.tty == t, leader.pgid == leader.pid,
              leader.stat.contains("+"), sameStart(leader.start, target.processStart), runs(leader.args, target.command),
              let shell = rows.first(where: { $0.pid == leader.ppid }), shell.tty == t, shell.pgid != leader.pgid,
              identity(of: shell) != nil,
              rows.filter({ $0.pgid == leader.pgid }).allSatisfy({ $0.tty == t }) else { return nil }
        return (leader.pgid, shell.pid)
    }

    // Before escalating: the group is still that join's (its leader, if still
    // there, has the same start) and still only on this terminal.
    static func stillOurs(_ rows: [Row], group: Int32, target: Reconnect) -> Bool {
        let t = shortTTY(target.tty)
        let members = rows.filter { $0.pgid == group }
        if let leader = rows.first(where: { $0.pid == group }), !sameStart(leader.start, target.processStart) { return false }
        return members.allSatisfy { $0.tty == t }
    }

    static func processes() -> [Row] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-A", "-ww", "-o", "pid=,ppid=,pgid=,stat=,lstart=,tty=,args="]
        // The same clock and words as the tab read's start times (UTC, C), or
        // no start would ever match.
        process.environment = ProcessInfo.processInfo.environment.merging(["TZ": "UTC", "LC_ALL": "C"]) { _, new in new }
        let pipe = Pipe(); process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parse(String(decoding: data, as: UTF8.self))
    }

    static func groupAlive(_ group: Int32) -> Bool { kill(-group, 0) == 0 || errno == EPERM }

    static func waitFor(_ seconds: Double, _ check: () -> Bool) async -> Bool {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            if check() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return check()
    }

    // End the join in that tab and wait for its shell's prompt. Gracefully first: the
    // host is asked to detach this tab's own tmux client, which turns the terminal's
    // modes (mouse reporting and the rest) back off on its way out, and the join ends by
    // itself. Only if it hasn't within a few seconds is it ended here, and then the
    // tab's modes are turned off directly.
    static func detach(_ target: Reconnect,
                       askHost: (Reconnect, [Row], Int32) async -> Bool = { await askHostToDetach($0, $1, group: $2) },
                       resetModes: (String) -> Void = { resetTerminalModes(tty: $0) },
                       graceSeconds: Double = 4) async -> DetachOutcome {
        let rows = processes()
        guard let (group, shellPID) = plan(rows, target: target),
              let shellRow = rows.first(where: { $0.pid == shellPID }), let shell = identity(of: shellRow) else { return .failed(unclear) }
        let path = await endJoin(
            askHost: { await askHost(target, rows, group) },
            exitedByItself: { await waitFor(graceSeconds) { !groupAlive(group) } },
            terminate: {
                // The whole job, wrapper and ssh together, so the wrapper can't
                // rejoin on its own after its ssh ends: TERM, then KILL after
                // two seconds, only if the group is still that join's.
                guard stillOurs(processes(), group: group, target: target) else { return false }
                kill(-group, SIGTERM)
                if await waitFor(2, { !groupAlive(group) }) { return true }
                guard stillOurs(processes(), group: group, target: target) else { return false }
                kill(-group, SIGKILL)
                return await waitFor(2, { !groupAlive(group) })
            },
        )
        if path == .stuck { return .failed(stuck) }
        guard await waitFor(5, { atPrompt(processes(), shell: shell, tty: target.tty) }) else { return .failed(noPrompt) }
        // Ended here: the modes are reset only once that very shell is back in front,
        // checked again right before writing, so a program that took the tab meanwhile
        // is never touched.
        if path == .ended { resetIfAtPrompt(processes(), shell: shell, tty: target.tty) { resetModes(target.tty) } }
        return .done(shell)
    }

    enum EndPath: Equatable { case graceful, ended, stuck }

    // The order of ending a join: the host's graceful detach when it can,
    // else ending it here (the caller then turns the tab's modes off).
    static func endJoin(askHost: () async -> Bool, exitedByItself: () async -> Bool,
                        terminate: () async -> Bool) async -> EndPath {
        if await askHost(), await exitedByItself() { return .graceful }
        guard await terminate() else { return .stuck }
        return .ended
    }

    // Reset only when the tab's own shell is in front at its prompt now.
    @discardableResult
    static func resetIfAtPrompt(_ rows: [Row], shell: ShellIdentity, tty: String, reset: () -> Void) -> Bool {
        guard atPrompt(rows, shell: shell, tty: tty) else { return false }
        reset()
        return true
    }

    // What a full-screen program such as tmux turns on and its own exit turns
    // off: mouse reporting (all encodings), focus events, bracketed paste,
    // the alternate screen, application cursor keys and keypad; and the
    // cursor shown. Written to the terminal as output, never typed into it.
    static let modeReset = "\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1005l\u{1B}[?1006l\u{1B}[?1015l"
        + "\u{1B}[?1004l\u{1B}[?2004l\u{1B}[?1049l\u{1B}[?1l\u{1B}>\u{1B}[?25h"

    static func resetTerminalModes(tty: String) {
        guard tty.hasPrefix("/dev/tty") else { return }
        let fd = open(tty, O_WRONLY | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let bytes = Array(modeReset.utf8)
        _ = bytes.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
    }

    // A link-local IPv6 address carries its interface in the second group
    // (fe80:f::…), which differs between machines; compared without it.
    static func normalizedEndpoint(_ text: String) -> String {
        text.replacingOccurrences(of: #"fe80:[0-9A-Fa-f]*::"#, with: "fe80::", options: .regularExpression)
    }

    // The local ssh's one connection, as the host's sshd sees it: its own
    // end first ("[server]:22->[client]:54321"), both ends compared. Nil
    // unless the ssh has exactly one established connection.
    static func hostView(lsof output: String) -> String? {
        let lines = output.split(separator: "\n").filter { $0.hasPrefix("n") && $0.contains("->") }
        guard lines.count == 1 else { return nil }
        let ends = lines[0].dropFirst().components(separatedBy: "->")
        guard ends.count == 2 else { return nil }
        let view = normalizedEndpoint(ends[1]) + "->" + normalizedEndpoint(ends[0])
        // Only address characters: it is passed to the host's shell, quoted.
        guard view.range(of: #"^[0-9A-Fa-f.:\[\]]+->[0-9A-Fa-f.:\[\]]+$"#, options: .regularExpression) != nil else { return nil }
        return view
    }

    // Run on the host with `sh -s -- 'CONNECTION' [dry]`: the one sshd serving exactly
    // that connection (both ends), then the one tmux client (any socket, as the agent
    // probe reads them) descended from it, and only then a detach. Anything else (no
    // sshd, two, no client, two clients sharing the connection) is refused with nothing
    // changed, and the tab is ended locally instead.
    static let hostDetachScript = #"""
    want=$1; dry=$2
    norm() { sed -E 's/fe80:[0-9a-fA-F]*::/fe80::/g'; }
    sshds=$(lsof -nP -iTCP -sTCP:ESTABLISHED -Fpcn 2>/dev/null | norm | awk -v w="n$want" '/^p/{pid=substr($0,2); cmd=""} /^c/{cmd=substr($0,2)} /^n/{ if ($0 == w && cmd ~ /^sshd/) print pid }' | sort -u)
    [ "$(printf '%s\n' "$sshds" | grep -c .)" = 1 ] || { echo "refused: sshd"; exit 0; }
    t=; for c in "$INTERMISSION_TMUX" /opt/homebrew/bin/tmux /usr/local/bin/tmux "$(command -v tmux 2>/dev/null)"; do
      [ -n "$c" ] && [ -x "$c" ] && { t=$c; break; }; done
    [ -n "$t" ] || { echo "refused: no tmux"; exit 0; }
    found=$(
      seen=
      for d in "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)" "/tmp/tmux-$(id -u)" "/private/tmp/tmux-$(id -u)"; do
        r=$(cd "$d" 2>/dev/null && pwd -P) || continue
        case " $seen " in (*" $r "*) continue;; esac
        seen="$seen $r"
        for s in "$r"/*; do [ -S "$s" ] || continue
          "$t" -S "$s" list-clients -F '#{client_pid} #{client_tty}' 2>/dev/null | while read cpid ctty; do
            p=$cpid; n=0
            while [ -n "$p" ] && [ "$p" -gt 1 ] && [ $n -lt 12 ]; do
              [ "$p" = "$sshds" ] && { echo "$s $ctty"; break; }
              p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' '); n=$((n+1))
            done
          done
        done
      done)
    count=$(printf '%s\n' "$found" | grep -c .)
    [ "$count" = 1 ] || { echo "refused: $count clients"; exit 0; }
    s=${found%% *}; ctty=${found#* }
    echo "client $ctty"
    [ "$dry" = dry ] || "$t" -S "$s" detach-client -t "$ctty"
    """#

    // True when the host said it detached this tab's client.
    static func askHostToDetach(_ target: Reconnect, _ rows: [Row], group: Int32) async -> Bool {
        guard let host = target.host, RemoteJoin.isPlain(host), !host.hasPrefix("-"),
              let ssh = rows.first(where: { $0.pgid == group && RemoteJoin.name(String($0.args.split(separator: " ").first ?? "")) == "ssh" }),
              let lsof = RemoteAgentCache.run("/usr/sbin/lsof", ["-nP", "-a", "-p", String(ssh.pid), "-iTCP", "-sTCP:ESTABLISHED", "-Fn"],
                                              input: Data(), timeout: 5),
              let view = hostView(lsof: lsof) else { return false }
        let answer = RemoteAgentCache.run("/usr/bin/ssh", ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "LogLevel=ERROR",
                                                           "--", host, "sh", "-s", "--", "'" + view + "'"],
                                          input: Data(hostDetachScript.utf8), timeout: 10) ?? ""
        return answer.contains("client ")
    }

    // Type the recorded join at that shell's prompt and wait for it in front.
    static let otherPrompt = "That tab isn’t at the same prompt any more, so nothing was typed."
    static func rejoin(terminalID: String, tty: String, shell: ShellIdentity, command: String) async -> ReconnectOutcome {
        // Only into that very shell: same pid, start, program and terminal.
        guard atPrompt(processes(), shell: shell, tty: tty) else { return .failed(otherPrompt) }
        let source = """
        on run argv
        with timeout of 8 seconds
        tell application id "com.mitchellh.ghostty"
        set targetTerminal to first terminal whose id is (item 1 of argv)
        if pid of targetTerminal is not (item 3 of argv as integer) then error "Something else is running in this tab now."
        input text (item 2 of argv) to targetTerminal
        send key "enter" to targetTerminal
        end tell
        end timeout
        end run
        """
        let typing = Process()
        typing.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        typing.arguments = ["-e", source, terminalID, command, String(shell.pid)]
        typing.standardOutput = FileHandle.nullDevice; typing.standardError = FileHandle.nullDevice
        guard (try? typing.run()) != nil else { return .failed(notTyped) }
        typing.waitUntilExit()
        guard typing.terminationStatus == 0 else { return .failed(notTyped) }
        let t = shortTTY(tty)
        let joined = await waitFor(20) {
            processes().contains { $0.tty == t && $0.pid != shell.pid && $0.stat.contains("+") }
        }
        return joined ? .done : .failed(unconfirmed)
    }

    static func run(_ target: Reconnect) async -> ReconnectOutcome {
        switch await detach(target) {
        case .failed(let note): return .failed(note)
        case .done(let shell): return await rejoin(terminalID: target.terminalID, tty: target.tty, shell: shell, command: target.command)
        }
    }
}

// A joined tab Pause All disconnected: the shell left at its prompt and the join to type
// there on Resume. Records written before a field existed still read back: every field
// after the first three is optional on disk, so one old record never makes the whole
// saved list unreadable.
extension DetachedJoin {
    private enum CodingKeys: String, CodingKey { case terminalID, tty, shell, join, agent, name, joinPID, joinStart, changedAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        terminalID = try c.decode(String.self, forKey: .terminalID)
        tty = try c.decode(String.self, forKey: .tty)
        join = try c.decode(RemoteJoin.self, forKey: .join)
        shell = try c.decodeIfPresent(ShellIdentity.self, forKey: .shell)
        agent = try c.decodeIfPresent(AgentProvider.self, forKey: .agent)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        joinPID = try c.decodeIfPresent(Int32.self, forKey: .joinPID)
        joinStart = try c.decodeIfPresent(String.self, forKey: .joinStart)
        changedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .changedAt) ?? 0
    }
}

struct DetachedJoin: Codable, Equatable {
    let terminalID: String
    let tty: String
    // Nil while the disconnect is still under way (or Intermission stopped
    // in the middle of one): the join is kept for the autosave, but nothing
    // is ever typed without a known shell.
    var shell: ShellIdentity? = nil
    let join: RemoteJoin
    var agent: AgentProvider? = nil
    // The tab's title while joined ("✳ mobile on devbox"). Once disconnected Ghostty shows
    // the local shell's ("~"), and so does the row; this one goes on its second line and
    // into the save.
    var name: String? = nil
    // The join being ended (its pid and start), so a restart mid-disconnect can tell
    // that same join still exiting from a different one.
    var joinPID: Int32? = nil
    var joinStart: String? = nil
    // When this record last changed (made, or its shell verified). Only a read captured
    // after it may resolve or drop it: stale reads, whatever their shape, never do.
    var changedAt: TimeInterval = 0

    func isOriginalJoin(_ terminal: Terminal) -> Bool {
        guard let joinPID, terminal.pid == joinPID else { return false }
        return Reconnect.sameStart(terminal.processStart, joinStart)
    }

    // The tab as read now is that shell, at its prompt.
    func matches(_ terminal: Terminal) -> Bool {
        guard let shell, terminal.pid == shell.pid, Reconnect.sameStart(terminal.processStart, shell.start),
              let command = terminal.processCommand, Reconnect.shellName(command) == shell.name,
              let tty = terminal.tty, Reconnect.shortTTY(tty) == Reconnect.shortTTY(self.tty) else { return false }
        return true
    }
}
