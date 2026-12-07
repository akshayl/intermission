import AppKit
import SwiftUI

// 440pt: the Open Tabs heading holds Restart All and Save All, each
// icon plus word, without truncating (measured 434pt); rows have room for
// Restart and Pause side by side.
let sessionPanelWidth: CGFloat = 440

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

// The window itself carries the menu material (see SessionPanelController);
// offscreen renders have no window behind them, so they draw a flat backdrop.
private struct OffscreenBackdropKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var offscreenBackdrop: Bool { get { self[OffscreenBackdropKey.self] } set { self[OffscreenBackdropKey.self] = newValue } }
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
}

@MainActor
final class SessionPanelModel: ObservableObject {
    @Published private(set) var sessions: [PanelSession] = []
    @Published var pinned = false
    // On screen: the orbs animate only then, so a closed menu costs nothing.
    @Published var visible = false
    @Published var selectedID: String?
    @Published var maximumListHeight: CGFloat = 600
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
        let rest = [RestoreSource.saved, .autosaved].compactMap { source in
            restores.first { $0.source == source && !unfinished.map(\.source).contains(source) }
        }
        return unfinished + rest
    }
    var liveAutosave: AutosaveNote? { liveRow(restorable: false) }
    // `restorable`: some open tab is saved in place. This row is the only way
    // to restore them together, so it shows whatever else is offered.
    func liveRow(restorable: Bool) -> AutosaveNote? {
        guard let note = autosave else { return nil }
        if note.warning { return note }
        if note.live && restorable { return note }
        // The user's save stands beside an older autosave of other tabs.
        if note.live && note.saved && !restores.contains(where: { $0.source == .saved }) { return note }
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
    var showSettings: () -> Void
    var quit: () -> Void
    var resize: (CGFloat) -> Void
    var restoreWorkspace: (RestoreSource) -> Void = { _ in }
    var dismissRestore: (RestoreSource) -> Void = { _ in }
    var continueRestore: (RestoreSource) -> Void = { _ in }
    var openGhostty: (RestoreSource) -> Void = { _ in }
    var deleteSaved: () -> Void = {}
    // Pause All: the outcome line under the header.
    var saver: WorkspaceSaver? = nil
    var commitSave: () -> Void = {}
    @ViewState private var listHeight: CGFloat = 100
    @Environment(\.offscreenBackdrop) private var offscreenBackdrop

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                IntermissionMark().fill(.primary).frame(width: 18, height: 18).accessibilityHidden(true)
                // Title and pin share a text baseline, so the pin sits like a letter
                // beside the word rather than floating at the line's centre.
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("Intermission").font(.system(size: 13, weight: .semibold))
                    Button { model.pinned.toggle() } label: {
                        Text(Image(systemName: model.pinned ? "pin.fill" : "pin")).font(.system(size: 13))
                            .foregroundStyle(model.pinned ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Keep open")
                    .accessibilityValue(model.pinned ? "On" : "Off")
                    .hoverTip(model.pinned ? "Let the menu close when you click elsewhere" : "Keep the menu open while working in another app")
                }
                Spacer(minLength: 12)
                // How Save All is going, in the top bar, so the list doesn't move under
                // the pointer.
                if let saver { SaveWorkspaceBar(saver: saver, pause: pause, store: store) }
            }.padding(.horizontal, 16).frame(height: 44)
            Divider()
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
                            // Restart All and Pause All sit on the heading of what they
                            // act on. Small grey, like the row buttons they apply to
                            // every tab.
                            HStack(spacing: 6) {
                                sectionTitle("Open Tabs", symbol: "macwindow")
                                Spacer(minLength: 0)
                                openSessionsActions
                            // More room around the heading and its two buttons.
                            }.padding(.trailing, 10).frame(minHeight: SessionPanel.heading.tabsMinHeight)
                            .padding(.top, SessionPanel.heading.tabsTop).padding(.bottom, SessionPanel.heading.tabsBottom)
                            rows(model.openSessions, numbered: true)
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
                                let hasSaved = model.shownRestores.contains { $0.source == .saved }
                                // The tabs open now lead when they're the save, or hold
                                // saved tabs; an unfinished restore still comes first.
                                let liveLeads = liveRow.map { ($0.saved || hasSavedInPlace) && !hasSaved && !$0.warning } ?? false
                                    && !model.shownRestores.contains(where: \.needsRecovery)
                                if liveLeads, let liveRow { liveCard(liveRow, secondary: false) }
                                ForEach(model.shownRestores, id: \.source) { offer in
                                    RestoreRow(offer: offer, blocked: model.restoreRunning && !offer.running,
                                               secondary: offer.source == .autosaved && (hasSaved || liveLeads),
                                               restore: { restoreWorkspace(offer.source) },
                                               dismiss: { dismissRestore(offer.source) },
                                               continueRestore: { continueRestore(offer.source) },
                                               openGhostty: { openGhostty(offer.source) }, delete: deleteSaved)
                                }
                                if !liveLeads, let liveRow { liveCard(liveRow, secondary: !liveRow.saved && hasSaved) }
                                if !alone.isEmpty { rows(alone, numbered: false).padding(.top, 6) }
                            }
                            // 16 below the tabs; the Ghostty box brings 6 of its own.
                            .padding(.top, SessionPanel.banner(store.inventory) == nil ? SessionPanel.heading.sectionGap : SessionPanel.heading.sectionGap - 6)
                        }
                        if let error = store.actionError { message(error) }
                    }
                    // Room to breathe.
                    .padding(.horizontal, 6).padding(.vertical, 8)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: ListHeight.self, value: geometry.size.height)
                    })
                }
                .frame(height: min(model.maximumListHeight, listHeight))
                .onPreferenceChange(ListHeight.self) { height in
                    guard height > 0 else { return }
                    listHeight = height
                    resize(min(model.maximumListHeight, height) + 86)
                }
                .onChange(of: model.selectedID) { id in if let id { proxy.scrollTo(id) } }
            }
            Divider()
            HStack {
                Button(action: showSettings) { Label("Settings…", systemImage: "gearshape") }
                    .keyboardShortcut(",", modifiers: .command)
                // Settings… and Quit only: the autosave lives in its own row under Saved
                // workspaces.
                Spacer()
                Button("Quit", action: quit).keyboardShortcut("q", modifiers: .command)
                    .disabled(pause.hasWork || model.restoreRunning)
            }.buttonStyle(.borderless).font(.system(size: 12))
                .padding(.horizontal, 16).frame(height: 40)
        }
        .frame(width: sessionPanelWidth)
        .background(offscreenBackdrop ? Color(nsColor: .windowBackgroundColor) : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 11))
    }

    private var canRestartAll: Bool {
        guard store.error == nil, !pause.batchInProgress else { return false }
        if let saver, case .pausing = saver.phase { return false }
        return model.sessions.contains { pause.canRestart($0) || pause.canRestartRemote($0) }
    }

    @ViewBuilder private var openSessionsActions: some View {
        HStack(spacing: 6) {
            Button { pause.restartAll(model.sessions) } label: {
                Label("Restart All", systemImage: SessionRowAction.restart.symbol).labelStyle(.titleAndIcon).imageScale(.small)
            }
            .modifier(ActionButtonStyling(role: .allGrey))
            .disabled(!canRestartAll)
            .hoverTip("Restart every agent tab when it’s idle")
            .accessibilityLabel("Restart All")
            // Always Save All, never a restore.
            Button { commitSave() } label: {
                Label("Save All", systemImage: SessionRowAction.pause.symbol).labelStyle(.titleAndIcon).imageScale(.small)
            }
            // Blue when it can act; grey, not a faded blue, when it can't.
            .modifier(ActionButtonStyling(role: canSave ? .header : .allGrey))
            .disabled(!canSave)
            .hoverTip(model.restoreRunning ? "Restore All is still running" : "Save every tab and close its session. Restore All brings them back.")
            .accessibilityLabel("Save All")
        }
    }

    private func liveCard(_ note: AutosaveNote, secondary: Bool) -> some View {
        LiveAutosaveRow(note: note, secondary: secondary, canRestore: canRestoreInPlace,
                        restore: { pause.resumeAll(model.sessions) })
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

    private var canSave: Bool {
        guard let saver, store.error == nil, !pause.batchInProgress, !pause.restartInProgress, !model.restoreRunning,
              store.inventory?.running == true, (store.inventory?.tabCount ?? 0) > 0 else { return false }
        if case .pausing = saver.phase { return false }
        return SessionPanel.canPauseAll(model.sessions, pause: pause, settings: settings)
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
            return AutosaveNote(text: RestoreOffer.day(saved.savedAt, calendar: calendar), warning: false, help: nil,
                                counts: saving ? counts : RestoreOffer.counts(saved.snapshot), live: true, saved: true,
                                missed: !saving && RestoreOffer.missed(saved.snapshot) > 0)
        }
        guard let savedAt else { return nil }
        return AutosaveNote(text: RestoreOffer.day(savedAt, calendar: calendar), warning: false, help: nil,
                            counts: counts, live: current != nil, blank: current.map { !$0.hasSomethingToReopen } ?? false)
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
            restoreNote: session.present ? session.tab.terminals.first.flatMap { model.restoreNotes[$0.id] } : nil).id(session.id)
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
    var restore: () -> Void = {}
    private var help: String { canRestore ? "Restore these tabs in Ghostty" : SessionPanel.liveAutosaveHelp }

    var body: some View {
        HStack(spacing: 10) {
            SessionPanel.saveKindIcon(paused: note.saved)
            VStack(alignment: .leading, spacing: 3) {
                // Which save and when lead, as on the offer rows.
                Text(note.warning ? "Autosave" : RestoreOffer.headline(saved: note.saved, day: note.text))
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
                    .foregroundStyle(secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                // A warning keeps readable grey text, marked by an orange symbol.
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if note.warning || note.missed {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange)).accessibilityHidden(true)
                    }
                    Text(note.warning ? note.text : note.counts ?? "")
                        .foregroundStyle(note.warning || secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }.font(.system(size: note.warning ? 11 : 12)).hoverTip(note.help ?? "")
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
        .padding(.horizontal, 10).padding(.vertical, 10)
        .modifier(SaveCardModifier(main: note.saved))
    }
}

// One way back to a workspace: Pause All's save ("Paused · Today at 9:41 AM") or the
// autosave ("Autosaved · Today at 9:55 AM"), shown under "Saved workspaces" until
// resumed, dismissed or deleted. "Session" means one conversation; the tabs together are
// a workspace.
struct RestoreRow: View {
    let offer: RestoreOffer
    var blocked = false
    // The autosave shown under Pause All's save is the backup: its Reopen Tabs is grey,
    // so the save's blue one is the main way back.
    var secondary = false
    let restore: () -> Void
    let dismiss: () -> Void
    var continueRestore: () -> Void = {}
    var openGhostty: () -> Void = {}
    var delete: () -> Void = {}
    @ViewState private var confirmingDelete = false
    // Offscreen renders only: show the delete confirmation.
    var showsDeleteConfirmation = false


    // A chevron opens the save's tabs, numbered.
    @ViewState private var namesShown = false
    // Offscreen renders only: draw this save's list opened.
    nonisolated(unsafe) static var rendersNamesFor: RestoreSource? = nil
    private var showsNames: Bool { namesShown || Self.rendersNamesFor == offer.source }
    private var windowTitles: [[String]] { offer.snapshot.windows.map { $0.tabs.map(\.title) } }
    private var saved: Bool { offer.source == .saved }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                SessionPanel.saveKindIcon(paused: saved)
                VStack(alignment: .leading, spacing: 3) {
                    // Which save and when lead; the counts sit under them.
                    HStack(spacing: 5) {
                        Text(offer.headline).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        if !offer.running {
                            Button { withAnimation(.snappy(duration: 0.2)) { namesShown.toggle() } } label: {
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                                    .rotationEffect(.degrees(showsNames ? 90 : 0))
                                    .frame(width: 16, height: 16).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel(showsNames ? "Hide tab names" : "Show tab names")
                            .hoverTip(showsNames ? "Hide tab names" : "Show tab names")
                        }
                    }
                    .foregroundStyle(secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    // The count in primary text, a size up from the grey line: whether
                    // the sessions were wrapped up matters. Orange mark when Pause All
                    // missed some.
                    if offer.running {
                        Text(offer.progress).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if offer.missedSome {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange)).accessibilityHidden(true)
                            }
                            Text(saved ? offer.counts : offer.autosaveCounts).lineLimit(1).truncationMode(.tail)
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
                .accessibilityElement(children: .combine)
                if let action { ZStack(alignment: .trailing) {
                    Color.clear
                    action
                }.frame(width: 120, height: 34) }
            }
            // The list opens under the row's top line, so the icon and Reopen Tabs stay
            // where they were.
            if showsNames, !offer.running {
                TabNamesList(windows: windowTitles).padding(.leading, 30).padding(.top, 2)
            }
            if confirmingDelete || showsDeleteConfirmation {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Delete these saved tabs?").font(.system(size: 13, weight: .semibold))
                    Text("Removes them from this list only. The sessions stay in Claude.")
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
        .modifier(SaveCardModifier(main: offer.source == .saved))
    }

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
        if offer.ghosttyClosed {
            // One click with Ghostty closed: it opens Ghostty, then resumes.
            return AnyView(button("Restore All", SessionRowAction.resume.symbol,
                                  help: "Open Ghostty and restore these tabs", perform: openGhostty)
                .disabled(blocked)
                .accessibilityLabel("Restore All, " + offer.summary))
        }
        // Resume All, as in the header.
        return AnyView(button("Restore All", SessionRowAction.resume.symbol,
                              help: blocked ? "Wait for the other Restore All to finish"
                                : "Restore these tabs in Ghostty", perform: restore)
            .disabled(blocked)
            .accessibilityLabel("Restore All, " + offer.summary))
    }

    private func button(_ title: String, _ symbol: String, help: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Label(title, systemImage: symbol).labelStyle(.titleAndIcon).imageScale(.small) }
            .modifier(ActionButtonStyling(role: blocked || secondary ? .allGrey : .restore)).hoverTip(help)
    }
}

// In the top bar during and after Save All: how it went. "Safe to quit Ghostty" only
// when nothing is still running and the autosave is being kept.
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

@MainActor
final class MenuPanelWindow: NSPanel {
    var handleKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {
        if handleKey?(event) != true { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

// When the menu may be shown at its size. A menu whose content hasn't measured itself
// yet is laid out invisibly first and shown once it has (or after a short wait, at
// whatever size it has then); a size reported while it is open is applied on the next
// turn of the run loop, never inside SwiftUI's own layout pass.
struct PanelReveal: Equatable {
    enum Step: Equatable { case show(CGFloat), layOutHidden, reveal(CGFloat), resize(CGFloat), none }
    private(set) var measured: CGFloat?
    private(set) var waiting = false

    mutating func open() -> Step {
        if let measured { return .show(measured) }
        waiting = true
        return .layOutHidden
    }
    mutating func measure(_ height: CGFloat) -> Step {
        guard height > 0 else { return .none }
        measured = height
        if waiting { waiting = false; return .reveal(height) }
        return .resize(height)
    }
    // The wait ran out with no size: show it as it is.
    mutating func timeout() -> Step {
        guard waiting else { return .none }
        waiting = false
        return .reveal(measured ?? 0)
    }
    mutating func close() { waiting = false }

    // Top-anchored under the menu-bar icon, kept on screen.
    static func frame(height: CGFloat, width: CGFloat, anchor: NSRect, visible: NSRect) -> NSRect {
        let x = min(max(anchor.maxX - width, visible.minX + 8), visible.maxX - width - 8)
        return NSRect(x: x, y: max(visible.minY + 8, anchor.minY - height - 5), width: width, height: height)
    }
}

@MainActor
final class SessionPanelController: NSObject {
    let model = SessionPanelModel()
    private let store: SessionStore
    private let pause: PauseCoordinator
    private let settings: SettingsStore
    private var panel: MenuPanelWindow?
    private var globalClick: Any?
    private var localClick: Any?
    private var resignObserver: NSObjectProtocol?
    private var anchor: NSRect = .zero
    var isVisible: Bool { panel?.isVisible == true && !prewarming }
    var onSettings: (() -> Void)?
    var onQuit: (() -> Void)?
    var restore: RestoreController?
    // The autosave line, read from the workspace store on open and on each update.
    var autosaveNote: () -> AutosaveNote? = { nil }
    lazy var saver: WorkspaceSaver = {
        let saver = WorkspaceSaver()
        // Read what's on disk first, so a stopped restore found after a
        // restart blocks saving over it too.
        saver.replaceBlocked = { [weak self] in
            guard let self, let restore = self.restore else { return nil }
            restore.refresh(self.store.inventory)
            return restore.savedRestoreUnresolved
        }
        // A Resume, Resume All or single Pause ends the last Pause All's line.
        pause.onUserAction = { [weak saver] _ in saver?.endResult() }
        return saver
    }()

    // Pause All: keep the workspace as it is at this moment, durably, then
    // pause every Claude conversation in it.
    private func commitSave() {
        let snapshot = WorkspaceSnapshot.capture(store.inventory, operations: pause.operations,
            ghosttyLaunchedAt: WorkspaceSnapshot.ghosttyLaunchDate(), now: Date().timeIntervalSince1970)
        let sessions = model.sessions
        saver.save(snapshot: snapshot, pauseAll: { [weak self] done in
            guard let self else { return 0 }
            return self.pause.pauseAll(sessions, settings: self.settings, completion: done)
        }, operations: { [weak self] in self?.pause.operations ?? [:] },
           detachedJoins: { [weak self] in self?.pause.detached.values.map(\.join) ?? [] })
        restore?.refresh(store.inventory)
        model.restores = restore?.offers ?? []
    }

    init(store: SessionStore, pause: PauseCoordinator, settings: SettingsStore) {
        self.store = store; self.pause = pause; self.settings = settings
    }

    func toggle(relativeTo button: NSStatusBarButton) {
        if isVisible { close(); return }
        guard let parent = button.window else { return }
        anchor = parent.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = parent.screen ?? NSScreen.main
        model.maximumListHeight = max(100, min(660, (screen?.visibleFrame.height ?? 800) - 130))
        model.update(store.inventory, operations: pause.operations, reset: true)
        restore?.refresh(store.inventory)
        model.restores = restore?.offers ?? []
        model.restoreNotes = restore?.notes ?? [:]
        model.autosave = autosaveNote()
        if prewarming { finishPrewarm() }
        makePanelIfNeeded()
        isOpen = true
        model.visible = true
        switch reveal.open() {
        case .show(let height):
            // Lay out what changed while it was closed before it is seen,
            // and take the size that gives.
            resize(height)
            panel?.contentView?.layoutSubtreeIfNeeded()
            if let changed = pendingHeight { pendingHeight = nil; apply(reveal.measure(changed)) }
            panel?.makeKeyAndOrderFront(nil)
        default:
            // Never measured (clicked before the first read, or before the
            // invisible layout finished): lay it out unseen, then show it.
            guard let panel else { return }
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            resize(panel.frame.height)
            panel.orderFrontRegardless()
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                self.apply(self.reveal.timeout())
            }
        }
        store.startUpdates()
        // A click on the menu-bar icon is left to the icon, which closes the open menu;
        // caught here too, it would close the menu and the icon's own click reopen it.
        // Matched by where the click lands, since the icon's window isn't always the
        // event's.
        globalClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            let point = NSEvent.mouseLocation
            Task { @MainActor in
                guard let self else { return }
                if Self.clickDismisses(at: point, icon: self.anchor, inPanel: false, pinned: self.model.pinned) { self.close() }
            }
        }
        localClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self {
                self.model.selectedID = nil
                let inPanel = event.window === self.panel || (event.window != nil && event.window === button.window)
                if Self.clickDismisses(at: NSEvent.mouseLocation, icon: self.anchor, inPanel: inPanel, pinned: self.model.pinned) { self.close() }
            }
            return event
        }
        resignObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in if self?.model.pinned == false { self?.close() } }
        }
    }

    /// Whether a mouse-down closes the open menu: anywhere but the menu and
    /// its menu-bar icon (the icon toggles it itself), unless pinned.
    static func clickDismisses(at point: NSPoint, icon: NSRect, inPanel: Bool, pinned: Bool) -> Bool {
        !pinned && !inPanel && !icon.insetBy(dx: -2, dy: -2).contains(point)
    }

    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    private func makePanelIfNeeded() {
        guard panel == nil else { return }
        let panel = MenuPanelWindow(contentRect: NSRect(x: 0, y: 0, width: sessionPanelWidth, height: 200),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        // Always drawn as the active window: pinned while another app is in front, macOS
        // would otherwise turn the blue buttons white.
        let hosting = NSHostingView(rootView: SessionPanel(store: store, pause: pause, settings: settings, model: model,
            open: { [weak self] in self?.open($0) },
            showSettings: { [weak self] in self?.closeForSettings(); self?.onSettings?() },
            quit: { [weak self] in self?.onQuit?() },
            resize: { [weak self] in self?.measured($0) },
            restoreWorkspace: { [weak self] in self?.saver.endResult(); self?.restore?.restore($0) },
            dismissRestore: { [weak self] in self?.restore?.dismiss($0) },
            continueRestore: { [weak self] in self?.restore?.continueAfterStop($0) },
            openGhostty: { [weak self] in self?.saver.endResult(); self?.restore?.openGhosttyAndResume($0) },
            deleteSaved: { [weak self] in self?.restore?.deleteSaved() },
            saver: saver,
            commitSave: { [weak self] in self?.commitSave() })
            .environment(\.controlActiveState, .key))
        // The menu material is the window's own content view, rounded with a
        // mask image: the documented setup. Kept active so it doesn't wash
        // out when another app (Ghostty) becomes active while pinned.
        let material = NSVisualEffectView()
        material.material = .menu
        material.blendingMode = .behindWindow
        material.state = .active
        material.maskImage = SessionPanelController.roundedMask(radius: 11)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        material.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: material.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: material.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: material.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: material.bottomAnchor)])
        panel.contentView = material
        panel.handleKey = { [weak self] in self?.handleKey($0) ?? false }
        self.panel = panel
    }

    // A menu built and sized while being shown for the first time comes out with its top
    // cut off; later opens reuse an already laid-out menu and are fine. So lay it out
    // once, invisibly and out of the way, as soon as the first session list arrives.
    private var prewarming = false

    func prewarm() {
        guard panel == nil, store.inventory != nil else { return }
        model.update(store.inventory, operations: pause.operations, reset: true)
        makePanelIfNeeded()
        guard let panel else { return }
        prewarming = true
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            if self?.prewarming == true { self?.finishPrewarm() }
        }
    }

    private var reveal = PanelReveal()
    // Set by toggle when it opens the menu, cleared by close.
    private var isOpen = false
    private var pendingHeight: CGFloat?

    // The content's size, as SwiftUI reports it: applied on the next turn,
    // outside SwiftUI's layout pass, latest size wins.
    private func measured(_ height: CGFloat) {
        let first = pendingHeight == nil
        pendingHeight = height
        guard first else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let height = self.pendingHeight else { return }
            self.pendingHeight = nil
            self.apply(self.reveal.measure(height))
        }
    }

    private func apply(_ step: PanelReveal.Step) {
        guard let panel else { return }
        switch step {
        case .resize(let height):
            resize(height)
        case .reveal(let height):
            if height > 0 { resize(height) }
            panel.contentView?.layoutSubtreeIfNeeded()
            guard !prewarming, isOpen else { return }  // closed meanwhile, or only prewarming
            panel.alphaValue = 1
            panel.ignoresMouseEvents = false
            panel.makeKeyAndOrderFront(nil)
        case .show, .layOutHidden, .none:
            break
        }
    }

    private func finishPrewarm() {
        prewarming = false
        panel?.orderOut(nil)
        panel?.alphaValue = 1
        panel?.ignoresMouseEvents = false
    }

    // Opening Settings closes the menu unless it is pinned. Returns whether it closed.
    @discardableResult
    func closeForSettings() -> Bool {
        guard !model.pinned else { return false }
        close()
        return true
    }

    func close() {
        HoverTip.shared.hide()
        isOpen = false
        model.visible = false
        reveal.close()
        panel?.orderOut(nil)
        panel?.alphaValue = 1
        panel?.ignoresMouseEvents = false
        if let globalClick { NSEvent.removeMonitor(globalClick) }; globalClick = nil
        if let localClick { NSEvent.removeMonitor(localClick) }; localClick = nil
        if let resignObserver { NSWorkspace.shared.notificationCenter.removeObserver(resignObserver) }; resignObserver = nil
        store.stopUpdates()
    }

    private func resize(_ height: CGFloat) {
        guard let panel else { return }
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 800)
        panel.setFrame(PanelReveal.frame(height: height, width: sessionPanelWidth, anchor: anchor, visible: visible), display: true)
    }

    private func open(_ session: PanelSession) {
        guard session.present else { return }
        store.open(session.tab, in: session.window) { [weak self] in
            if self?.model.pinned == false { self?.close() }
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 { close(); return true }
        if event.keyCode == 48 { model.selectedID = nil; return false }
        if event.modifierFlags.contains(.command) {
            if let number = Int(event.charactersIgnoringModifiers ?? ""), (1...9).contains(number), model.openSessions.indices.contains(number - 1) {
                open(model.openSessions[number - 1]); return true
            }
            if event.charactersIgnoringModifiers == "," { close(); onSettings?(); return true }
            if event.charactersIgnoringModifiers == "q" {
                if !pause.hasWork, !model.restoreRunning { onQuit?() }
                return true
            }
        }
        if event.keyCode == 125 || event.keyCode == 126 {
            model.moveSelection(event.keyCode == 125 ? 1 : -1); return true
        }
        if event.keyCode == 36, let selected = model.selectableSessions.first(where: { $0.id == model.selectedID }) {
            open(selected); return true
        }
        return false
    }
}

// The tabs a save holds, one per line, numbered in muted grey as Ghostty
// numbers them: from 1 in each window, a little space between windows.
struct TabNamesList: View {
    let windows: [[String]]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(windows.enumerated()), id: \.offset) { _, titles in
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(index + 1)").monospacedDigit().foregroundStyle(.tertiary).frame(minWidth: 14, alignment: .trailing)
                            Text(title).lineLimit(1).truncationMode(.middle)
                        }.font(.system(size: 12))
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct SaveCardModifier: ViewModifier {
    let main: Bool
    func body(content: Content) -> some View { SessionPanel.saveCard(main: main, content) }
}
