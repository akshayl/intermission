import AppKit
import SwiftUI

// The window's narrowest: room for the toolbar's outcome line and both buttons; the rows
// were designed for 440.
let sessionWindowMinWidth: CGFloat = 560

struct PanelSession: Identifiable {
    let window: GhosttyWindow
    let tab: GhosttyTab
    var present = true
    var operationID: String? = nil
    var saved = false
    var id: String { saved ? "saved/" + controlID : tab.terminals.first?.id ?? (window.id + "/" + tab.id) }
    var controlID: String { operationID ?? tab.terminals.first?.sessionID ?? ("terminal/" + (tab.terminals.first?.id ?? (window.id + "/" + tab.id))) }
}

// What the user reads is Save and Restore everywhere; the code, and records on disk,
// keep their older words, pause and resume.
enum SessionRowAction: Equatable {
    case pause, resume, retry, cancel, restart
    var iconAlone: Bool { self == .pause || self == .resume || self == .restart }
    var title: String {
        switch self {
        case .pause: return "Save"
        case .resume: return "Restore"
        case .retry: return "Try Again"
        case .cancel: return "Cancel"
        case .restart: return "Restart"
        }
    }
    var symbol: String {
        switch self {
        case .pause: return "tray.and.arrow.down"
        case .resume: return "tray.and.arrow.up"
        case .retry: return "arrow.clockwise"
        case .cancel: return "xmark"
        case .restart: return "arrow.triangle.2.circlepath"
        }
    }
}

// Pause All, Resume All and Restart All are the menu's primary actions, solid blue; each
// row's Pause or Resume is a small grey button, so the rows don't compete with them.
struct ActionButtonStyling: ViewModifier {
    // Row buttons standard size and grey; the three All buttons large: Pause All /
    // Resume All and Saved Tabs' Resume All solid blue, Restart All grey.
    enum Role { case row, header, allGrey, restore }
    var role: Role = .row
    func body(content: Content) -> some View {
        switch role {
        // Standard height: small is 16 pt in the app, under the Mac's 20 pt minimum, and
        // the icons touched its edges.
        case .row: content.buttonStyle(.bordered).controlSize(.regular)
        case .allGrey: content.buttonStyle(.bordered).controlSize(.large)
        case .header, .restore: content.buttonStyle(.borderedProminent).controlSize(.large)
        }
    }
}

struct SessionRowPresentation {
    let status: SessionStatus?
    let action: SessionRowAction?
    let manuallyResumed: Bool
    let showsSavedControls: Bool
    let activity: String?

    init(session: PanelSession, operation: PauseSnapshot?, capturedAt: TimeInterval = 0,
         queued: Bool = false, busy: Bool = false, preflightError: String? = nil,
         available: Bool = true, cancelling: Bool = false, queuedForRestart: Bool = false,
         queuedForResume: Bool = false, remoteRestart: Bool = false, remoteRestarting: Bool = false,
         remoteNote: String? = nil, remoteDetaching: Bool = false, remoteRejoin: Bool = false, remotePause: Bool = false) {
        manuallyResumed = session.present && operation?.confirmedPaused == true
            && session.tab.terminals.first?.sessionID != nil
            && session.tab.terminals.first?.sessionID == operation?.identity?.sessionID
        var resolved: SessionStatus?
        if manuallyResumed && preflightError == nil { resolved = .running }
        else if operation?.confirmedPaused == true && !manuallyResumed { resolved = .paused }
        else if queued { resolved = queuedForRestart ? .restarting : .pausing }
        else if preflightError != nil && (operation == nil || operation?.phase == "running" || manuallyResumed) { resolved = .attention }
        else {
            resolved = SessionStatus.resolve(liveProvider: session.tab.provider, phase: operation?.phase,
                operationIsNewer: (operation?.updatedAt ?? 0) > capturedAt)
        }
        // A restart passes through Pause's exit and Resume's send; the row says
        // Restarting… throughout, never Paused.
        let restarting = operation?.isRestart == true && !queued
            && (busy || ["preparing", "ready", "stopping", "resuming"].contains(operation?.phase ?? ""))
        if restarting, preflightError == nil { resolved = .restarting }
        // A remote tab whose host says Claude runs there shows running, like a local
        // Claude tab; it has no action of its own yet.
        let joined = session.present && operation == nil && session.tab.provider == nil
            && session.tab.terminals.contains { $0.remote != nil }
        let remoteAgent = joined && session.tab.terminals.contains { $0.remoteAgent != nil }
        // A joined tab Pause All disconnected reads as paused, its shell at the prompt.
        let detached = joined && session.tab.terminals.contains { $0.detached == true }
        if detached { resolved = .paused }
        else if remoteAgent, resolved == nil { resolved = .running }
        if joined, remoteDetaching { resolved = .pausing }
        // Reconnecting says so, on the same row even once the tab is briefly a plain
        // shell.
        if remoteRestarting, operation == nil { resolved = .reconnecting }
        status = resolved
        // Only a save with no tab of its own can be thrown away from its row. A paused
        // conversation still in its tab offers Resume; starting anything else in that
        // tab moves the save to Saved sessions.
        showsSavedControls = session.saved
        // Its one action is Restart, when its rejoin command can restart it; never
        // Pause. Any joined tab's one action is Restart (reconnect); never Pause.
        if remoteRestarting || remoteDetaching { action = nil }
        else if detached { action = remoteRejoin ? .resume : nil }
        // A running joined tab offers Pause (a disconnect) with Restart beside it, like
        // a local tab.
        else if joined { action = remotePause ? .pause : remoteRestart ? .restart : nil }
        else if !available && !queued { action = nil }
        else if busy || queued || ["preparing", "ready", "stopping", "resuming"].contains(operation?.phase ?? "") {
            action = queued || operation?.canCancel == true ? .cancel : nil
        } else if status == .paused { action = .resume }
        else if status == .attention || operation?.phase == "review" { action = .retry }
        else { action = session.present ? .pause : nil }
        if joined || remoteRestarting || (operation == nil && remoteNote != nil) {
            activity = remoteRestarting || remoteDetaching ? nil : remoteNote
        }
        else if queued { activity = queuedForRestart ? "Waiting to restart…" : queuedForResume ? "Waiting to restore…" : "Waiting to save…" }
        else if manuallyResumed && preflightError == nil { activity = nil }
        else if status == .paused, operation?.isRestart == true, !busy {
            // Exited but never reopened: Intermission or its helper stopped mid-restart.
            activity = "The restart was interrupted. Restore opens the session again."
        }
        else if status == .paused { activity = nil }
        else if cancelling { activity = operation?.isRestart == true ? "Cancelling restart…" : "Cancelling save…" }
        else if let preflightError { activity = preflightError }
        else if status == .attention && operation?.phase != "attention" && operation?.phase != "review" {
            activity = "The session changed. Open the tab to check it."
        } else if status == .running, operation?.phase == "running", let notice = operation?.notice {
            activity = notice
        } else if restarting, operation?.detail == "Restarting…" || operation?.phase == "paused" {
            activity = nil  // The status already says it.
        } else { activity = operation?.showsActivity == true ? operation?.detail : nil }
    }
}

// Two marks per row. Left of the icon, the agent's own state; after the name,
// Intermission's status.
enum AgentMark: Equatable {
    case working, ready, input

    var label: String {
        switch self {
        case .working: return "Thinking"
        case .ready: return "Ready"
        case .input: return "Needs you"
        }
    }

    var kind: AgentSpinner.Kind {
        switch self {
        case .working: return .thinking
        case .ready: return .ready
        case .input: return .needsYou
        }
    }

    // Only an agent that reports its state (Claude, here or on the host),
    // and not while paused; nothing for Codex, unknown or plain tabs. It
    // keeps showing while Intermission acts on the tab.
    static func resolve(status: SessionStatus?, activity: AgentActivity?) -> AgentMark? {
        guard let status, status != .paused, let activity else { return nil }
        switch activity {
        case .busy: return .working
        case .idle: return .ready
        case .waiting: return .input
        }
    }
}

enum StatusMark: Equatable {
    case running, working, paused

    // Green while running, a spinner while Intermission acts on the tab (a
    // row waiting its turn stays green), a ring when paused.
    static func resolve(status: SessionStatus?, queued: Bool = false) -> StatusMark? {
        switch status {
        case .running?: return .running
        case .paused?: return .paused
        case .pausing?, .resuming?, .restarting?, .reconnecting?: return queued ? .running : .working
        case .attention?, nil: return nil
        }
    }
}

// Retain positions while open: updates never reorder an item beneath a pointer. Missing
// rows lose every action. The next opening drops those placeholders. The always-shown
// Autosaved row while its workspace is the one still open. `text` is its time line
// ("Today at 12:21 AM"), or the warning while saving fails; `live` says Ghostty's
// current run is the one saved, so there's nothing yet to bring back.
struct AutosaveNote: Equatable {
    var text: String
    var warning: Bool
    var help: String?
    var counts: String? = nil
    var live = false
    // The open tabs are the ones Pause All saved: the row says "Saved today at …", the
    // time of that Pause All.
    var saved = false
    // Some of that save's sessions didn't save: an orange mark.
    var missed = false
    // Only plain shells open: nothing worth a row beside a saved one.
    var blank = false
    // The set these open tabs are, when they are one: its card leads with the name, and
    // its chevron lists the set's tabs, all open. Otherwise the open tabs themselves.
    var name: String? = nil
    var snapshot: WorkspaceSnapshot? = nil
}

@MainActor
final class SessionPanelModel: ObservableObject {
    @Published private(set) var sessions: [PanelSession] = []
    // On screen: the marks animate only then, so a hidden window costs nothing.
    @Published var visible = false
    @Published var selectedID: String?
    // The row under the pointer, so the hairlines beside it can step aside.
    @Published var hoveredID: String?
    // The workspaces Restore offers (the user's save, then the autosave), applied only
    // while the menu is open.
    @Published var restores: [RestoreOffer] = []
    var restoreRunning: Bool { restores.contains { $0.running || $0.launching } }
    // Restore's notes for the tabs it opened, by terminal ID.
    @Published var restoreNotes: [String: String] = [:] { didSet { reconcileSelection() } }
    // The Autosaved row while its workspace is still open, or failing.
    @Published var autosave: AutosaveNote?
    // The saved rows shown: an unfinished restore first (stopped, running or opening
    // Ghostty, any source), so its Continue/Dismiss are never hidden while it holds up
    // Pause All; then Pause All's save, then the autosave when it holds different tabs.
    var shownRestores: [RestoreOffer] {
        let unfinished = restores.filter(\.needsRecovery)
        // The rest as Restore orders them: the sets, newest first, then the autosave.
        return unfinished + restores.filter { !$0.needsRecovery }
    }
    // Save All's name box is open: from the button, or ⌘S in the menu bar.
    @Published var namingSave = false
    var liveAutosave: AutosaveNote? { liveRow(restorable: false) }
    // `restorable`: some open tab is saved in place. This row is the only way
    // to restore them together, so it shows whatever else is offered.
    func liveRow(restorable: Bool) -> AutosaveNote? {
        guard let note = autosave else { return nil }
        if note.warning { return note }
        // Tabs a listed set holds are that set's: its own card shows them, restoring the
        // saved ones in place included. Never a second card for them.
        if let open = note.snapshot, restores.contains(where: { $0.source.isSaved && $0.snapshot.sameTabs(as: open) }) { return nil }
        if note.live && restorable { return note }
        // A Paused offer doesn't hide it: the two are different workspaces. But open
        // tabs of plain shells only (Ghostty just reopened) add nothing beside a saved
        // row.
        guard note.live, !restores.contains(where: { $0.source == .autosaved }) else { return nil }
        if note.blank, !shownRestores.isEmpty { return nil }
        return note
    }
    // Every Ghostty tab is listed, plain shells included: the menu shows tabs, some
    // running a session and some not, because it restores the whole workspace.
    var openSessions: [PanelSession] { sessions.filter { !$0.saved } }
    var savedConversations: [PanelSession] { sessions.filter(\.saved) }
    func pausedCount(_ operations: [String: PauseSnapshot]) -> Int {
        sessions.filter { session in
            guard let key = session.operationID, let operation = operations[key], operation.confirmedPaused else { return false }
            if session.present, let liveID = session.tab.terminals.first?.sessionID,
               liveID == operation.identity?.sessionID { return false }
            return true
        }.count
    }

    func update(_ inventory: Inventory?, operations: [String: PauseSnapshot] = [:], reset: Bool = false) {
        var incoming = inventory?.windows.flatMap { window in
            window.tabs.flatMap { tab -> [PanelSession] in
                if tab.terminals.isEmpty { return [PanelSession(window: window, tab: tab)] }
                return tab.terminals.enumerated().map { index, terminal in
                    let matches = operations.values.filter { $0.matches(terminal) }
                    // An active operation owns its progress. Otherwise the most
                    // recent confirmed pause owns a shared retained shell;
                    // earlier saved conversations remain separate entries.
                    let operation = matches.max(by: PauseSnapshot.ownsLess)
                    // Always the tab's own title, paused or running: what Intermission
                    // remembers goes on the second line.
                    let name = tab.displayName + (tab.terminals.count > 1 ? " · \(index + 1)" : "")
                    let single = GhosttyTab(id: tab.id, name: name, terminals: [terminal], focusedTerminalID: terminal.id)
                    return PanelSession(window: window, tab: single, operationID: operation?.surfaceID)
                }
            }
        } ?? []
        let liveIDs = Set(incoming.compactMap(\.operationID))
        // A paused conversation that is running again in some tab is no longer a saved
        // session.
        let runningConversations = Set(incoming.flatMap { $0.tab.terminals.compactMap(\.sessionID) })
        for saved in operations.values.sorted(by: {
            if $0.pausedAt != $1.pausedAt { return ($0.pausedAt ?? 0) > ($1.pausedAt ?? 0) }
            return $0.surfaceID < $1.surfaceID
        })
            where saved.phase != "running" && !liveIDs.contains(saved.surfaceID)
                && !(saved.identity.map { runningConversations.contains($0.sessionID) } ?? false) {
            let terminal = Terminal(id: saved.currentTerminalID, cwd: saved.identity?.cwd ?? "")
            let tab = GhosttyTab(id: "saved-" + saved.surfaceID, name: saved.name ?? "Saved session", terminals: [terminal], focusedTerminalID: terminal.id)
            incoming.append(PanelSession(window: GhosttyWindow(id: "saved", tabs: [tab]), tab: tab,
                                         present: false, operationID: saved.surfaceID, saved: true))
        }
        if reset { sessions = incoming; selectedID = nil; return }
        let byID = Dictionary(uniqueKeysWithValues: incoming.map { ($0.id, $0) })
        let oldIDs = Set(sessions.map(\.id))
        sessions = sessions.compactMap { old in
            if let current = byID[old.id] { return current }
            // Gone from Ghostty, gone from Open Tabs: closed means no longer open. One
            // that was saved is under Saved Tabs.
            return nil
        } + incoming.filter { !oldIDs.contains($0.id) }
        reconcileSelection()
    }

    // The selection is only ever a row on screen: a refresh or an expired Restore note
    // that hides the selected row clears it.
    func reconcileSelection() {
        guard let selectedID, !selectableSessions.contains(where: { $0.id == selectedID }) else { return }
        self.selectedID = nil
    }
    var selectableSessions: [PanelSession] { openSessions.filter(\.present) }

    func moveSelection(_ delta: Int) {
        let available = selectableSessions
        guard !available.isEmpty else { selectedID = nil; return }
        if let index = available.firstIndex(where: { $0.id == selectedID }) {
            selectedID = available[(index + delta + available.count) % available.count].id
        } else { selectedID = delta > 0 ? available.first?.id : available.last?.id }
    }
}

private struct ListHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct SessionPanel: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var pause: PauseCoordinator
    @ObservedObject var settings: SettingsStore
    @ObservedObject var model: SessionPanelModel
    var open: (PanelSession) -> Void
    var restoreWorkspace: (RestoreSource) -> Void = { _ in }
    // One saved tab's own Restore: the set, and the tab's item in its restore.
    var restoreTab: (RestoreSource, Int) -> Void = { _, _ in }
    var dismissRestore: (RestoreSource) -> Void = { _ in }
    var continueRestore: (RestoreSource) -> Void = { _ in }
    var openGhostty: (RestoreSource) -> Void = { _ in }
    var deleteSaved: (RestoreSource) -> Void = { _ in }
    // A set's new name from its card: nil when done, else why not.
    var renameSet: (RestoreSource, String) -> String? = { _, _ in nil }
    // Told the list's height whenever it changes: the window's height follows it.
    var fit: (CGFloat) -> Void = { _ in }
    // Save All: its state, and what clicking it does. Offscreen renders may have none.
    var saver: WorkspaceSaver? = nil
    private static let idleSaver = WorkspaceSaver()
    var commitSave: (String) -> Void = { _ in }
    // Claude Code's recap of each session, and which are open.
    @ObservedObject var recaps: RecapStore = RecapStore(fixed: [:])

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let error = store.error {
                            message(error)
                            Button("Try Again") { store.startUpdates() }.padding(.horizontal, 16).padding(.bottom, 12)
                        } else if let banner = SessionPanel.banner(store.inventory) {
                            // Ghostty's own state as one full-width box, with no Tabs
                            // heading over it.
                            statusBanner(banner)
                        } else {
                            HStack(spacing: 6) {
                                sectionTitle("Open Tabs", symbol: "macwindow")
                                // Opens every recap, as each row's button opens its own.
                                let recapIDs = model.openSessions.compactMap(SessionPanel.recapSessionID)
                                if recapIDs.contains(where: { recaps.recap($0) != nil }) {
                                    let allOpen = recaps.allOpen(recapIDs)
                                    RecapButton(open: allOpen, help: allOpen ? "Hide all recaps" : "Show all recaps") {
                                        withAnimation(.snappy(duration: 0.2)) { recaps.toggleAll(recapIDs) }
                                    }.padding(.leading, -8)
                                }
                                Spacer(minLength: 0)
                                // Restart All and Save All act on the open tabs only, so they
                                // sit on this heading, not over the whole window.
                                AllActions(store: store, pause: pause, settings: settings, model: model, saver: saver ?? Self.idleSaver, commitSave: commitSave)
                            }.padding(.trailing, 10).frame(minHeight: SessionPanel.heading.tabsMinHeight)
                            .padding(.top, SessionPanel.heading.tabsTop).padding(.bottom, SessionPanel.heading.tabsBottom)
                            rows(model.openSessions, numbered: true)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                        }
                        // Saved workspaces come after the sessions: what's open first,
                        // what's kept after.
                        let liveRow = model.liveRow(restorable: hasSavedInPlace)
                        let alone = SessionPanel.savedOnTheirOwn(model.savedConversations, offers: model.shownRestores, operations: pause.operations)
                        if !model.shownRestores.isEmpty || liveRow != nil || !alone.isEmpty, store.error == nil {
                            VStack(alignment: .leading, spacing: 2) {
                                // One row, the autosave; it records each session's
                                // paused state.
                                sectionTitle("Saved Tabs", symbol: "square.stack").padding(.bottom, SessionPanel.heading.titleBottom)
                                VStack(alignment: .leading, spacing: 2) {
                                let hasSaved = model.shownRestores.contains { $0.source.isSaved }
                                // The tabs open now lead when they're the save, or hold
                                // saved tabs; an unfinished restore still comes first.
                                let liveLeads = liveRow.map { ($0.saved || hasSavedInPlace) && !hasSaved && !$0.warning } ?? false
                                    && !model.shownRestores.contains(where: \.needsRecovery)
                                if liveLeads, let liveRow { liveCard(liveRow, secondary: false) }
                                ForEach(model.shownRestores, id: \.source) { offer in
                                    SavingStatus(saver: saver ?? Self.idleSaver, pause: pause, source: offer.source) { saving in
                                        RestoreRow(offer: offer, blocked: model.restoreRunning && !offer.running,
                                                   secondary: offer.source == .autosaved && (hasSaved || liveLeads),
                                                   saving: saving,
                                                   restore: { restoreWorkspace(offer.source) },
                                                   dismiss: { dismissRestore(offer.source) },
                                                   continueRestore: { continueRestore(offer.source) },
                                                   openGhostty: { openGhostty(offer.source) }, delete: { deleteSaved(offer.source) },
                                                   rename: offer.source.isSaved ? { renameSet(offer.source, $0) } : nil,
                                                   recaps: recaps, restoreTab: { restoreTab(offer.source, $0) },
                                                   restoreInPlace: inPlace(offer))
                                    }
                                }
                                if !liveLeads, let liveRow { liveCard(liveRow, secondary: !liveRow.saved && hasSaved) }
                                if !alone.isEmpty { rows(alone, numbered: false).padding(.top, 6) }
                                }
                            }
                            // 16 below the tabs; the Ghostty box brings 6 of its own.
                            .padding(.top, (SessionPanel.banner(store.inventory) == nil ? SessionPanel.heading.sectionGap : SessionPanel.heading.sectionGap - 6) + 10)
                        }
                        if let error = store.actionError { message(error) }
                    }
                    // Room to breathe.
                    .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Its height, so the window can end where the list does.
                    .background(GeometryReader { Color.clear.preference(key: ListHeight.self, value: $0.size.height) })
                }
                .onPreferenceChange(ListHeight.self) { if $0 > 0 { fit($0) } }
                .onChange(of: model.selectedID) { id in if let id { proxy.scrollTo(id) } }
            }
        }
        .frame(minWidth: sessionWindowMinWidth, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .textBackgroundColor))
    }

    // A set whose tabs are the ones open, some saved in them: its Restore All brings those
    // back where they are, as the open tabs' card did.
    func inPlace(_ offer: RestoreOffer) -> (() -> Void)? {
        guard offer.source.isSaved, offer.nothingToRestore, !offer.record.dismissed, hasSavedInPlace, canRestoreInPlace,
              let open = model.autosave?.snapshot, open.sameTabs(as: offer.snapshot) else { return nil }
        return { pause.resumeAll(model.sessions) }
    }

    private func liveCard(_ note: AutosaveNote, secondary: Bool) -> some View {
        SavingStatus(saver: saver ?? Self.idleSaver, pause: pause, source: nil) { saving in
            LiveAutosaveRow(note: note, secondary: secondary, canRestore: canRestoreInPlace && saving == nil,
                            saving: note.saved ? saving : nil, restore: { pause.resumeAll(model.sessions) }, recaps: recaps)
        }
    }

    // Tabs saved and still open: Restore Tabs on their card brings each back
    // in its own tab, as its row's Restore does.
    static func hasSavedInPlace(_ sessions: [PanelSession], pause: PauseCoordinator) -> Bool {
        sessions.contains { pause.canResume($0) || pause.canRejoin($0) }
    }
    private var hasSavedInPlace: Bool { Self.hasSavedInPlace(model.sessions, pause: pause) }

    // Not while a save, restart or restore is still going through the tabs.
    static func canRestoreInPlace(_ sessions: [PanelSession], pause: PauseCoordinator, saving: Bool, restoring: Bool) -> Bool {
        !saving && !restoring && !pause.batchInProgress && !pause.restartInProgress && hasSavedInPlace(sessions, pause: pause)
    }
    private var canRestoreInPlace: Bool {
        store.error == nil && Self.canRestoreInPlace(model.sessions, pause: pause, saving: saver?.saving ?? false, restoring: model.restoreRunning)
    }

    // A tab on an older Claude Code than the one installed: an arrow after its name,
    // instead of a note across the menu. What Ghostty itself is doing when there are no
    // tabs to list.
    static func banner(_ inventory: Inventory?) -> String? {
        guard let inventory else { return "Reading Ghostty…" }
        if !inventory.running { return "Ghostty isn’t running" }
        return inventory.windows.isEmpty ? "Ghostty has no windows open" : nil
    }
    // A yellow exclamation beside Restart, which is what updates it; yellow, not orange,
    // since orange already means "needs you".
    static let olderVersionSymbol = "exclamationmark"
    static let olderVersionColor = NSColor.systemYellow
    static let olderVersionHelp = "Older Claude Code version. Restart to update."
    static func isOutdated(_ session: PanelSession, installed: String?) -> Bool {
        guard let installed, session.present, !session.saved else { return false }
        return session.tab.terminals.contains { terminal in
            terminal.provider == .claude && terminal.agentVersion.map { ClaudeVersions.isOlder($0, than: installed) } == true
        }
    }

    // Pause All needs something to pause: a running Claude session, or a joined tab,
    // since Pause All also disconnects those.
    static func canPauseAll(_ sessions: [PanelSession], pause: PauseCoordinator, settings: SettingsStore) -> Bool {
        sessions.contains { pause.canPrepare($0, settings: settings) || pause.canDetach($0) }
    }

    // The Autosaved row's lines, to show the autosave working while its workspace is
    // still open. "Today at 5:09 PM" is when the workspace last changed on disk; a
    // failing save says so instead, until the next write succeeds. Nothing before the
    // first save. `current` is the run being saved now (nil once Ghostty has closed).
    static let autosaveName = "Autosave"
    static func autosaveNote(savedAt: TimeInterval?, error: Error?, current: WorkspaceSnapshot? = nil,
                             saved: SavedWorkspace? = nil, saving: Bool = false, calendar: Calendar = .current) -> AutosaveNote? {
        let counts = current.map { RestoreOffer.counts(tabs: $0.tabCount) }
        if let error {
            let reason = autosaveFailureReason(error)
            return AutosaveNote(text: "Autosave isn’t working" + (reason.map { " — " + $0 } ?? ""),
                                warning: true, help: error.localizedDescription, counts: counts, live: current != nil)
        }
        if let current, let saved, current.sameTabs(as: saved.snapshot) {
            // What the save holds, not what's running now: reopened, the tabs are all
            // running again and the save is still whole. While it is being made, nothing
            // has failed to save yet.
            return AutosaveNote(text: RestoreOffer.day(saved.shownAt, calendar: calendar), warning: false, help: nil,
                                counts: saving ? counts : RestoreOffer.counts(saved.snapshot), live: true, saved: true,
                                missed: !saving && RestoreOffer.missed(saved.snapshot) > 0, name: saved.displayName,
                                snapshot: saved.snapshot)
        }
        guard let savedAt else { return nil }
        return AutosaveNote(text: RestoreOffer.day(savedAt, calendar: calendar), warning: false, help: nil,
                            counts: counts, live: current != nil, blank: current.map { !$0.hasSomethingToReopen } ?? false,
                            snapshot: current)
    }

    // Which kind of save a row is: Pause All's save is the main row, a filled pause in
    // the blue of the Pause All button; the autosave keeps a grey outline clock. The
    // row's first word says it too, so colour is never the only cue. The autosave's text
    // isn't lighter grey: on the Mac that reads as unavailable. Both icons are grey
    // outlines, since a filled blue circle reads as a button; the Pause All card's faint
    // blue tint marks it instead.
    @ViewBuilder static func saveKindIcon(paused: Bool) -> some View {
        Image(systemName: paused ? "tray.and.arrow.down" : "clock.arrow.circlepath").font(.system(size: 14))
            .foregroundStyle(.secondary).frame(width: 20, height: 20).accessibilityHidden(true)
    }
    // Blue for a save the user made, grey for the automatic one, also when that is the
    // only row, so it never passes for one the user made.
    @ViewBuilder static func saveCard<Content: View>(main: Bool, _ content: Content) -> some View {
        content.background(main ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
    }

    static let liveAutosaveHelp = "Available once these tabs are saved or closed"

    static func autosaveFailureReason(_ error: Error) -> String? {
        switch (error as? CocoaError)?.code {
        case .fileWriteOutOfSpace?: return "the disk is full"
        case .fileWriteNoPermission?: return "no permission to write"
        case .fileWriteVolumeReadOnly?: return "the disk is read-only"
        default: return nil
        }
    }

    // Each section opens with a symbol and its name, so the two groups read as different
    // kinds of thing at a glance, not one list with a line through it. Heading type and
    // the space around headings, in one place. The app always uses `shipped`; offscreen
    // renders can try other styles.
    struct HeadingStyle {
        // 15 pt semibold, macOS's Title 3 in its emphasized weight, with the tighter
        // spacing.
        var size: CGFloat = 15, weight: Font.Weight = .semibold
        var secondary = false, smallCaps = false
        var sectionGap: CGFloat = 10, titleBottom: CGFloat = 4
        var tabsMinHeight: CGFloat = 32, tabsTop: CGFloat = 0, tabsBottom: CGFloat = 6
        // An icon before each heading's word, by heading; only renders vary its look.
        enum IconLook { case grey, accent, tile }
        // Grey, at the row's left edge, the word after it.
        var icons: [String: String] = ["Open Tabs": "macwindow.on.rectangle", "Saved Tabs": "tray.full"]
        var iconLook = IconLook.grey
        var tileColors: [String: NSColor] = [:]
        static let shipped = HeadingStyle()
        var font: Font {
            let font = Font.system(size: size, weight: weight)
            return smallCaps ? font.lowercaseSmallCaps() : font
        }
    }
    nonisolated(unsafe) static var heading = HeadingStyle.shipped
    // The open tabs sit on a faint grey panel, apart from the saves.
    static var headingFont: Font { heading.font }
    @ViewBuilder private static func headingIcon(_ title: String) -> some View {
        let style = SessionPanel.heading
        if let symbol = style.icons[title] {
            switch style.iconLook {
            case .grey:
                Image(systemName: symbol).font(.system(size: style.size - 1, weight: style.weight)).foregroundStyle(.secondary)
            case .accent:
                Image(systemName: symbol).font(.system(size: style.size - 1, weight: style.weight)).foregroundStyle(Color.accentColor)
            case .tile:
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Color(nsColor: style.tileColors[title] ?? .systemGray), in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }
    private func sectionTitle(_ title: String, symbol: String) -> some View {
        // The icon at the left edge, in a fixed 20 pt slot so the three
        // words line up with each other.
        HStack(spacing: 6) {
            if SessionPanel.heading.icons[title] != nil {
                SessionPanel.headingIcon(title).frame(width: 20).accessibilityHidden(true)
            }
            Text(title).font(SessionPanel.headingFont)
                .foregroundStyle(SessionPanel.heading.secondary ? .secondary : .primary)
        }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 10)
    }

    private func row(_ session: PanelSession, number: Int) -> some View {
        SessionPanelRow(session: session, number: number,
            capturedAt: store.inventory?.capturedAt ?? 0, pause: pause, settings: settings,
            selected: model.selectedID == session.id,
            outdated: SessionPanel.isOutdated(session, installed: store.inventory?.installedClaudeVersion), animating: model.visible,
            open: { open(session) }, hover: { [model] inside in
                if inside { model.hoveredID = session.id } else if model.hoveredID == session.id { model.hoveredID = nil }
            }, restoring: restoring(session),
            restoreNote: session.present ? session.tab.terminals.first.flatMap { model.restoreNotes[$0.id] } : nil,
            recap: recaps.recap(Self.recapSessionID(session)), recapOpen: recaps.isOpen(Self.recapSessionID(session)),
            toggleRecap: { if let id = Self.recapSessionID(session) { withAnimation(.snappy(duration: 0.2)) { recaps.toggle(id) } } }).id(session.id)
    }

    // The session whose recap a row shows: a Claude session open on this Mac. A saved
    // tab, a remote one or a plain shell has none here.
    static func recapSessionID(_ session: PanelSession) -> String? {
        guard session.present, !session.saved else { return nil }
        return session.tab.terminals.first { $0.provider == .claude && $0.remote == nil }?.sessionID
    }

    // A section's rows, a little apart, with an inset hairline between two rows (aligned
    // to the text), none at the ends, and none beside the row under the pointer or
    // selected.
    @ViewBuilder private func rows(_ sessions: [PanelSession], numbered: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                row(session, number: numbered ? index + 1 : 0)
                if index < sessions.count - 1 {
                    let quiet = [session.id, sessions[index + 1].id].contains { $0 == model.hoveredID || $0 == model.selectedID }
                    Divider().padding(.leading, 10 + SessionPanelRow.textInset).padding(.trailing, 10).opacity(quiet ? 0 : 1)
                }
            }
        }
    }

    // A saved conversation Restore has reserved offers no Resume meanwhile,
    // so it can't open twice.
    private func restoring(_ session: PanelSession) -> String? {
        guard session.saved, let id = session.operationID.flatMap({ pause.operations[$0] })?.identity?.sessionID,
              pause.reserved.contains(id) else { return nil }
        return model.restoreRunning ? "Restoring…" : "Check Ghostty"
    }

    // Ghostty's own state: plain centred grey text, no box.
    private func statusBanner(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.vertical, 14).padding(.horizontal, 12)
            .padding(.horizontal, 4).padding(.vertical, 6)
            .accessibilityAddTraits(.isStaticText)
    }

    // Paused conversations with no tab of their own: a plain section like Tabs, set
    // apart by space. Saved tabs with no open tab that Restore All wouldn't bring back:
    // one saved and then closed, or one an earlier restore left out. The rest are inside
    // a save shown above, and are listed only there.
    static func savedOnTheirOwn(_ saved: [PanelSession], offers: [RestoreOffer], operations: [String: PauseSnapshot]) -> [PanelSession] {
        let inSaves = offers.filter { $0.record.unreadable != true }
            .reduce(into: Set<String>()) { $0.formUnion($1.record.conversations(in: [.pending, .requested, .uncertain, .opened])) }
        return saved.filter { row in
            guard let id = row.operationID.flatMap({ operations[$0] })?.identity?.sessionID else { return true }
            return !inSaves.contains(id)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
    }
}

struct SessionPanelRow: View {
    let session: PanelSession
    let number: Int
    let capturedAt: TimeInterval
    @ObservedObject var pause: PauseCoordinator
    @ObservedObject var settings: SettingsStore
    let selected: Bool
    var outdated = false
    // The orbs move only while the menu is on screen.
    var animating = false
    let open: () -> Void
    var hover: (Bool) -> Void = { _ in }
    var restoring: String? = nil
    // What Restore said about this tab (not wrapped up, unconfirmed, Codex).
    var restoreNote: String? = nil
    // Claude Code's latest recap of this session; shown under the row while open.
    var recap: Recap? = nil
    var recapOpen = false
    var toggleRecap: () -> Void = {}
    @ViewState private var hovered = false
    // Status at rest; the action takes its place under the pointer, on the
    // keyboard-selected row, and always when the row needs attention. The action is
    // always shown; status words appear only while something is happening.
    private var showsAction: Bool { presentation.action != nil && restoring == nil }

    private var terminal: Terminal? { pause.terminal(in: session.tab) }
    private var operation: PauseSnapshot? { session.operationID.flatMap { pause.operations[$0] } }
    private var provider: AgentProvider? { session.tab.provider ?? operation?.identity?.provider }
    private var presentation: SessionRowPresentation {
        SessionRowPresentation(session: session, operation: operation, capturedAt: capturedAt,
            queued: pause.queued[session.controlID] != nil, busy: busy,
            preflightError: pause.preflightErrors[session.controlID], available: available, cancelling: cancelling,
            queuedForRestart: pause.queued[session.controlID] != nil && pause.batchKind == .restart,
            queuedForResume: pause.queued[session.controlID] != nil && pause.batchKind == .resume,
            remoteRestart: pause.canRestartRemote(session), remoteRestarting: pause.isRestartingRemote(session),
            remoteNote: pause.remoteNote(session), remoteDetaching: pause.isDetaching(session), remoteRejoin: pause.canRejoin(session),
            remotePause: pause.canPauseRemote(session))
    }
    private var manuallyResumed: Bool { presentation.manuallyResumed }
    private var status: SessionStatus? { presentation.status }
    private var busy: Bool { pause.busy.contains(session.controlID) }
    private var cancelling: Bool { pause.cancelling.contains(session.controlID) }
    private var available: Bool { operation != nil || (session.present && (terminal.map { pause.available($0, settings: settings) } ?? false)) }
    private var name: String { SessionPanelRow.displayName(session, operation: operation) }

    // The one place a row's raw title becomes its shown name. Claude Code
    // prefixes its terminal title with an activity mark (✳ idle, a spinner
    // frame while working) that changes every moment; on a Claude row only,
    // one such leading mark is dropped. Other titles, and any symbol the user
    // typed, are shown as they are. Records keep the raw title.
    static let claudeTitleMarks: Set<Character> = ["✳", "✢", "✶", "✻", "✽", "·", "◐", "◓", "◑", "◒"]

    static func displayName(_ session: PanelSession, operation: PauseSnapshot?) -> String {
        var raw = session.saved ? (operation?.name ?? session.tab.displayName) : session.tab.displayName
        let remote = session.tab.terminals.contains { $0.remote != nil }
        // "mobile on devbox" over "on devbox" would say it twice: a remote tab's title
        // drops the place its second line already gives.
        if let label = session.tab.terminals.compactMap({ $0.remote?.label }).first,
           raw.hasSuffix(" " + label), raw.count > label.count + 1 {
            raw = String(raw.dropLast(label.count + 1))
        }
        guard (session.tab.provider ?? operation?.identity?.provider) == .claude || remote,
              let first = raw.first, claudeTitleMarks.contains(first) else { return raw }
        let rest = raw.dropFirst()
        guard rest.first == " " else { return raw }
        let shown = rest.drop { $0 == " " }
        return shown.isEmpty ? raw : String(shown)
    }
    // A remote tab says where it's joined ("on devbox") instead of a folder here that
    // means nothing about the session.
    private var folder: String { Self.secondLine(session, operation: operation, name: name, paused: status == .paused) }
    // `paused` is the row's own status, not the record's phase: a conversation reopened
    // by hand keeps its paused record but is running, and a stop whose exit was proved
    // is paused in another phase.
    static func secondLine(_ session: PanelSession, operation: PauseSnapshot?, name: String, paused: Bool) -> String {
        // A paused tab's name is now its shell's title ("~/projects/ops"); the second
        // line says what it held: "ops · paused".
        let remote = session.tab.terminals.contains { $0.remote != nil }
        if paused, !remote, !session.saved, let held = operation?.name {
            let remembered = rememberedName(held)
            return (remembered.isEmpty || remembered == name ? session.tab.terminals.first?.displayedFolder ?? "" : remembered) + " · saved"
        }
        return session.tab.terminals.map { terminal in
            guard let label = terminal.remote?.label else { return terminal.displayedFolder }
            guard terminal.detached == true, let join = terminal.remote else { return label }
            // "mobile · disconnected from devbox" under Ghostty's "~".
            let held = terminal.detachedName.map { rememberedName($0, host: join.host) } ?? ""
            return held.isEmpty || held == name ? join.disconnectedLabel : held + " · " + join.disconnectedLabel
        }.joined(separator: " · ")
    }
    // A remembered title as the second line gives it: without Claude's activity mark,
    // and without " on devbox" where the line says the place.
    static func rememberedName(_ title: String, host: String? = nil) -> String {
        var name = title
        if let first = name.first, claudeTitleMarks.contains(first), name.dropFirst().first == " " {
            name = String(name.dropFirst(2))
        }
        if let host, !host.isEmpty, name.hasSuffix(" on " + host), name.count > host.count + 4 {
            name = String(name.dropLast(host.count + 4))
        }
        return name
    }
    private var remote: Bool { session.tab.terminals.contains { $0.remote != nil } }
    private var remoteAgent: AgentProvider? { session.tab.terminals.lazy.compactMap(\.remoteAgent).first }
    // A globe on a disc of the menu's own background, so it reads on the icon.
    static var remoteBadge: some View {
        ZStack {
            Circle().fill(Color(nsColor: .windowBackgroundColor))
            Image(systemName: "globe").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.75))
        }.frame(width: 13, height: 13)
    }
    private var activity: String? { presentation.activity ?? restoreNote }

    private var openHelp: String {
        let shortcut = (1...9).contains(number) ? " (⌘\(number))" : ""
        return "Open " + name + " in Ghostty" + shortcut + "\n" + folder
    }
    private var openLabel: String {
        name + ", " + (provider?.displayName ?? (remoteAgent.map { $0.displayName + " on another machine" } ?? (remote ? "Attached session" : "Terminal"))) + ", " + (folder.isEmpty ? "folder unavailable" : folder)
    }
    private func remove() { pause.run("dismiss", surface: session.controlID, name: name) }
    private var canRemove: Bool { !busy && operation?.canClear == true }

    // Centred on the line, the dot would sit on the capitals' middle and look high beside
    // lowercase names; it drops to the middle of the x-height.
    static let statusMarkDrop: CGFloat = {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        return (font.capHeight - font.xHeight) / 2
    }()

    private var sessionInformation: some View {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(name).font(.system(size: 13, weight: .medium))
                                .lineLimit(1).truncationMode(.middle)
                            statusMarkView.accessibilityHidden(true).offset(y: Self.statusMarkDrop)
                            if recap != nil {
                                Disclosure(open: recapOpen, help: recapOpen ? "Hide recap" : "Show recap", action: toggleRecap)
                                    .padding(.leading, 2)
                            }
                        }
                        // A plain shell's name is often its folder: said once.
                        if folder != name {
                            Text(folder.isEmpty ? "Folder unavailable" : folder)
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).hoverTip(folder)
                        }
                        if presentation.showsSavedControls {
                            // Far from Resume on purpose: deleting can't be a slip.
                            Button("Delete…", action: remove).buttonStyle(.link).font(.system(size: 11))
                                .disabled(!canRemove || restoring != nil).accessibilityLabel("Delete saved session " + name)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    private var activityNow: AgentActivity? { session.tab.terminals.lazy.compactMap(\.agentActivity).first }
    private var queuedHere: Bool { pause.queued[session.controlID] != nil }
    var agentMark: AgentMark? { AgentMark.resolve(status: status, activity: activityNow) }
    var statusMark: StatusMark? { StatusMark.resolve(status: status, queued: queuedHere) }
    private var statusWords: String? {
        guard let status else { return nil }
        return queuedHere && statusMark == .running ? SessionStatus.running.rawValue : status.rawValue
    }
    private var markWords: String { [agentMark?.label, statusWords].compactMap { $0 }.joined(separator: ", ") }
    static let dotColumn: CGFloat = AgentSpinner.side
    // Where a row's text starts inside it: the orb, the icon and their gaps.
    static let textInset: CGFloat = dotColumn + 6 + 20 + 10

    // The agent's own state, in its column at the far left, centred on the
    // row like the icon beside it; an empty slot keeps icons in line.
    @ViewBuilder static func agentMarkView(_ mark: AgentMark?, animating: Bool) -> some View {
        Group {
            if let mark { AgentSpinner(kind: mark.kind, animating: animating) } else { Color.clear }
        }
        .frame(width: dotColumn, height: dotColumn)
        .contentShape(Rectangle())
        .hoverTip(mark?.label ?? "")
        .accessibilityHidden(true)
    }

    // Intermission's status after the name: two dots built alike, a soft fill with a
    // stronger rim of its colour, 10 pt.
    static let statusDotSize: CGFloat = 10
    @ViewBuilder private var statusMarkView: some View {
        switch statusMark {
        case .running?:
            Self.runningDot.hoverTip(statusWords ?? "")
        case .working?:
            ProgressView().controlSize(.mini).frame(width: 12, height: 12).hoverTip(statusWords ?? "")
        case .paused?:
            Self.pausedDot.hoverTip(statusWords ?? "")
        case nil:
            EmptyView()
        }
    }
    static var pausedDot: some View {
        Circle().fill(Color(nsColor: .tertiaryLabelColor))
            .overlay(Circle().strokeBorder(Color(nsColor: .secondaryLabelColor), lineWidth: 1))
            .frame(width: statusDotSize, height: statusDotSize)
    }
    static let runningFill = dynamic(light: 0x86CF9C, dark: 0x2F7446)
    static let runningRim = dynamic(light: 0x2F8A4C, dark: 0x7FD49A)
    static var runningDot: some View {
        Circle().fill(runningFill).overlay(Circle().strokeBorder(runningRim, lineWidth: 1))
            .frame(width: statusDotSize, height: statusDotSize)
    }
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        func color(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? color(dark) : color(light) })
    }

    private var pausedSince: String? {
        guard status == .paused, let pausedAt = operation?.pausedAt else { return nil }
        let date = Date(timeIntervalSince1970: pausedAt)
        return "since " + (Calendar.current.isDateInToday(date)
            ? date.formatted(.dateTime.hour().minute())
            : date.formatted(.dateTime.month(.abbreviated).day()))
    }

    @ViewBuilder private func statusMark(_ status: SessionStatus) -> some View {
        switch status {
        case .running:
            Circle().fill(Color(nsColor: status.color))
                .overlay(Circle().strokeBorder(StatusBadge.greenRim, lineWidth: 1)).frame(width: 8, height: 8)
        case .paused:
            Circle().strokeBorder(Color(nsColor: status.color), lineWidth: 1.5).frame(width: 8, height: 8)
        case .pausing, .resuming, .restarting, .reconnecting:
            ProgressView().controlSize(.mini).frame(width: 12, height: 12)
        case .attention:
            StatusBadge(kind: .warning, size: 11)
        }
    }

    // Status reads right-aligned against its action, so "Paused ▶" and
    // "Running ⏸" scan as one unit; the pause time sits under the status.
    private var statusIndicator: some View {
        VStack(alignment: .trailing, spacing: 3) {
            if let status {
                HStack(spacing: 5) {
                    // Words alone while Intermission acts; the spinner after the name
                    // already moves.
                    if !status.inProgress { statusMark(status).frame(width: 12, height: 12).accessibilityHidden(true) }
                    Text(status.rawValue).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary)
                }.fixedSize()
                if let pausedSince {
                    Text(pausedSince).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                        .hoverTip("Saved " + Date(timeIntervalSince1970: operation?.pausedAt ?? 0).formatted())
                }
            }
        }.accessibilityElement(children: .combine)
    }

    private var unavailableReason: String? {
        guard session.present, status == .running, presentation.action == nil, !remote else { return nil }
        if provider == .codex { return "Intermission can’t save Codex sessions yet." }
        if settings.error != nil { return "Saving is off until Settings can be read." }
        return "Waiting for Claude to report this session."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
              HStack(spacing: 6) {
                SessionPanelRow.agentMarkView(agentMark, animating: animating)
                if provider == nil, let remoteAgent {
                    // Claude or Codex, as its host reports, with a small globe: it runs
                    // on another machine.
                    ZStack(alignment: .bottomTrailing) {
                        Image(nsImage: remoteAgent.menuImage ?? AgentProvider.emptyMenuImage)
                            .resizable().scaledToFit().frame(width: 20, height: 20)
                        SessionPanelRow.remoteBadge.offset(x: 3, y: 3)
                    }.frame(width: 20, height: 20).accessibilityHidden(true)
                } else if provider == nil && remote {
                    // Not a provider icon: what runs over there isn't known here.
                    Image(systemName: "network").font(.system(size: 14)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 20).accessibilityHidden(true)
                } else {
                    Image(nsImage: provider?.menuImage ?? AgentProvider.emptyMenuImage)
                        .resizable().scaledToFit().frame(width: 20, height: 20).accessibilityHidden(true)
                }
              }
                Group {
                    if session.present {
                        Button(action: open) { sessionInformation }.buttonStyle(.plain)
                            .hoverTip(openHelp).accessibilityLabel(openLabel)
                            .accessibilityValue(markWords).accessibilityHint("Shows this tab in Ghostty")
                    } else {
                        sessionInformation.accessibilityElement(children: .combine).accessibilityValue(markWords)
                    }
                }
                ZStack(alignment: .trailing) {
                    Color.clear
                    if let restoring {
                        HStack(spacing: 5) {
                            if restoring == "Restoring…" { ProgressView().controlSize(.mini).frame(width: 12, height: 12) }
                            Text(restoring).font(.system(size: 12, weight: .medium))
                        }.fixedSize().hoverTip(restoring == "Restoring…" ? "Restore All is opening this session"
                            : "Restore All stopped before confirming this session. Check Ghostty before restoring it.")
                    } else if showsAction { actionButton }
                    else if let status, status.inProgress { statusIndicator.accessibilityHidden(session.present) }
                    else if let unavailableReason {
                        // No words; the reason is on hover.
                        Color.clear.hoverTip(unavailableReason)
                    }
                }.frame(minWidth: 104, minHeight: 34, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
            }.frame(minHeight: 34)
            if let recap, recapOpen {
                RecapBlock(recap: recap)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, SessionPanelRow.textInset).padding(.trailing, 12).padding(.bottom, 2)
            }
            if let activity {
                VStack(alignment: .leading, spacing: 2) {
                    Text(activity).font(.system(size: 11))
                        .foregroundStyle(status == .attention ? .primary : .secondary)
                        .lineLimit(status == .attention ? 3 : 2).hoverTip(activity)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if status == .attention && session.present {
                        Button("Show in Ghostty", action: open).buttonStyle(.link).font(.system(size: 11))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, SessionPanelRow.textInset).padding(.trailing, 40).padding(.bottom, 2)
            }
            if pause.discards[session.controlID] != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Delete saved session?").font(.system(size: 13, weight: .semibold))
                    Text("Removes it from this list only. The session stays in Claude.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button("Keep") { pause.keepResumePoint(session.controlID) }
                        Button("Delete", role: .destructive) { pause.discardResumePoint(session.controlID) }
                    }.controlSize(.small)
                }.padding(.leading, SessionPanelRow.textInset).padding(.vertical, 8)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(selected ? Color.accentColor.opacity(0.12) : hovered ? Color.primary.opacity(0.05) : .clear,
                    in: RoundedRectangle(cornerRadius: 7))
        .onHover { hovered = $0; hover($0) }
        .accessibilityElement(children: .contain)
        .accessibilityActions {
            if let action = presentation.action, restoring == nil, !(action == .cancel && cancelling) {
                Button(action.title) { perform(action) }
            }
            if canRestart { Button("Restart") { perform(.restart) } }
        }
        // Restart for one tab lives here, so each row keeps one visible button.
        .contextMenu {
            if canRestart {
                Button { perform(.restart) } label: { Label("Restart", systemImage: SessionRowAction.restart.symbol) }
                    .hoverTip(help(.restart))
            }
            if presentation.action == .pause {
                Button { perform(.pause) } label: { Label("Save", systemImage: SessionRowAction.pause.symbol) }
            }
            if canRestart || presentation.action == .pause { Divider() }
            if session.present { Button("Show in Ghostty", action: open) }
            if let operation, operation.canClear, !busy {
                Button(session.saved ? "Delete…" : operation.clearLabel, action: remove)
            }
        }
    }

    private var canRestart: Bool { restoring == nil && (pause.canRestart(session) || pause.canRestartRemote(session)) }

    private func perform(_ action: SessionRowAction) {
        SessionPanelRow.perform(action, session: session, pause: pause, name: name, terminal: terminal)
    }

    // Every way a row acts (its buttons, right-click menu and VoiceOver actions) comes
    // through here. A remote row's action goes only to its remote path, which rechecks
    // and does nothing when it no longer applies; it never falls back to a local pause.
    static func perform(_ action: SessionRowAction, session: PanelSession, pause: PauseCoordinator, name: String, terminal: Terminal?) {
        let remote = pause.isRemoteRow(session)
        switch action {
        case .restart:
            if remote { pause.restartRemote(session) }
            else { pause.run("restart", surface: session.controlID, name: name, expectedSessionID: terminal?.sessionID, terminalID: terminal?.id) }
        case .cancel: pause.cancel(session.controlID)
        case .resume:
            // A disconnected joined tab types its join back.
            if remote { pause.rejoin(session) }
            else { pause.run("resume", surface: session.controlID, name: name) }
        case .retry: pause.run("retry", surface: session.controlID, name: name, expectedSessionID: terminal?.sessionID, terminalID: terminal?.id)
        case .pause:
            if remote { pause.pauseRemote(session) }
            else { pause.run("prepare", surface: session.controlID, name: name, expectedSessionID: terminal?.sessionID, terminalID: terminal?.id) }
        }
    }

    private func help(_ action: SessionRowAction) -> String {
        switch action {
        case .cancel: return "Stop saving and keep the session running"
        case .resume: return pause.canRejoin(session) ? "Restore: reconnect this tab"
            : session.present ? "Restore this session in its tab" : "Restore this session in a new tab"
        case .retry: return "Try the step that failed again"
        case .pause:
            if pause.canPauseRemote(session) {
                let host = session.tab.terminals.lazy.compactMap { $0.remote?.host }.first
                return "Save: disconnect this tab. The session keeps running on " + (host ?? "the other machine") + "."
            }
            return "Save and close this session. Restore brings it back."
        case .restart: return pause.canRestartRemote(session)
            ? "Restart: disconnect and reconnect this tab. The session itself isn’t restarted."
            : "Restart this session in its tab when it’s idle"
        }
    }

    // A small labelled push button: the verb says exactly what a click does. A running
    // Claude row shows both of its actions, Restart and Pause, so each header button is
    // visibly a row action applied to every tab. Pause stays at the right edge, where
    // Resume appears once paused.
    @ViewBuilder private var actionButton: some View {
        if let action = presentation.action {
            // Restart beside Pause on a running tab, to match Restart All and Pause All
            // on the heading; a paused tab shows Resume alone.
            HStack(spacing: 6) {
                if outdated {
                    // The menu never makes Intermission the active app, so macOS's own
                    // tooltips don't show in it; HoverTip draws one.
                    StatusBadge(kind: .update, size: 12).hoverTip(SessionPanel.olderVersionHelp)
                        .accessibilityLabel(SessionPanel.olderVersionHelp)
                }
                if action == .pause && canRestart { rowButton(.restart) }
                rowButton(action)
            }
        }
    }

    // The everyday actions are icons alone, named on hover; the same icons carry their
    // words on the All buttons. The rare ones, Cancel and Try Again, keep their words.
    private func rowButton(_ action: SessionRowAction) -> some View {
        Button { perform(action) } label: {
            if action.iconAlone {
                Image(systemName: action.symbol).font(.system(size: 12)).frame(width: 18, height: 18)
            } else {
                Label(action.title, systemImage: action.symbol).labelStyle(.titleAndIcon).imageScale(.small)
            }
        }
            .modifier(ActionButtonStyling())
            .disabled(action == .cancel && cancelling)
            .hoverTip(help(action)).accessibilityLabel(action.title + " " + name)
    }

}

// The row for the tabs that are open now: the same shape as a real offer. Restore Tabs
// is disabled while they're all running and restores the saved ones in place otherwise,
// so it's the one restore before and after Ghostty quits. Also the autosave's warning
// when failing.
struct LiveAutosaveRow: View {
    let note: AutosaveNote
    var secondary = false
    var canRestore = false
    // Save All is writing this set now: "Saving 4 of 5…" instead of "Saved today at…".
    var saving: String? = nil
    var restore: () -> Void = {}
    @ObservedObject var recaps: RecapStore = RecapStore(fixed: [:])
    @ViewState private var namesShown = false
    // Offscreen renders only: the set's tabs drawn opened.
    nonisolated(unsafe) static var rendersNamesOpen = false
    private var help: String {
        saving != nil ? "Wait for Save All to finish" : canRestore ? "Restore these tabs in Ghostty" : SessionPanel.liveAutosaveHelp
    }
    // The set's tabs, as on any set's card; they're the ones open, so each one's Restore
    // is off ("Already open").
    private var setTabs: RestoreOffer? {
        guard note.saved, !note.warning, let snapshot = note.snapshot else { return nil }
        let tabs = snapshot.windows.flatMap(\.tabs)
        let open = Set(tabs.compactMap { $0.conversation?.id }), joins = Set(tabs.compactMap { $0.rejoin?.command })
        var offer = RestoreOffer(snapshot: snapshot, record: RestoreRecord(snapshot: snapshot.capturedAt,
            plan: RestorePlan.make(snapshot, openConversations: open, openJoins: joins, folderExists: { _ in true }), now: 0))
        offer.source = .saved
        offer.openConversations = open
        offer.openJoins = joins
        return offer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 10) {
            SessionPanel.saveKindIcon(paused: note.saved)
            VStack(alignment: .leading, spacing: 3) {
                // Which save and when lead, as on the offer rows.
                HStack(spacing: 5) {
                    let shown = namesShown || Self.rendersNamesOpen
                    Text(note.warning || !note.saved ? SessionPanel.autosaveName
                         : note.name ?? RestoreOffer.headline(saved: true, day: note.text))
                        .font(.system(size: 13, weight: .medium)).lineLimit(1)
                        .foregroundStyle(secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    if setTabs != nil {
                        Disclosure(open: shown, help: shown ? "Hide the saved tabs" : "Show the saved tabs") {
                            withAnimation(.snappy(duration: 0.2)) { namesShown.toggle() }
                        }
                    }
                }
                // A warning keeps readable grey text, marked by an orange symbol.
                if let saving {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).accessibilityHidden(true)
                        Text(saving).lineLimit(1)
                    }.font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if note.warning || note.missed {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange)).accessibilityHidden(true)
                    }
                    Text(note.warning ? note.text : !note.saved || note.name != nil
                         ? RestoreOffer.headline(saved: true, day: note.text) + " · " + (note.counts ?? "") : note.counts ?? "")
                        .foregroundStyle(note.warning || secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }.font(.system(size: note.warning ? 11 : 12)).hoverTip(note.help ?? "")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            // A disabled button shows no tooltip, so its container carries it.
            ZStack(alignment: .trailing) {
                Color.clear
                Button(action: restore) {
                    Label("Restore All", systemImage: SessionRowAction.resume.symbol).labelStyle(.titleAndIcon).imageScale(.small)
                }
                .modifier(ActionButtonStyling(role: canRestore && !secondary ? .restore : .allGrey))
                .disabled(!canRestore)
                .allowsHitTesting(canRestore)
                .accessibilityLabel(canRestore ? "Restore All" : "Restore All, unavailable")
                .accessibilityHint(help)
            }
            .frame(width: 120, height: 34)
            .contentShape(Rectangle())
            .hoverTip(help)
        }
        if namesShown || Self.rendersNamesOpen, let setTabs {
            SavedTabRows(offer: setTabs, recaps: recaps, blocked: true).padding(.top, 4)
        }
        }
        .padding(.horizontal, 10).padding(.vertical, 10)
        .modifier(SaveCardModifier(main: note.saved))
    }
}

// One way back to a workspace: Pause All's save ("Paused · Today at 9:41 AM") or the
// autosave ("Autosaved · Today at 9:55 AM"), shown under "Saved workspaces" until
// resumed, dismissed or deleted. "Session" means one conversation; the tabs together are
// a workspace.
// Renaming a set on its card: what's typed, and why the last try was refused. Return and
// clicking away commit alike; a refusal keeps the field and the draft, with the reason,
// until it's fixed or Esc; nothing pulls focus back.
struct NameEdit: Equatable {
    var editing = false
    var draft = ""
    var problem: String? = nil
    mutating func begin(_ name: String) { self = NameEdit(editing: true, draft: name) }
    // `rename` gives nil when done (or nothing changed), else why not.
    mutating func commit(_ rename: (String) -> String?) {
        guard editing else { return }
        if let problem = rename(draft) { self.problem = problem } else { self = NameEdit() }
    }
    mutating func cancel() { self = NameEdit() }
    // Typing again clears the old reason.
    mutating func typed() { problem = nil }
}

struct RestoreRow: View {
    let offer: RestoreOffer
    var blocked = false
    // The autosave shown under Pause All's save is the backup: its Reopen Tabs is grey,
    // so the save's blue one is the main way back.
    var secondary = false
    // Save All is writing this set now: "Saving 4 of 5…" stands where "Saved today at…"
    // would, and nothing on the card can be used until it's done.
    var saving: String? = nil
    let restore: () -> Void
    let dismiss: () -> Void
    var continueRestore: () -> Void = {}
    var openGhostty: () -> Void = {}
    var delete: () -> Void = {}
    // A set's name is renamed in place: click it, type, Return. Nil on the autosave. Gives
    // back why not ("Name already used"), or nil when done.
    var rename: ((String) -> String?)? = nil
    @ViewState private var edit = NameEdit()
    @FocusState private var nameFocused: Bool
    // Offscreen renders only: draw the name being edited, with this problem under it.
    nonisolated(unsafe) static var rendersRenameFor: (source: RestoreSource, draft: String, problem: String?)? = nil
    @ViewState private var confirmingDelete = false
    // Offscreen renders only: show the delete confirmation.
    var showsDeleteConfirmation = false


    // A chevron opens the save's tabs, numbered.
    @ViewState private var namesShown = false
    // Offscreen renders only: draw this save's list opened.
    nonisolated(unsafe) static var rendersNamesFor: RestoreSource? = nil
    // A set leads with its name, then when it was saved and its counts; the autosave
    // with when it was made, then its counts.
    // Every card alike: a name, then when and how many. The autosave's name is Autosave.
    private var title: String { saved ? (offer.name ?? offer.headline) : SessionPanel.autosaveName }
    private var countsLine: String {
        let counts = saved ? offer.counts : offer.autosaveCounts
        // "Saved …" on every card, the autosave's too: its name already says Autosave.
        return saved && offer.name == nil ? counts : RestoreOffer.headline(saved: true, day: offer.saidWhen) + " · " + counts
    }
    // The save's tabs, laid out as the open ones, each with its recap and Restore.
    @ObservedObject var recaps: RecapStore = RecapStore(fixed: [:])
    var restoreTab: (Int) -> Void = { _ in }
    // Set when its tabs are open and some saved in place: Restore All brings those back.
    var restoreInPlace: (() -> Void)? = nil
    private var showsNames: Bool { namesShown || Self.rendersNamesFor == offer.source }
    // A Restore All hides the list; one tab's own Restore keeps it, its row turning.
    private var listable: Bool { !offer.running || offer.restoringItem != nil }
    private var saved: Bool { offer.source.isSaved }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                SessionPanel.saveKindIcon(paused: saved)
                VStack(alignment: .leading, spacing: 3) {
                    // Which save and when lead; the counts sit under them.
                    HStack(spacing: 5) {
                        if showsEditor {
                            nameEditor
                        } else if canRename {
                            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                                .contentShape(Rectangle())
                                .onTapGesture { startRenaming() }
                                .hoverTip("Click to rename")
                        } else {
                            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        }
                        if listable, !showsEditor {
                            Disclosure(open: showsNames, help: showsNames ? "Hide the saved tabs" : "Show the saved tabs") {
                                withAnimation(.snappy(duration: 0.2)) { namesShown.toggle() }
                            }
                        }
                    }
                    .foregroundStyle(secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    // The count in primary text, a size up from the grey line: whether
                    // the sessions were wrapped up matters. Orange mark when Pause All
                    // missed some.
                    if showsEditor, let problem = edit.problem ?? Self.rendersRenameFor?.problem {
                        Text(problem).font(.system(size: 11)).foregroundStyle(Color(nsColor: .systemRed))
                    }
                    if offer.running {
                        Text(offer.progress).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    } else if let saving {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini).accessibilityHidden(true)
                            Text(saving).lineLimit(1)
                        }.font(.system(size: 12)).foregroundStyle(.secondary)
                    } else if !countsLine.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if offer.missedSome {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange)).accessibilityHidden(true)
                            }
                            Text(countsLine).lineLimit(1).truncationMode(.tail)
                        }.font(.system(size: 12))
                        .foregroundStyle(secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    }

                    if let message = offer.message, !offer.running {
                        Text(message).font(.system(size: 11)).foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if !offer.running {
                        HStack(spacing: 12) {
                            // No Delete or Dismiss on saved tabs: the autosave is always
                            // current, so removing it does nothing. Dismiss stays only
                            // to clear a Resume All that stopped.
                            if offer.stopped {
                                Button("Dismiss", action: dismiss).buttonStyle(.link).font(.system(size: 11))
                                    .hoverTip("Clear this message; the saved tabs are kept")
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: showsEditor ? .contain : .combine)
                .accessibilityActions { if canRename { Button("Rename") { startRenaming() } } }
                // A set can be deleted, right beside its Restore All; never the autosave,
                // nor a set mid-restore.
                HStack(spacing: 8) {
                    if saved, saving == nil, offer.settled, !confirmingDelete {
                        Button { confirmingDelete = true } label: {
                            Image(systemName: "trash").font(.system(size: 12)).frame(width: 18, height: 18)
                        }
                        .modifier(ActionButtonStyling())
                        .hoverTip("Delete this set")
                        .accessibilityLabel("Delete " + (offer.name ?? "this set"))
                    }
                    if let action { ZStack(alignment: .trailing) {
                        Color.clear
                        action
                    }.frame(width: 120, height: 34) }
                }
            }
            // The list opens under the row's top line, so the icon and Reopen Tabs stay
            // where they were.
            if showsNames, listable {
                SavedTabRows(offer: offer, recaps: recaps, blocked: blocked || saving != nil, restore: restoreTab).padding(.top, 4)
            }
            if confirmingDelete || showsDeleteConfirmation {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Delete " + (offer.name ?? "these saved tabs") + "?").font(.system(size: 13, weight: .semibold))
                    Text("Removes this set from the list. The sessions stay in Claude.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Keep") { confirmingDelete = false }
                        Button("Delete", role: .destructive) { confirmingDelete = false; delete() }
                    }.controlSize(.small)
                }.padding(.leading, 30).padding(.vertical, 6)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 10)
        .modifier(SaveCardModifier(main: offer.source.isSaved))

    }

    // Renaming: only a set, and only while nothing is happening to it.
    private var canRename: Bool { saved && rename != nil && saving == nil && offer.settled && !offer.launching }
    private var showsEditor: Bool { (edit.editing && canRename) || Self.rendersRenameFor?.source == offer.source }
    private var nameEditor: some View {
        TextField("Name", text: Self.rendersRenameFor?.source == offer.source
                  ? .constant(Self.rendersRenameFor!.draft) : $edit.draft)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 13, weight: .medium))
            .frame(maxWidth: 240)
            .focused($nameFocused)
            // Return and clicking elsewhere both commit, the same way: a refusal stays on
            // screen with the name as typed, to fix or Esc.
            .onSubmit { commitName() }
            .onExitCommand { edit.cancel(); nameFocused = false }
            .onChange(of: nameFocused) { focused in if !focused { commitName() } }
            .onChange(of: edit.draft) { _ in edit.typed() }
            .accessibilityLabel("Set name")
    }
    private func startRenaming() {
        guard canRename else { return }
        edit.begin(title)
        DispatchQueue.main.async { nameFocused = true }
    }
    private func commitName() { if let rename { edit.commit(rename) } }

    // One button for what can be done next; none when only Dismiss is safe.
    private var action: AnyView? {
        if offer.running { return AnyView(ProgressView().controlSize(.small).accessibilityLabel(offer.progress)) }
        if offer.launching {
            return AnyView(HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(RestoreOffer.openingGhostty).font(.system(size: 12, weight: .medium))
            }.fixedSize().accessibilityElement(children: .combine))
        }
        if offer.canContinue {
            return AnyView(button("Continue", "arrow.right", help: "Open the rest; the unconfirmed tab isn’t opened again", perform: continueRestore)
                .disabled(blocked))
        }
        if offer.stopped { return nil }
        if offer.nothingToRestore, let restoreInPlace {
            return AnyView(button("Restore All", SessionRowAction.resume.symbol, help: "Restore these tabs in Ghostty", perform: restoreInPlace)
                .disabled(blocked).accessibilityLabel("Restore All, " + offer.summary))
        }
        if offer.nothingToRestore {
            // The same disabled Restore All as the open tabs' card when all are running.
            return AnyView(ZStack(alignment: .trailing) {
                Button {} label: { Label("Restore All", systemImage: SessionRowAction.resume.symbol).labelStyle(.titleAndIcon).imageScale(.small) }
                    .modifier(ActionButtonStyling(role: .allGrey)).disabled(true).allowsHitTesting(false)
            }.contentShape(Rectangle()).hoverTip(offer.nothingToRestoreReason).accessibilityLabel("Restore All, unavailable: " + offer.nothingToRestoreReason))
        }
        if offer.ghosttyClosed {
            // One click with Ghostty closed: it opens Ghostty, then resumes.
            return AnyView(button("Restore All", SessionRowAction.resume.symbol,
                                  help: "Open Ghostty and restore these tabs", perform: openGhostty)
                .disabled(blocked)
                .accessibilityLabel("Restore All, " + offer.summary))
        }
        // Resume All, as in the header.
        return AnyView(button("Restore All", SessionRowAction.resume.symbol,
                              help: saving != nil ? "Wait for Save All to finish"
                                : blocked ? "Wait for the other Restore All to finish"
                                : "Restore these tabs in Ghostty", perform: restore)
            .disabled(blocked || saving != nil)
            .accessibilityLabel("Restore All, " + offer.summary))
    }

    private func button(_ title: String, _ symbol: String, help: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Label(title, systemImage: symbol).labelStyle(.titleAndIcon).imageScale(.small) }
            .modifier(ActionButtonStyling(role: blocked || secondary || saving != nil ? .allGrey : .restore)).hoverTip(help)
    }
}

// In the top bar during and after Save All: how it went. "Safe to quit Ghostty" only
// when nothing is still running and the autosave is being kept.
// Restart All and Save All, on the Open Tabs heading: they act on every open tab.
struct AllActions: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var pause: PauseCoordinator
    @ObservedObject var settings: SettingsStore
    @ObservedObject var model: SessionPanelModel
    @ObservedObject var saver: WorkspaceSaver
    var commitSave: (String) -> Void
    static let outcomeWidth: CGFloat = 220

    var body: some View { buttons }

    var canRestartAll: Bool { Self.canRestartAll(store: store, pause: pause, model: model, saver: saver) }
    static func canRestartAll(store: SessionStore, pause: PauseCoordinator, model: SessionPanelModel, saver: WorkspaceSaver) -> Bool {
        guard store.error == nil, !pause.batchInProgress else { return false }
        if case .pausing = saver.phase { return false }
        return model.sessions.contains { pause.canRestart($0) || pause.canRestartRemote($0) }
    }
    static let restartHelp = "Restart every agent tab when it’s idle"
    static func saveHelp(_ model: SessionPanelModel) -> String {
        model.restoreRunning ? "Restore All is still running" : "Save every tab and close its session. Restore All brings them back."
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            Button { pause.restartAll(model.sessions) } label: {
                Label("Restart All", systemImage: SessionRowAction.restart.symbol).labelStyle(.titleAndIcon).imageScale(.small)
            }
            .modifier(ActionButtonStyling(role: .allGrey))
            .disabled(!canRestartAll)
            .hoverTip(Self.restartHelp)
            .accessibilityLabel("Restart All")
            // Always Save All, never a restore.
            Button { model.namingSave = true } label: {
                Label("Save All", systemImage: SessionRowAction.pause.symbol).labelStyle(.titleAndIcon).imageScale(.small)
            }
            // Which set it saves into, named before anything is saved.
            .popover(isPresented: $model.namingSave, arrowEdge: .bottom) {
                SaveNameBox(saver: saver, save: { name in model.namingSave = false; commitSave(name) },
                            cancel: { model.namingSave = false })
            }
            // Blue when it can act; grey, not a faded blue, when it can't.
            .modifier(ActionButtonStyling(role: canSave ? .header : .allGrey))
            .disabled(!canSave)
            .hoverTip(Self.saveHelp(model))
            .accessibilityLabel("Save All")
        }
    }

    var canSave: Bool { Self.canSave(store: store, pause: pause, settings: settings, model: model, saver: saver) }
    static func canSave(store: SessionStore, pause: PauseCoordinator, settings: SettingsStore, model: SessionPanelModel, saver: WorkspaceSaver) -> Bool {
        guard store.error == nil, !pause.batchInProgress, !pause.restartInProgress, !model.restoreRunning,
              store.inventory?.running == true, (store.inventory?.tabCount ?? 0) > 0 else { return false }
        if case .pausing = saver.phase { return false }
        return SessionPanel.canPauseAll(model.sessions, pause: pause, settings: settings)
    }

}

// Save All's outcome in the toolbar: two lines at most, in a fixed width, so the toolbar
// keeps its size; nothing at all when there's no outcome.
struct SaveOutcome: View {
    @ObservedObject var saver: WorkspaceSaver
    @ObservedObject var pause: PauseCoordinator
    @ObservedObject var store: SessionStore
    var body: some View {
        if saver.phase != nil {
            SaveWorkspaceBar(saver: saver, pause: pause, store: store).frame(width: AllActions.outcomeWidth, alignment: .trailing)
        } else {
            Color.clear.frame(width: 1, height: 1)
        }
    }
}

// While Save All writes a set, that set's card shows the count the toolbar shows. No
// source: the card of the open tabs, which are the set being written whenever they're a set.
struct SavingStatus<Content: View>: View {
    @ObservedObject var saver: WorkspaceSaver
    @ObservedObject var pause: PauseCoordinator
    let source: RestoreSource?
    let content: (String?) -> Content
    var body: some View { content(Self.text(saver: saver, pause: pause, source: source)) }
    static func text(saver: WorkspaceSaver, pause: PauseCoordinator, source: RestoreSource?) -> String? {
        guard case .pausing = saver.phase, let id = saver.savingSetID, source.map({ $0 == .set(id) }) ?? true else { return nil }
        return WorkspaceSaver.status(saver.phase!, stillRunning: nil,
                                     remaining: pause.queued.count + (pause.busy.isEmpty ? 0 : 1), autosaveFailing: false)
    }
}

// Save All's name box: the set's name, filled in with the last set's (Workspace 1 the first
// time), so Return saves as before; under it, what saving will do: replace that set, or
// make a new one.
struct SaveNameBox: View {
    @ObservedObject var saver: WorkspaceSaver
    let save: (String) -> Void
    let cancel: () -> Void
    // What it starts with; the last set's name unless given (renders).
    var initialName: String? = nil
    @ViewState private var name = ""
    @ViewState private var started = false

    static func outcome(_ target: (id: String, name: String, replaces: SavedWorkspace?)) -> String {
        guard !target.name.isEmpty else { return "" }
        guard let old = target.replaces else { return "Saves a new set" }
        let tabs = old.snapshot.windows.reduce(0) { $0 + $1.tabs.count }
        return "Replaces " + old.displayName + ", saved " + RestoreOffer.lowered(RestoreOffer.day(old.shownAt))
            + " · " + RestoreOffer.counts(tabs: tabs)
    }

    var body: some View {
        let target = saver.target(name)
        VStack(alignment: .leading, spacing: 10) {
            Text("Save all tabs as").font(.system(size: 13, weight: .semibold))
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 280)
                .onSubmit { if !target.name.isEmpty { save(name) } }
            Text(Self.outcome(target)).font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(width: 280, alignment: .leading).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save All") { save(name) }.keyboardShortcut(.defaultAction).disabled(target.name.isEmpty)
            }
        }
        .padding(16)
        .onAppear { if !started { started = true; name = initialName ?? saver.store.suggestedName } }
    }
}

struct SaveWorkspaceBar: View {
    @ObservedObject var saver: WorkspaceSaver
    @ObservedObject var pause: PauseCoordinator
    @ObservedObject var store: SessionStore

    var body: some View {
        if let phase = saver.phase {
            let running = WorkspaceSaver.runningAgents(store.inventory, readError: store.error)
            let safe = WorkspaceSaver.isSafe(phase, stillRunning: running, autosaveFailing: saver.autosaveFailing(),
                                             restarting: pause.restartInProgress)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Group {
                    if case .pausing = phase { ProgressView().controlSize(.mini) }
                    else {
                        StatusBadge(kind: safe ? .ok : .warning, size: 13).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                    }
                }.font(.system(size: 12)).frame(width: 14).accessibilityHidden(true)
                Text(WorkspaceSaver.status(phase, stillRunning: running,
                                           remaining: pause.queued.count + (pause.busy.isEmpty ? 0 : 1),
                                           autosaveFailing: saver.autosaveFailing(), restarting: pause.restartInProgress))
                    .font(.system(size: 12)).lineLimit(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }
}

// One circle style for status: a filled circle with a 1pt darker rim of its hue, like
// the row dots, with a white glyph when it carries one.
struct StatusBadge: View {
    enum Kind { case ok, warning, update }
    let kind: Kind
    var size: CGFloat = 13
    static let greenRim = Color(red: 0.10, green: 0.45, blue: 0.20)
    static let orangeRim = Color(red: 0.62, green: 0.32, blue: 0.02)
    static let yellowRim = Color(red: 0.66, green: 0.52, blue: 0.00)
    var body: some View {
        ZStack {
            Circle().fill(Color(nsColor: kind == .ok ? .systemGreen : kind == .update ? SessionPanel.olderVersionColor : .systemOrange))
            Circle().strokeBorder(kind == .ok ? Self.greenRim : kind == .update ? Self.yellowRim : Self.orangeRim, lineWidth: 1)
            Image(systemName: kind == .update ? SessionPanel.olderVersionSymbol : kind == .ok ? "checkmark" : "exclamationmark")
                .font(.system(size: size * 0.5, weight: .heavy))
                // White on yellow is unreadable; a dark glyph instead.
                .foregroundStyle(kind == .update ? Color.black.opacity(0.78) : .white)
        }.frame(width: size, height: size)
    }
}

// A tooltip for the menu. macOS shows a view's tooltip only while its app is
// active, and the menu is a non-activating panel, so .help never appears
// there. This draws the same small box under the pointer after the usual
// pause, above the menu, ignoring the mouse.
@MainActor
final class HoverTip {
    static let shared = HoverTip()
    static let delay: TimeInterval = 0.6
    private var window: NSPanel?
    private var pending: DispatchWorkItem?

    func show(_ text: String) {
        pending?.cancel()
        guard !text.isEmpty else { window?.orderOut(nil); return }
        let work = DispatchWorkItem { [weak self] in self?.present(text, at: NSEvent.mouseLocation) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay, execute: work)
    }

    func hide() {
        pending?.cancel(); pending = nil
        window?.orderOut(nil)
    }

    static func frame(for size: NSSize, at mouse: NSPoint, within screen: NSRect) -> NSRect {
        var frame = NSRect(x: mouse.x - 4, y: mouse.y - 22 - size.height, width: size.width, height: size.height)
        frame.origin.x = min(max(frame.minX, screen.minX + 4), screen.maxX - size.width - 4)
        if frame.minY < screen.minY + 4 { frame.origin.y = mouse.y + 8 }
        return frame
    }

    private func present(_ text: String, at mouse: NSPoint) {
        // Wraps long text at about the width macOS's own tooltips use.
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .toolTipsFont(ofSize: 0)
        label.textColor = .labelColor
        label.preferredMaxLayoutWidth = 300
        let textSize = label.fittingSize
        let size = NSSize(width: ceil(textSize.width) + 12, height: ceil(textSize.height) + 6)
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let frame = Self.frame(for: size, at: mouse, within: screen)
        let window = self.window ?? {
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
            self.window = panel
            return panel
        }()
        let box = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        box.material = .toolTip
        box.state = .active
        box.wantsLayer = true
        box.layer?.cornerRadius = 5
        box.layer?.masksToBounds = true
        label.frame = NSRect(x: 6, y: 3, width: ceil(textSize.width), height: ceil(textSize.height))
        box.addSubview(label)
        window.contentView = box
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
    }
}

// Every hover text in the menu uses it. SwiftUI's onHover follows the pointer only while
// the app is active, which the menu never makes it, so the tip would show only on a click.
// This view's own tracking area is active always; clicks pass through it.
struct HoverTipArea: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> TipView { TipView(text: text) }
    func updateNSView(_ view: TipView, context: Context) { view.text = text }

    final class TipView: NSView {
        var text: String
        init(text: String) { self.text = text; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        static let trackingOptions: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: Self.trackingOptions, owner: self))
        }
        override func mouseEntered(with event: NSEvent) { HoverTip.shared.show(text) }
        override func mouseExited(with event: NSEvent) { HoverTip.shared.hide() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { HoverTip.shared.hide() }
        }
    }
}

extension View {
    func hoverTip(_ text: String) -> some View {
        overlay(HoverTipArea(text: text)).onDisappear { HoverTip.shared.hide() }
    }
}

// The window's keys: ⌘1–9 open that tab in Ghostty, the arrows move through the rows and
// Return opens the selected one. Settings (⌘,) and Quit (⌘Q) are the app menu's.
final class SessionWindow: NSWindow {
    var handleKey: ((NSEvent) -> Bool)?
    // Keys typed into a text field (a set's name) are the field's: Return renames, not opens.
    private var typing: Bool { firstResponder is NSText }
    override func keyDown(with event: NSEvent) {
        if typing || handleKey?(event) != true { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !typing, handleKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

// Intermission's window: every Ghostty tab and the saves, opened from the menu-bar icon
// or the keyboard shortcut. An ordinary window: it resizes, scrolls, sits in the Dock and
// ⌘Tab while open (AppWindows), and closing it leaves the menu-bar icon.
@MainActor
final class SessionPanelController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    let model = SessionPanelModel()
    private let store: SessionStore
    private let pause: PauseCoordinator
    private let settings: SettingsStore
    private var window: SessionWindow?
    private var occlusion: NSObjectProtocol?
    // On screen and not covered: only then does the list follow every read.
    var isVisible: Bool { model.visible }
    // Told when the window opens or closes, so the menu-bar icon can show it.
    var onOpenChanged: ((Bool) -> Void)?
    var restore: RestoreController?
    // The autosave line, read from the workspace store on open and on each update.
    var autosaveNote: () -> AutosaveNote? = { nil }
    lazy var saver: WorkspaceSaver = {
        let saver = WorkspaceSaver()
        // Read what's on disk first, so a stopped restore found after a
        // restart blocks saving over it too.
        saver.replaceBlocked = { [weak self] id in
            guard let self, let restore = self.restore else { return nil }
            restore.refresh(self.store.inventory)
            return restore.unresolved(.set(id))
        }
        // A Resume, Resume All or single Pause ends the last Pause All's line.
        pause.onUserAction = { [weak saver] _ in saver?.endResult() }
        return saver
    }()

    // Pause All: keep the workspace as it is at this moment, durably, then
    // pause every Claude conversation in it.
    private func commitSave(_ name: String) {
        let snapshot = WorkspaceSnapshot.capture(store.inventory, operations: pause.operations,
            ghosttyLaunchedAt: WorkspaceSnapshot.ghosttyLaunchDate(), now: Date().timeIntervalSince1970)
        let sessions = model.sessions
        saver.save(snapshot: snapshot, named: name, pauseAll: { [weak self] done in
            guard let self else { return 0 }
            return self.pause.pauseAll(sessions, settings: self.settings, completion: done)
        }, operations: { [weak self] in self?.pause.operations ?? [:] },
           detachedJoins: { [weak self] in self?.pause.detached.values.map(\.join) ?? [] })
        restore?.refresh(store.inventory)
        model.restores = restore?.offers ?? []
    }

    let recaps = RecapStore()

    init(store: SessionStore, pause: PauseCoordinator, settings: SettingsStore) {
        self.store = store; self.pause = pause; self.settings = settings
    }

    var isOpen: Bool { window?.isVisible == true || window?.isMiniaturized == true }

    // What the icon and the shortcut do: close the window when it's in front of you,
    // otherwise bring it forward (opening it if need be).
    enum Toggle: Equatable { case show, close }
    static func toggle(open: Bool, inFront: Bool) -> Toggle { open && inFront ? .close : .show }

    func toggle() {
        let inFront = NSApp.isActive && window?.isKeyWindow == true && window?.isMiniaturized == false
        switch Self.toggle(open: isOpen, inFront: inFront) {
        case .close: window?.performClose(nil)
        case .show: show()
        }
    }

    func show() {
        let window = makeWindowIfNeeded()
        AppWindows.shared.show(window)
        onOpenChanged?(true)
    }

    // The list as it is now: applied whenever the window comes on screen.
    private func refreshAll() {
        model.update(store.inventory, operations: pause.operations, reset: true)
        restore?.refresh(store.inventory)
        recaps.refresh(store.inventory, saved: restore?.savedSessionIDs ?? [])
        model.restores = restore?.offers ?? []
        model.restoreNotes = restore?.notes ?? [:]
        model.autosave = autosaveNote()
    }

    private func setOnScreen(_ onScreen: Bool) {
        guard onScreen != model.visible else { return }
        if onScreen { refreshAll() }
        model.visible = onScreen
        if onScreen { store.startUpdates() } else { HoverTip.shared.hide(); store.stopUpdates() }
    }

    private func makeWindowIfNeeded() -> SessionWindow {
        if let window { return window }
        let window = SessionWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // No name in the title bar: it's in the menu bar while the window is in front.
        window.title = "Intermission"
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: sessionWindowMinWidth, height: 200)
        window.center()
        window.setFrameAutosaveName("Intermission")
        let toolbar = NSToolbar(identifier: "Intermission")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.contentView = NSHostingView(rootView: SessionPanel(store: store, pause: pause, settings: settings, model: model,
            open: { [weak self] in self?.open($0) },
            restoreWorkspace: { [weak self] in self?.saver.endResult(); self?.restore?.restore($0) },
            restoreTab: { [weak self] in self?.saver.endResult(); self?.restore?.restore($0, item: $1) },
            dismissRestore: { [weak self] in self?.restore?.dismiss($0) },
            continueRestore: { [weak self] in self?.restore?.continueAfterStop($0) },
            openGhostty: { [weak self] in self?.saver.endResult(); self?.restore?.openGhosttyAndResume($0) },
            deleteSaved: { [weak self] in self?.restore?.delete($0) },
            renameSet: { [weak self] source, name in
                guard let self else { return nil }
                // Save All finishes by writing the set it started from; renaming it meanwhile
                // would be lost.
                if self.saver.savingSetID == source.id { return "Save All is saving this set" }
                return self.restore?.rename(source, to: name)
            },
            fit: { [weak self] in self?.listMeasured($0) },
            saver: saver,
            commitSave: { [weak self] in self?.commitSave($0) },
            recaps: recaps))
        window.delegate = self
        window.handleKey = { [weak self] in self?.handleKey($0) ?? false }
        // Following every read only while it can be seen: covered, minimized or
        // closed, it waits, and catches up when it's back.
        occlusion = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                self.setOnScreen(window.isVisible && window.occlusionState.contains(.visible))
            }
        }
        self.window = window
        return window
    }

    // The window ends where the list does: as tall as the list and the title bar, up to
    // the screen's height (then the list scrolls), its top edge kept in place. Only its
    // width is the user's to drag. A height reported during SwiftUI's layout is applied
    // on the next turn, the latest winning.
    private var pendingListHeight: CGFloat?
    private func listMeasured(_ height: CGFloat) {
        let first = pendingListHeight == nil
        pendingListHeight = height
        guard first else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let height = self.pendingListHeight else { return }
            self.pendingListHeight = nil
            self.fitHeight(to: height)
        }
    }

    static func fittedFrame(_ frame: NSRect, listHeight: CGFloat, chrome: CGFloat, visible: NSRect) -> NSRect {
        let height = max(200, min(ceil(listHeight + chrome), visible.height))
        var fitted = NSRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
        if fitted.minY < visible.minY { fitted.origin.y = visible.minY }
        if fitted.maxY > visible.maxY { fitted.origin.y = visible.maxY - height }
        return fitted
    }

    private func fitHeight(to listHeight: CGFloat) {
        guard let window else { return }
        let chrome = window.frame.height - window.contentLayoutRect.height
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let frame = Self.fittedFrame(window.frame, listHeight: listHeight, chrome: chrome, visible: visible)
        window.minSize = NSSize(width: sessionWindowMinWidth, height: frame.height)
        window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: frame.height)
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    func windowWillClose(_ notification: Notification) {
        setOnScreen(false)
        model.selectedID = nil
        onOpenChanged?(false)
    }

    // The toolbar holds only how Save All is going, so the list never moves when it
    // appears.
    private static let outcomeItem = NSToolbarItem.Identifier("saveOutcome")
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.outcomeItem] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.outcomeItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.view = NSHostingView(rootView: SaveOutcome(saver: saver, pause: pause, store: store))
        item.isBordered = false
        return item
    }

    // The menu bar's Restart All and Save All: the heading's buttons, by the same rules,
    // and only while the window is on screen, since the list is current only then.
    var canRestartAll: Bool { isVisible && AllActions.canRestartAll(store: store, pause: pause, model: model, saver: saver) }
    var canSaveAll: Bool { isVisible && AllActions.canSave(store: store, pause: pause, settings: settings, model: model, saver: saver) }
    func restartAll() { if canRestartAll { pause.restartAll(model.sessions) } }
    // ⌘S opens the same name box as the button.
    func saveAll() { if canSaveAll { model.namingSave = true } }

    private func open(_ session: PanelSession) {
        guard session.present else { return }
        store.open(session.tab, in: session.window) {}
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 48 { model.selectedID = nil; return false }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let number = Int(event.charactersIgnoringModifiers ?? ""), (1...9).contains(number) {
            if model.openSessions.indices.contains(number - 1) { open(model.openSessions[number - 1]) }
            return true
        }
        guard event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        if event.keyCode == 125 || event.keyCode == 126 {
            model.moveSelection(event.keyCode == 125 ? 1 : -1); return true
        }
        if event.keyCode == 36, let selected = model.selectableSessions.first(where: { $0.id == model.selectedID }) {
            open(selected); return true
        }
        return false
    }
}

// How a saved tab is named and placed, and whether its session was saved.
enum SavedTab {
    // The tab's name without Claude's activity mark, or the host already shown under it.
    static func name(_ tab: WorkspaceSnapshot.Tab) -> String {
        var name = tab.nameOverride ?? tab.title
        if let first = name.unicodeScalars.first, ["✳", "◐", "◓", "◑", "◒", "·", "✻", "✶"].contains(String(first)),
           name.dropFirst().first == " " { name = String(name.dropFirst(2)) }
        if let host = tab.rejoin?.host, !host.isEmpty, name.hasSuffix(" on " + host), name.count > host.count + 4 {
            name = String(name.dropLast(host.count + 4))
        }
        return name
    }
    static func place(_ tab: WorkspaceSnapshot.Tab) -> String {
        if let host = tab.rejoin?.host, !host.isEmpty { return "on " + host }
        let home = NSHomeDirectory()
        return tab.cwd == home ? "~" : tab.cwd.hasPrefix(home + "/") ? "~" + tab.cwd.dropFirst(home.count) : tab.cwd
    }
    // Whether its session was saved: wrapped up and closed, or disconnected; or not,
    // so it comes back from its last turn.
    static func state(_ tab: WorkspaceSnapshot.Tab) -> (words: String, saved: Bool)? {
        if let conversation = tab.conversation { return conversation.paused ? ("Saved", true) : ("Didn’t save", false) }
        if tab.rejoin != nil { return tab.detached == true ? ("Disconnected", true) : ("Still connected", false) }
        return nil
    }
}

// A set's tabs laid out as the Open Tabs rows are: the Ghostty number where an open row has
// its agent's mark, the icon, the name with its status and recap chevron, the folder or
// "on host" under it, and its own Restore, off while the tab is open again.
struct SavedTabRows: View {
    let offer: RestoreOffer
    @ObservedObject var recaps: RecapStore
    // Another restore or a save is under way: no tab's Restore until it ends.
    var blocked = false
    var restore: (Int) -> Void = { _ in }
    // Offscreen renders only: every recap opened.
    nonisolated(unsafe) static var rendersRecapsOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(offer.snapshot.windows.enumerated()), id: \.offset) { _, window in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(window.tabs.enumerated()), id: \.offset) { index, tab in
                        row(tab, number: index + 1)
                        if index < window.tabs.count - 1 {
                            Divider().padding(.leading, 10 + SessionPanelRow.textInset).padding(.trailing, 10)
                        }
                    }
                }
            }
        }
    }

    // Why its Restore is off, on hover; nil when it's on.
    private func unavailable(_ tab: WorkspaceSnapshot.Tab) -> String? {
        if offer.isOpen(tab) { return "Already open" }
        if offer.running { return "Wait for the restore to finish" }
        if blocked { return "Wait for the other save or restore to finish" }
        if offer.ghosttyClosed { return "Open Ghostty first, or use Restore All" }
        return offer.canRestore(tab) ? nil : "Use Restore All for this tab"
    }

    @ViewBuilder private func row(_ tab: WorkspaceSnapshot.Tab, number: Int) -> some View {
        let agent = tab.conversation?.provider ?? tab.provider ?? tab.remoteAgent
        let id = tab.conversation?.id
        let shownRecap = recaps.recap(id)
        let open = shownRecap != nil && (Self.rendersRecapsOpen || recaps.isOpen(id))
        // An autosave never wrapped anything up: it marks only a tab saved by its own Save
        // before Ghostty closed, never "didn't save", as its counts say nothing of it.
        let state = SavedTab.state(tab).flatMap { offer.source.isSaved || $0.saved ? $0 : nil }
        let item = offer.item(for: tab)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Text("\(number)").font(.system(size: 12)).monospacedDigit().foregroundStyle(.tertiary)
                        .frame(width: SessionPanelRow.dotColumn).accessibilityLabel("Tab \(number)")
                    ZStack(alignment: .bottomTrailing) {
                        if let agent {
                            Image(nsImage: agent.menuImage ?? AgentProvider.emptyMenuImage).resizable().scaledToFit().frame(width: 20, height: 20)
                            if tab.rejoin != nil { SessionPanelRow.remoteBadge.offset(x: 3, y: 3) }
                        } else if tab.rejoin != nil {
                            Image(systemName: "network").font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20, height: 20)
                        } else {
                            Image(nsImage: AgentProvider.emptyMenuImage).resizable().scaledToFit().frame(width: 20, height: 20)
                        }
                    }.frame(width: 20, height: 20).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(SavedTab.name(tab)).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        if let state {
                            Group {
                                if state.saved { SessionPanelRow.pausedDot }
                                else { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Color(nsColor: .systemOrange)) }
                            }.offset(y: SessionPanelRow.statusMarkDrop).hoverTip(state.words).accessibilityLabel(state.words)
                        }
                        if shownRecap != nil, let id {
                            Disclosure(open: open, help: open ? "Hide recap" : "Show recap") {
                                withAnimation(.snappy(duration: 0.2)) { recaps.toggle(id) }
                            }.padding(.leading, 2)
                        }
                    }
                    Text(SavedTab.place(tab)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }.frame(maxWidth: .infinity, alignment: .leading)
                // Only a tab with a session, here or remote, has a Restore of its own;
                // a plain shell comes back with Restore All.
                if tab.conversation != nil || tab.rejoin != nil {
                    if let item, offer.running, offer.restoringItem == item {
                        ProgressView().controlSize(.small).frame(width: 34, height: 22).accessibilityLabel("Restoring " + SavedTab.name(tab))
                    } else {
                        let reason = unavailable(tab)
                        // A disabled button shows no tooltip, so its container carries it.
                        ZStack {
                            Button { if let item { restore(item) } } label: {
                                Image(systemName: SessionRowAction.resume.symbol).font(.system(size: 12)).frame(width: 18, height: 18)
                            }
                            .modifier(ActionButtonStyling())
                            .disabled(reason != nil)
                            .allowsHitTesting(reason == nil)
                            .accessibilityLabel("Restore " + SavedTab.name(tab))
                            .accessibilityHint(reason ?? "")
                        }.hoverTip(reason ?? "Restore this tab")
                    }
                }
            }.frame(minHeight: 34)
            if let shownRecap, open {
                RecapBlock(recap: shownRecap).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, SessionPanelRow.textInset).padding(.trailing, 12).padding(.bottom, 2)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .accessibilityElement(children: .contain)
    }
}


struct SaveCardModifier: ViewModifier {
    let main: Bool
    func body(content: Content) -> some View { SessionPanel.saveCard(main: main, content) }
}


// The small button that opens a recap: on a row, after its status dot, and on the Open
// Tabs heading for all of them. The chevron turns down while open.
// One thing opened in place: a row's recap, or a saved card's list of tabs. A plain
// disclosure chevron, no border, right after the name (on a row, after its status dot).
// The bordered chevron button is only "all": on the Open Tabs heading,
// where it opens every recap.
struct Disclosure: View {
    let open: Bool
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            // The glyph is small; what takes the click is 24 pt square (the
            // Mac's 20 pt minimum), laid out in 16 so the row doesn't move.
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(-4).hoverTip(help).accessibilityLabel(help)
    }
}

struct RecapButton: View {
    let open: Bool
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium)).frame(width: 14, height: 14)
                .rotationEffect(.degrees(open ? 90 : 0))
        }
        .modifier(ActionButtonStyling())
        .hoverTip(help)
        .accessibilityLabel(help)
    }
}

// A recap under its row: set off by a thin rule, like a quotation, with its age after
// it. Three lines at most; the whole of it on hover. The age follows the text on its
// line; when the text is cut short, it stays, beside the last line.
struct RecapBlock: View {
    let recap: Recap
    @ViewState private var fullHeight: CGFloat = 0
    @ViewState private var threeLines: CGFloat = .infinity

    private var inline: Text {
        Text(recap.text).foregroundColor(.primary.opacity(0.82)) + Text("  " + recap.age()).foregroundColor(.secondary)
    }
    // Whether the text and its age fit in three lines, from the two measured below.
    static func fits(full: CGFloat, threeLines: CGFloat) -> Bool { full <= threeLines + 1 }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1).fill(Color(nsColor: .tertiaryLabelColor)).frame(width: 2)
                .accessibilityHidden(true)
            Group {
                if Self.fits(full: fullHeight, threeLines: threeLines) {
                    inline.fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(alignment: .lastTextBaseline, spacing: 6) {
                        Text(recap.text).foregroundColor(.primary.opacity(0.82))
                            .lineLimit(3).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
                        Text(recap.age()).foregroundColor(.secondary).fixedSize()
                    }
                }
            }
            .font(.system(size: 12)).lineSpacing(2)
            // Measured unseen at the same width: the whole recap, and three lines of it.
            .background(GeometryReader { geometry in
                ZStack {
                    inline.fixedSize(horizontal: false, vertical: true)
                        .background(GeometryReader { Color.clear.preference(key: RecapFull.self, value: $0.size.height) })
                    Text("A\nB\nC").fixedSize(horizontal: false, vertical: true)
                        .background(GeometryReader { Color.clear.preference(key: RecapThree.self, value: $0.size.height) })
                }
                .font(.system(size: 12)).lineSpacing(2)
                .frame(width: geometry.size.width).hidden()
            })
            .onPreferenceChange(RecapFull.self) { fullHeight = $0 }
            .onPreferenceChange(RecapThree.self) { threeLines = $0 }
            .hoverTip(recap.text + "\n" + recap.age())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Recap, " + recap.age() + ": " + recap.text)
    }
}
private struct RecapFull: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
private struct RecapThree: PreferenceKey {
    static var defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
}
