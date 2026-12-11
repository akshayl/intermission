import AppKit
import Foundation

// Runs a RestorePlan in Ghostty: the first saved window's tabs go into the window that's
// open, each other saved window opens as a new one. Tabs come back in order,
// conversation tabs typing their resume command into their own shell. Nothing already
// open is touched or closed, the blank tab Ghostty opens with included. Every create is
// recorded as requested before it is sent. If Ghostty doesn't confirm one, Restore stops
// and never sends it again, so nothing opens twice (the same rule as Resume). Right
// before each conversation tab, what's open is read again, so a conversation opened
// meanwhile isn't opened twice. After the tabs open, each conversation must be seen
// running in its own tab before it counts as restored.
struct RestoreRecord: Codable, Equatable {
    enum State: String, Codable {
        case pending, requested
        case opened      // the tab exists; its conversation not yet seen
        case created     // done: a plain tab, or its conversation seen running
        case check       // the tab exists; its conversation wasn't seen in time
        case uncertain   // Ghostty didn't confirm the create; never re-sent
        case skipped     // already open elsewhere when its turn came
    }
    struct Item: Codable, Equatable {
        let window: Int
        let tab: Int
        var state: State
        var terminalID: String? = nil
        var conversationID: String? = nil
        // The Ghostty window it opened in, so a restore that continues later
        // adds the rest of that window's tabs there.
        var windowID: String? = nil
        // Said on the restored tab's row, or about a tab that wasn't opened.
        var note: String? = nil
    }
    // The snapshot restored, by its capture time (its file name in previous/).
    let snapshot: TimeInterval
    var startedAt: TimeInterval
    // The plan as first made. A later run follows it, so items keep meaning
    // the same tabs; what's open is checked again before each create.
    let plan: RestorePlan
    var items: [Item]
    var dismissed = false
    var finishedAt: TimeInterval? = nil
    // Set on an offer whose record file exists but can't be read: what was
    // already sent is unknown, so nothing is sent at all.
    var unreadable: Bool? = nil

    var finished: Bool { items.allSatisfy { [.created, .check, .skipped].contains($0.state) } }
    // Requested but never confirmed (a quit or a failed save mid-create) is
    // as unknown as uncertain: nothing is sent for it again.
    // Dismissed: the user ended it; it holds nothing up and offers no Continue, though its
    // history stays, so nothing in it is sent again.
    var stopped: Bool { !dismissed && (unreadable == true || items.contains { $0.state == .uncertain || $0.state == .requested }) }
    // The tabs it would open now: not open when it was planned, nor done since.
    var toSend: [RestorePlan.Tab] { items.filter { $0.state == .pending }.map(tab) }
    var tabsOpened: Int { items.filter { [.opened, .created, .check].contains($0.state) }.count }
    // A send it can't vouch for: requested or uncertain (never sent again), or a tab
    // opened whose session hasn't been seen. Any kind of tab, local, remote or plain.
    var outstanding: Bool { !dismissed && (unreadable == true || items.contains { [.requested, .uncertain, .opened].contains($0.state) }) }
    // A tab with a session that isn't open now can be asked again: one restored and
    // closed since, or left out because it was open then. What's open is read again
    // before anything is sent. Plain shells never: nothing tells whether one is open.
    // Nor a tab left to check (unconfirmed, or its session never seen): it was said it
    // wouldn't be opened again.
    // Asked again: it forgets the tab it opened before, so the read before the send
    // counts that tab like any other. If its session is running there again, it isn't
    // opened twice.
    mutating func reopen(_ index: Int) {
        items[index].state = .pending
        items[index].note = nil
        items[index].terminalID = nil
    }
    func reopenable(_ index: Int, open: Set<String>, joins: Set<String>) -> Bool {
        guard [.created, .skipped].contains(items[index].state) else { return false }
        let tab = tab(items[index])
        if let id = tab.conversation?.id { return !open.contains(id) }
        if let command = tab.command { return !joins.contains(command) }
        return false
    }
    var uncertainTitles: [String] { items.filter { $0.state == .uncertain || $0.state == .requested }.map(title) }

    func tab(_ item: Item) -> RestorePlan.Tab { plan.windows[item.window].tabs[item.tab] }
    func title(_ item: Item) -> String { tab(item).title }

    // Conversations whose saved rows must not offer Resume: sent, or waiting
    // to be sent while a restore runs.
    func conversations(in states: Set<State>) -> Set<String> {
        Set(items.filter { states.contains($0.state) }.compactMap(\.conversationID))
    }

    // Notes for restored tabs' rows, by terminal: a conversation that wasn't
    // seen, or what the plan said (not wrapped up, Codex, a missing folder).
    var notes: [String: String] {
        var result: [String: String] = [:]
        for item in items {
            guard let terminal = item.terminalID, item.state != .uncertain else { continue }
            // A refused command's plain shell says why.
            let note = item.state == .check || item.note == RestoreRunner.refusedNote ? item.note : tab(item).note
            if let note { result[terminal] = note }
        }
        return result
    }

    init(snapshot: TimeInterval, plan: RestorePlan, now: TimeInterval) {
        self.snapshot = snapshot
        self.plan = plan
        startedAt = now
        items = plan.windows.enumerated().flatMap { w, window in
            window.tabs.enumerated().map { t, tab in
                tab.alreadyOpen == true
                    ? Item(window: w, tab: t, state: .skipped, conversationID: tab.conversation?.id, note: "Already open in another tab.")
                    : Item(window: w, tab: t, state: .pending, conversationID: tab.conversation?.id)
            }
        }
    }
}

final class RestoreRecords {
    enum Loaded: Equatable { case missing, unreadable, found(RestoreRecord) }
    let directory: URL
    init(directory: URL = WorkspaceSnapshotStore.defaultDirectory.appendingPathComponent("restores", isDirectory: true)) {
        self.directory = directory
    }
    private func url(_ snapshot: TimeInterval) -> URL { directory.appendingPathComponent(String(format: "%.0f.json", snapshot)) }

    // Missing and unreadable are different answers: an unreadable record may
    // hold creates already sent.
    // A record is this save's only if it was made from this very snapshot: the file
    // name keeps whole seconds, so another save in the same second would share it.
    func load(_ snapshot: TimeInterval) -> Loaded {
        let file = url(snapshot)
        guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
        guard let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(RestoreRecord.self, from: data) else { return .unreadable }
        guard abs(record.snapshot - snapshot) < 0.0005 else { return .missing }
        return .found(record)
    }

    func save(_ record: RestoreRecord) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: url(record.snapshot), options: .atomic)
    }

    // Keeps an unreadable record beside the new one rather than over it; a
    // saved workspace's finished restore is kept the same way when it's
    // offered again in a later Ghostty run.
    func setAside(_ snapshot: TimeInterval, now: TimeInterval, label: String = "unreadable") throws {
        let file = url(snapshot)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.moveItem(at: file, to: directory.appendingPathComponent(
            String(format: "%.0f.", snapshot) + label + String(format: "-%.0f.json", now)))
    }
}

// The window that is open as a restore starts: the tabs go there, not in a second window
// beside it.
struct OpenWindow: Equatable {
    var id: String
    let tabs: Int
}

// What Restore asks of Ghostty.
protocol GhosttyCreating {
    // The front window, or nil when none is open.
    func openWindow(launch: String) throws -> OpenWindow?
    // Where that terminal's tab is in its window, from 0.
    func position(of terminal: String, in window: String, launch: String) -> Int?
    // The window that terminal is in now.
    func window(of terminal: String, launch: String) -> String?
    // Returns the new window's ID and its first terminal's ID.
    func newWindow(_ tab: RestorePlan.Tab) throws -> (window: String, terminal: String)
    // Adds a tab at the end of that window; returns its terminal's ID.
    func newTab(_ tab: RestorePlan.Tab, in window: String) throws -> String
    func selectTab(_ index: Int, in window: String) throws
    // Each open tab's conversation, by terminal ID, read fresh.
    func liveConversations() throws -> [String: String]
    // Every open tab as Ghostty shows it now: running, joined, saved in place or not
    // known, all decided from this one read.
    func openTabs() throws -> Inventory
    // Which run of Ghostty is up (its process and start), or nil when none. A restore
    // stays with the run it began in.
    func launch() -> String?
    // The creates, only into that Ghostty run, checked again by the transport itself
    // right before it acts.
    func newWindow(_ tab: RestorePlan.Tab, launch: String) throws -> (window: String, terminal: String)
    func newTab(_ tab: RestorePlan.Tab, in window: String, launch: String) throws -> String
    func selectTab(_ index: Int, in window: String, launch: String) throws
}

extension GhosttyCreating {
    func openWindow(launch: String) throws -> OpenWindow? { nil }
    func position(of terminal: String, in window: String, launch: String) -> Int? { nil }
    func window(of terminal: String, launch: String) -> String? { nil }
    func launch() -> String? { "unknown" }
    func newWindow(_ tab: RestorePlan.Tab, launch: String) throws -> (window: String, terminal: String) {
        guard self.launch() == launch else { throw RestoreError.notSent }
        return try newWindow(tab)
    }
    func newTab(_ tab: RestorePlan.Tab, in window: String, launch: String) throws -> String {
        guard self.launch() == launch else { throw RestoreError.notSent }
        return try newTab(tab, in: window)
    }
    func selectTab(_ index: Int, in window: String, launch: String) throws {
        guard self.launch() == launch else { throw RestoreError.notSent }
        try selectTab(index, in: window)
    }
}

// Tabs saved and still open: their shells hold a saved conversation or a disconnected
// join, so Ghostty shows no session there, but they are open all the same. Without this,
// restoring an older autosave would open a second tab for each.
struct SavedInPlace {
    var operations: [PauseSnapshot] = []
    var detached: [DetachedJoin] = []

    private enum Held: Equatable { case conversation(String), join(String) }

    // What each shell holds now, one thing at most: several saves can share a shell, and
    // only the latest is in it; the rest are Saved Sessions with no tab. Not `certain`
    // when the tab couldn't be told.
    private func held(in inventory: Inventory) -> [(terminal: String, held: Held, certain: Bool)] {
        inventory.windows.flatMap { $0.tabs.flatMap(\.terminals) }.compactMap { terminal in
            if let record = detached.first(where: { $0.terminalID == terminal.id }) {
                let answer = PauseCoordinator.holdsDetached(record, terminal)
                if answer != false { return (terminal.id, .join(record.join.command), answer == true) }
            }
            let possible = operations.map { ($0, $0.holdsShell(terminal)) }.filter { $0.1 != false }
            guard let owner = possible.max(by: { PauseSnapshot.ownsLess($0.0, $1.0) }), let id = owner.0.identity?.sessionID else { return nil }
            return (terminal.id, .conversation(id), owner.1 == true)
        }
    }

    // For the plan: only what is certainly open is left out. The rest stays in
    // it, and is read again before anything is opened.
    func conversations(in inventory: Inventory) -> Set<String> {
        Set(held(in: inventory).compactMap { if $0.certain, case .conversation(let id) = $0.held { return id } else { return nil } })
    }
    func joins(in inventory: Inventory) -> Set<String> {
        Set(held(in: inventory).compactMap { if $0.certain, case .join(let command) = $0.held { return command } else { return nil } })
    }

    // The terminals holding this one now. Throws when one may but can't be told.
    func terminals(holding conversation: String, in inventory: Inventory) throws -> Set<String> { try terminals(.conversation(conversation), inventory) }
    func terminals(holdingJoin command: String, in inventory: Inventory) throws -> Set<String> { try terminals(.join(command), inventory) }
    private func terminals(_ wanted: Held, _ inventory: Inventory) throws -> Set<String> {
        let found = held(in: inventory).filter { $0.held == wanted }
        if !found.contains(where: \.certain), !found.isEmpty { throw RestoreError.couldNotCheck }
        return Set(found.filter(\.certain).map(\.terminal))
    }
}

// Who else may act on a conversation: the saved rows' Resume and Pause.
@MainActor
protocol ConversationReserving: AnyObject {
    // Reserves what it can; returns those with a pause or resume under way.
    func reserve(_ conversations: Set<String>) -> Set<String>
    func release(_ conversations: Set<String>)
    var savedInPlace: SavedInPlace { get }
}
extension ConversationReserving { var savedInPlace: SavedInPlace { SavedInPlace() } }

enum RestoreRunner {
    static let verifySeconds: TimeInterval = 45
    static let refusedNote = "Its saved command isn’t one Intermission reruns, so it opened as a plain shell."

    // The tab as it is sent: a conversation's resume is rebuilt from the
    // conversation itself, never taken from the saved text; any other
    // command must still pass the rejoin check with the current settings,
    // or the tab opens as a plain shell in its folder.
    static func toSend(_ tab: RestorePlan.Tab, rejoinCommands: [String]) -> (tab: RestorePlan.Tab, refused: Bool) {
        var sent = tab
        if let conversation = tab.conversation {
            sent.command = RestorePlan.resumeCommand(conversation)
            return (sent, false)
        }
        guard let command = tab.command else { return (sent, false) }
        if RemoteJoin.isSafeToType(command, rejoinCommands: rejoinCommands) { return (sent, false) }
        sent.command = nil
        return (sent, true)
    }
    static var checkAttempts = 15
    static var checkEvery: TimeInterval = 2
    // "Ghostty isn't running" before a create: nothing was sent, so it is asked again a
    // few times before the restore stops.
    static var sendAttempts = 5

    // Runs what is still pending, then waits for each opened conversation.
    // Throws only when it stopped with nothing sent for the current item
    // (Ghostty gone, or what's open couldn't be read); the record is saved.
    static func run(record initial: RestoreRecord, ghostty: GhosttyCreating,
                    save: (RestoreRecord) throws -> Void, progress: (RestoreRecord) -> Void = { _ in },
                    verifyFor: TimeInterval = verifySeconds, pollEvery: TimeInterval = 1,
                    now: () -> TimeInterval = { Date().timeIntervalSince1970 },
                    sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                    rejoinCommands: [String] = AppSettings.rejoinCommands(),
                    savedInPlace: () -> SavedInPlace = { SavedInPlace() },
                    only: Int? = nil) throws -> RestoreRecord {
        var record = initial
        // One tab's own Restore: that item alone; the rest are left as they are.
        func wanted(_ index: Int) -> Bool { only.map { $0 == index } ?? true }
        guard record.unreadable != true else { return record }
        func commit() throws { try save(record); progress(record) }
        // The Ghostty run this restore works in (process and start). A
        // different run (Ghostty quit and opened again) stops it with nothing
        // sent; no run seen is asked again, never taken as the same run. Until
        // one is first seen, before anything is sent, there is nothing pinned.
        var pinned = ghostty.launch()
        func otherLaunch() -> Bool {
            guard let now = ghostty.launch() else { return false }
            if pinned == nil { pinned = now }
            return now != pinned
        }
        // Whether a tab's conversation or join is open: running, or saved in a tab that
        // is still there. One fresh read decides all of it, tried for about 30 s; nil
        // when it couldn't be told. What's saved is asked before and after the read: an
        // answer that changed meanwhile is no answer.
        func isOpen(_ what: String, running: (Inventory) throws -> Bool, saved: (SavedInPlace, Inventory) throws -> Bool) -> Bool? {
            for attempt in 1...checkAttempts {
                do {
                    let before = savedInPlace()
                    let tabs = try ghostty.openTabs()
                    let after = savedInPlace()
                    if try running(tabs) { return true }
                    let kept = try saved(after, tabs)
                    if try saved(before, tabs) != kept { throw RestoreError.couldNotCheck }
                    return kept
                } catch {
                    AppLog.write("restore: couldn't check open \(what) (attempt \(attempt) of \(checkAttempts)): \(error)")
                    if attempt < checkAttempts { sleep(checkEvery) }
                }
            }
            return nil
        }
        func conversationIsOpen(_ id: String) -> Bool? {
            // Claude tabs this restore opened, their conversations still
            // launching, don't count as unknown.
            let starting = Set(record.items.filter { $0.state == .opened || $0.state == .created }.compactMap(\.terminalID))
            return isOpen("conversations", running: { try GhosttyScripting.conversations(in: $0, starting: starting).values.contains(id) },
                          saved: { try !$0.terminals(holding: id, in: $1).isEmpty })
        }
        // In a tab this restore didn't open: two saved tabs can hold one join,
        // so its own don't count.
        func joinIsOpen(_ command: String) -> Bool? {
            let ours = Set(record.items.compactMap(\.terminalID))
            return isOpen("joined tabs", running: { try GhosttyScripting.joins(in: $0, ours: ours).contains { $0.value == command && !ours.contains($0.key) } },
                          saved: { try !$0.terminals(holdingJoin: command, in: $1).subtracting(ours).isEmpty })
        }

        for (w, window) in record.plan.windows.enumerated() {
            var windowID = record.items.last { $0.window == w && $0.windowID != nil }?.windowID
            var openedHere = false
            // Carried on after a stop: what else is in its window isn't known.
            var carriedOn = windowID != nil
            // The first saved window goes into the one that's open. Any more
            // open as new ones, and so does the rest of a restore carried on
            // after a stop whose window is already known.
            var joined: OpenWindow?
            if w == 0, windowID == nil, record.items.indices.contains(where: { i in
                record.items[i].window == w && record.items[i].state == .pending && wanted(i) }), let run = pinned {
                joined = try? ghostty.openWindow(launch: run)
                windowID = joined?.id
            }
            for (t, tab) in window.tabs.enumerated() {
                guard let index = record.items.firstIndex(where: { $0.window == w && $0.tab == t }), wanted(index) else { continue }
                switch record.items[index].state {
                case .opened, .created, .check, .skipped: continue
                case .requested, .uncertain:
                    // Sent before and never confirmed (Intermission quit mid-create,
                    // or a stop): never sent again.
                    record.items[index].state = .uncertain
                    try commit()
                    return record
                case .pending: break
                }
                if let conversation = tab.conversation {
                    // Never open a conversation twice, so what's open is read first.
                    // Right after a Mac restart Claude can be slow to list itself, so a
                    // failed read is tried again for about 30 s; tabs this restore
                    // opened count as their own conversation meanwhile.
                    guard let open = conversationIsOpen(conversation.id) else { try commit(); throw RestoreError.couldNotCheck }
                    if open {
                        record.items[index].state = .skipped
                        record.items[index].note = "Already open in another tab."
                        try commit()
                        continue
                    }
                }
                if tab.conversation == nil, let command = tab.command {
                    // The same for a joined tab.
                    guard let open = joinIsOpen(command) else { try commit(); throw RestoreError.couldNotCheck }
                    if open {
                        record.items[index].state = .skipped
                        record.items[index].note = "Already open in another tab."
                        try commit()
                        continue
                    }
                }
                // What is typed is decided here, at the send, with today's settings: a
                // journal saved earlier (a stopped restore found later, or one written
                // before a check existed) or a setting changed since can't slip a
                // command through.
                let (tab, refused) = Self.toSend(tab, rejoinCommands: rejoinCommands)
                if refused {
                    record.items[index].note = Self.refusedNote
                    AppLog.write("restore: \(tab.title): saved command not one Intermission reruns; opened as a plain shell")
                }
                if otherLaunch() {
                    try commit()
                    throw RestoreError.notSent
                }
                record.items[index].state = .requested
                try save(record)
                var sendAttempt = 1
                var alreadyOpen = false
                send: while true {
                // The deciding check, after every read and save above: the pinned run,
                // known, right before the create.
                let current = ghostty.launch()
                if let current, pinned == nil { pinned = current }
                if let current, current != pinned {
                    record.items[index].state = .pending
                    try commit()
                    throw RestoreError.notSent
                }
                do {
                    guard let run = current else { throw RestoreError.notSent }
                    if let existing = windowID {
                        do {
                            record.items[index].terminalID = try ghostty.newTab(tab, in: existing, launch: run)
                            // A lone window may be known by another ID once it
                            // has a second tab; the rest follow the first one in.
                            if joined?.id == existing, let terminal = record.items[index].terminalID,
                               let now = ghostty.window(of: terminal, launch: run) {
                                windowID = now
                                joined?.id = now
                            }
                            record.items[index].windowID = windowID
                        } catch RestoreError.windowGone {
                            // Closed since an earlier run; nothing was created. The rest
                            // of this window's tabs go in a new one.
                            windowID = nil
                            joined = nil
                            carriedOn = false
                        }
                    }
                    if windowID == nil {
                        let created = try ghostty.newWindow(tab, launch: run)
                        windowID = created.window
                        record.items[index].windowID = created.window
                        record.items[index].terminalID = created.terminal
                    }
                    record.items[index].state = tab.conversation == nil ? .created : .opened
                    openedHere = true
                    break send
                } catch RestoreError.notSent {
                    // Nothing was sent: safe to ask again, in the same Ghostty run, and
                    // only if the conversation or join still isn't open.
                    AppLog.write("restore: Ghostty not seen before \(tab.title) (attempt \(sendAttempt) of \(sendAttempts))")
                    if sendAttempt < sendAttempts {
                        sendAttempt += 1
                        sleep(checkEvery)
                        if !otherLaunch() {
                            let open: Bool?
                            if let conversation = tab.conversation { open = conversationIsOpen(conversation.id) }
                            else if let command = tab.command { open = joinIsOpen(command) }
                            else { open = false }
                            guard let open else {
                                record.items[index].state = .pending
                                try commit()
                                throw RestoreError.couldNotCheck
                            }
                            if !open { continue send }
                            alreadyOpen = true
                            break send
                        }
                    }
                    record.items[index].state = .pending
                    try commit()
                    throw RestoreError.notSent
                } catch {
                    record.items[index].state = .uncertain
                    try commit()
                    return record
                }
                }
                if alreadyOpen {
                    record.items[index].state = .skipped
                    record.items[index].note = "Already open in another tab."
                }
                try commit()
            }
            // Select the saved tab once its window is complete, on the run that
            // completed it, counting the tabs opened in that same Ghostty window.
            let windowItems = record.items.filter { $0.window == w }
            if openedHere, let selected = window.selectedTab,
               windowItems.allSatisfy({ ![.pending, .requested, .uncertain].contains($0.state) }),
               let chosen = windowItems.first(where: { $0.tab == selected }), chosen.state != .skipped,
               let target = chosen.windowID {
                if let run = pinned {
                    // Found by its own terminal: tabs may have been there before, also
                    // before a restore that is being carried on. Not found there, it's
                    // counted only in a window this run read or made; otherwise no tab
                    // is selected, not a wrong one.
                    let counted = (joined?.tabs ?? 0) + windowItems.filter { $0.tab < selected && $0.windowID == target && $0.state != .skipped }.count
                    if let position = chosen.terminalID.flatMap({ ghostty.position(of: $0, in: target, launch: run) }) ?? (carriedOn ? nil : counted) {
                        try? ghostty.selectTab(position, in: target, launch: run)
                    }
                }
            }
        }

        // Each opened conversation must show up running in its own tab.
        let deadline = now() + verifyFor
        while record.items.contains(where: { $0.state == .opened }) {
            if let live = try? ghostty.liveConversations() {
                var changed = false
                for index in record.items.indices where record.items[index].state == .opened {
                    if let terminal = record.items[index].terminalID, live[terminal] == record.items[index].conversationID {
                        record.items[index].state = .created
                        changed = true
                    }
                }
                if changed { try commit() }
            }
            if !record.items.contains(where: { $0.state == .opened }) || now() >= deadline { break }
            sleep(pollEvery)
        }
        for index in record.items.indices where record.items[index].state == .opened {
            // The tab exists, so trying again would open a second one.
            record.items[index].state = .check
            record.items[index].note = "Couldn’t confirm this session started. Check this tab."
        }
        if record.finished { record.finishedAt = record.finishedAt ?? now() }
        try commit()
        return record
    }

    // "Continue" after a stop: the unconfirmed tabs are left as they are (never
    // sent again) and the rest of the plan can run.
    static func acceptUncertain(_ record: RestoreRecord) -> RestoreRecord {
        var record = record
        for index in record.items.indices where [.uncertain, .requested].contains(record.items[index].state) {
            record.items[index].state = .check
            record.items[index].note = "Couldn’t confirm this tab opened, so it wasn’t opened again."
        }
        return record
    }
}

// Ghostty's scripting for a restore: Apple Events addressed to the pinned
// Ghostty process (GhosttyEvents), names and paths sent as values, never
// parsed as script.
struct GhosttyScripting: GhosttyCreating {
    var timeout: TimeInterval = 20

    static func input(_ tab: RestorePlan.Tab) -> String { tab.command.map { $0 + "\r" } ?? "" }

    // `tell application` would start Ghostty again if it had quit; a restore
    // never relaunches it. Checked before anything is sent.
    private func requireGhostty() throws {
        if !GhosttyRunning.check() { throw RestoreError.notSent }
    }

    func launch() -> String? { GhosttyRunning.launch() }

    // Every change goes to the one Ghostty process the restore pinned, addressed by its
    // process ID: nothing reaches another run of Ghostty, and nothing can launch it. If
    // that process has gone, the event isn't delivered and nothing was sent; any failure
    // once a create was sent is uncertain, and never sent again.
    private static func pinned(_ launch: String) throws -> GhosttyEvents {
        guard let events = GhosttyEvents(launch: launch), GhosttyRunning.launch() == launch else { throw RestoreError.notSent }
        return events
    }

    private static func beforeCreate<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch GhosttyEvents.Failure.notDelivered { throw RestoreError.notSent } catch { throw RestoreError.unconfirmed }
    }

    private static func afterCreate<T>(_ body: () throws -> T?) throws -> T {
        do { if let value = try body() { return value } } catch {}
        throw RestoreError.unconfirmed
    }

    private static func create(_ events: GhosttyEvents, _ body: () throws -> NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        do { return try body() } catch GhosttyEvents.Failure.notDelivered { throw RestoreError.notSent } catch { throw RestoreError.unconfirmed }
    }

    func newWindow(_ tab: RestorePlan.Tab, launch: String) throws -> (window: String, terminal: String) {
        let events = try Self.pinned(launch)
        let config = try Self.beforeCreate { try events.configuration(folder: tab.folder, input: Self.input(tab)) }
        let window = try Self.create(events) { try events.newWindow(configuration: config) }
        return try Self.afterCreate {
            guard let windowID = try events.get(GhosttyEvents.property("ID  ", of: window))?.stringValue,
                  let newTab = try events.get(GhosttyEvents.property("GWsT", of: window)) else { return nil }
            if let name = tab.nameOverride, !name.isEmpty { try events.setNameOverride(name, of: newTab) }
            guard let terminal = try events.firstTerminalID(of: newTab), !windowID.isEmpty, !terminal.isEmpty else { return nil }
            return (windowID, terminal)
        }
    }

    // A Ghostty that has only just started may not have drawn its first window
    // yet (Restore Tabs opened it): wait a moment for it, so the tabs don't
    // end up in a second one.
    func openWindow(launch: String) throws -> OpenWindow? {
        let events = try Self.pinned(launch)
        let started = launch.split(separator: "@").dropFirst().first.flatMap { TimeInterval($0) }
        while true {
            let open = try Self.beforeCreate { () -> OpenWindow? in
                guard let window = try events.windowIDs().isEmpty ? nil : events.frontWindowID(), !window.isEmpty else { return nil }
                let tabs = try events.tabIDs(in: window)
                return tabs.isEmpty ? nil : OpenWindow(id: window, tabs: tabs.count)
            }
            if let open { return open }
            guard let started, Date().timeIntervalSince1970 - started < Self.firstWindowWait else { return nil }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }
    static let firstWindowWait: TimeInterval = 5

    func position(of terminal: String, in window: String, launch: String) -> Int? {
        guard let events = try? Self.pinned(launch), let tabs = try? events.tabIDs(in: window) else { return nil }
        return tabs.firstIndex { ((try? events.terminalIDs(in: Self.tab($0, in: window))) ?? []).contains(terminal) }
    }

    func window(of terminal: String, launch: String) -> String? {
        guard let events = try? Self.pinned(launch), let windows = try? events.windowIDs() else { return nil }
        return windows.first { window in
            ((try? events.terminalIDs(in: GhosttyEvents.element("Gwnd", id: window, of: nil))) ?? []).contains(terminal)
        }
    }

    private static func tab(_ id: String, in window: String) -> NSAppleEventDescriptor {
        GhosttyEvents.element("Gtab", id: id, of: GhosttyEvents.element("Gwnd", id: window, of: nil))
    }

    // Ghostty inserts after the selected tab; the last one is selected first
    // so tabs come back in order. A window that's gone answers before any
    // change.
    func newTab(_ tab: RestorePlan.Tab, in window: String, launch: String) throws -> String {
        let events = try Self.pinned(launch)
        let windows = try Self.beforeCreate { try events.windowIDs() }
        guard windows.contains(window) else { throw RestoreError.windowGone }
        let windowSpec = GhosttyEvents.element("Gwnd", id: window, of: nil)
        try Self.beforeCreate { try events.select(tab: GhosttyEvents.element("Gtab", index: -1, of: windowSpec)) }
        let config = try Self.beforeCreate { try events.configuration(folder: tab.folder, input: Self.input(tab)) }
        let newTab = try Self.create(events) { try events.newTab(in: windowSpec, configuration: config) }
        return try Self.afterCreate {
            if let name = tab.nameOverride, !name.isEmpty { try events.setNameOverride(name, of: newTab) }
            guard let terminal = try events.firstTerminalID(of: newTab), !terminal.isEmpty else { return nil }
            return terminal
        }
    }

    func selectTab(_ index: Int, in window: String, launch: String) throws {
        let events = try Self.pinned(launch)
        try Self.beforeCreate {
            guard try events.windowIDs().contains(window) else { return }
            try events.select(tab: GhosttyEvents.element("Gtab", index: Int32(index + 1), of: GhosttyEvents.element("Gwnd", id: window, of: nil)))
        }
    }

    // Only the pinned forms above are ever used; these never address Ghostty
    // by name.
    func newWindow(_ tab: RestorePlan.Tab) throws -> (window: String, terminal: String) { throw RestoreError.notSent }
    func newTab(_ tab: RestorePlan.Tab, in window: String) throws -> String { throw RestoreError.notSent }
    func selectTab(_ index: Int, in window: String) throws { throw RestoreError.notSent }

    // The same read the menu uses (this app's own --probe), so a conversation
    // counts as open exactly when the menu would show it running.
    func liveConversations() throws -> [String: String] { try Self.conversations(in: probe()) }

    func openTabs() throws -> Inventory { try probe() }

    static func joins(in inventory: Inventory, ours: Set<String>) throws -> [String: String] {
        // Not listed at all (an unknown read) is as unknown as unreadable.
        guard let unresolved = inventory.unresolvedTerminals, Set(unresolved).subtracting(ours).isEmpty else { throw RestoreError.couldNotCheck }
        return Dictionary(inventory.windows.flatMap { $0.tabs.flatMap(\.terminals) }.compactMap { terminal in
            terminal.remote.map { (terminal.id, $0.command) }
        }, uniquingKeysWith: { first, _ in first })
    }

    private func probe() throws -> Inventory {
        try requireGhostty()
        guard let executable = Bundle.main.executableURL else { throw RestoreError.couldNotCheck }
        let data = try run(executable, ["--probe"])
        do { return try JSONDecoder().decode(Inventory.self, from: data) } catch {
            AppLog.write("probe: unreadable output (\(data.count) bytes): \(error)")
            throw RestoreError.couldNotCheck
        }
    }

    // A tab running Claude whose conversation wasn't identified (Claude's
    // own list failed, or it's just starting) could be the one about to be
    // opened, so an incomplete read doesn't count.
    static func conversations(in inventory: Inventory, starting: Set<String> = []) throws -> [String: String] {
        let terminals = inventory.windows.flatMap { $0.tabs.flatMap(\.terminals) }
        let unknown = terminals.filter { $0.provider == .claude && $0.sessionID == nil && !starting.contains($0.id) }
        if inventory.claudeIdentityComplete == false, !unknown.isEmpty {
            AppLog.write("probe: Claude tabs without a known conversation: \(unknown.map(\.id).joined(separator: ", "))")
            throw RestoreError.couldNotCheck
        }
        var result: [String: String] = [:]
        for terminal in terminals {
            if let id = terminal.sessionID { result[terminal.id] = id }
        }
        return result
    }

    private func run(_ executable: URL, _ arguments: [String], failure: RestoreError = .couldNotCheck) throws -> Data {
        let child = Process()
        child.executableURL = executable
        child.arguments = arguments
        let output = Pipe()
        child.standardOutput = output
        let errors = Pipe()
        child.standardError = errors
        // Set before launch, so a quick exit can't be missed. Output is drained
        // on its own thread, so neither a full pipe nor a hang outlasts the limit.
        let finished = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in finished.signal() }
        try child.run()
        let drained = DispatchSemaphore(value: 0)
        var data = Data()
        DispatchQueue.global().async { data = output.fileHandleForReading.readDataToEndOfFile(); drained.signal() }
        var errorText = Data()
        let errorsDrained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { errorText = errors.fileHandleForReading.readDataToEndOfFile(); errorsDrained.signal() }
        let name = executable.lastPathComponent + " " + (arguments.first ?? "")
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            child.terminate()
            AppLog.write("\(name): no answer in \(Int(timeout)) s; stopped")
            throw failure
        }
        _ = drained.wait(timeout: .now() + 2)
        _ = errorsDrained.wait(timeout: .now() + 2)
        guard child.terminationStatus == 0 else {
            AppLog.write("\(name): exit \(child.terminationStatus): " + String(decoding: errorText.prefix(2000), as: UTF8.self))
            throw failure
        }
        return data
    }
}

enum RestoreError: LocalizedError, Equatable {
    case unconfirmed, notSent, couldNotCheck, windowGone
    var errorDescription: String? {
        switch self {
        case .unconfirmed: return "Ghostty didn’t confirm a tab, so Restore All stopped. Nothing was opened twice."
        case .notSent: return "Ghostty closed before Restore All finished. Open Ghostty to restore the rest."
        case .couldNotCheck: return "Couldn’t check which sessions are open; try again."
        case .windowGone: return "The restored window was closed."
        }
    }
}


// Which save a restore comes from: the one Pause All kept, or the autosave of the last
// Ghostty run.
// Which offer: the autosave, or one of the user's named sets, by the set's id. The set
// that was the one save before sets had names keeps the id "saved", so `.saved` is it.
struct RestoreSource: Hashable, CustomStringConvertible {
    let id: String
    static let autosaved = RestoreSource(id: "autosaved")
    static let saved = RestoreSource(id: SavedWorkspaceStore.firstSetID)
    static func set(_ id: String) -> RestoreSource { RestoreSource(id: id) }
    var isSaved: Bool { self != .autosaved }
    var rawValue: String { id }
    var description: String { id }
}

// What the menu shows about one restore, until it's done or dismissed.
struct RestoreOffer: Equatable {
    let snapshot: WorkspaceSnapshot
    var record: RestoreRecord
    var source: RestoreSource = .autosaved
    // The saved workspace's name.
    var name: String? = nil
    var running = false
    // The one tab being restored by its own Restore; nil for Restore All.
    var restoringItem: Int? = nil
    // A set listed with nothing Restore All would open: its Restore All is off, and says why.
    var nothingToRestore = false
    // Why, in its hover: "all open" isn't always true.
    var nothingToRestoreReason: String {
        if record.dismissed { return "Restore All was cleared for these tabs. It can run again after Ghostty restarts." }
        let sessions = snapshot.windows.flatMap(\.tabs).filter { $0.conversation != nil || $0.rejoin != nil }
        if !sessions.isEmpty, sessions.allSatisfy(isOpen) { return "All of these tabs are open" }
        return "Restore All already opened these tabs; any it couldn't confirm aren't opened again"
    }
    var error: String? = nil
    // What's open now, saved in place included: a saved tab holding one of these is
    // already open, and its own Restore is off.
    var openConversations: Set<String> = []
    var openJoins: Set<String> = []
    // A set's: when Save All finished with it, if it did.
    var finishedAt: TimeInterval? = nil
    // Ghostty isn't running: Resume All opens it first.
    var ghosttyClosed = false
    // That one-click Resume All is waiting for Ghostty to open, or it gave up.
    var launching = false
    var launchFailed = false
    static let launchFailedNote = "Ghostty didn’t open, so nothing was restored."
    static let openingGhostty = "Opening Ghostty…"

    var plan: RestorePlan { record.plan }
    var stopped: Bool { record.stopped }
    // A restore under way, or one with a send it can't vouch for (or a record it can't
    // read): its holds stand and its row must be reachable. Tabs restored one at a time,
    // or left out as open, aren't that. One predicate for the controller's admission
    // and the menu's listing.
    var needsRecovery: Bool { running || launching || record.outstanding || record.stopped }
    var canContinue: Bool { record.unreadable != true && record.stopped }
    // Nothing of a restore is left unconfirmed: the set can be deleted or saved over. A
    // tab restored on its own leaves nothing behind once it's seen running.
    var settled: Bool {
        !running && !launching && !record.stopped && !record.outstanding
    }

    // A saved tab is open now: its session, or its remote session, is in a tab.
    func isOpen(_ tab: WorkspaceSnapshot.Tab) -> Bool {
        if let id = tab.conversation?.id { return openConversations.contains(id) }
        if let command = tab.rejoin?.command { return openJoins.contains(command) }
        return false
    }
    // The restore item for a saved tab with a session, local or remote; plain tabs have
    // none of their own.
    func item(for tab: WorkspaceSnapshot.Tab) -> Int? {
        record.items.firstIndex { item in
            let planned = record.tab(item)
            if let id = tab.conversation?.id { return planned.conversation?.id == id }
            if tab.conversation == nil, let command = tab.rejoin?.command { return planned.conversation == nil && planned.command == command }
            return false
        }
    }
    // Its own Restore can run: not open, planned, and nothing about it unconfirmed.
    func canRestore(_ tab: WorkspaceSnapshot.Tab) -> Bool {
        guard !running, !launching, !ghosttyClosed, !record.stopped, !record.dismissed, record.unreadable != true, !isOpen(tab),
              let index = item(for: tab) else { return false }
        return record.items[index].state == .pending || record.reopenable(index, open: openConversations, joins: openJoins)
    }

    var message: String? {
        if record.unreadable == true {
            return "Intermission can’t tell which of these tabs it already opened, so it stopped. Check Ghostty, then Dismiss."
        }
        // Dismissed: that attempt is over, and so is what it said.
        if record.dismissed { return nil }
        if let first = record.uncertainTitles.first {
            return "Ghostty didn’t confirm the “\(first)” tab, so Restore All stopped. Look for it in Ghostty, then choose Continue to open the rest; “\(first)” won’t be opened again."
        }
        if launchFailed { return Self.launchFailedNote }
        return error
    }

    // "Session" means one conversation; the set of tabs is a workspace. Pause All keeps
    // one, with no name. One row, always "Autosaved".
    var title: String { source.isSaved ? "Saved" : "Autosaved" }

    var counts: String { source.isSaved ? Self.counts(snapshot) : autosaveCounts }

    // Every session together, local and remote. A remote one is paused when Pause All
    // disconnected it; a plain shell is only a tab.
    static func counts(_ snapshot: WorkspaceSnapshot) -> String {
        let n = tally(snapshot)
        return counts(tabs: n.tabs, missed: n.sessions - n.paused)
    }
    static func tally(_ snapshot: WorkspaceSnapshot) -> (tabs: Int, paused: Int, sessions: Int) {
        let tabs = snapshot.windows.flatMap(\.tabs)
        let local = tabs.compactMap(\.conversation)
        let remote = tabs.filter { $0.conversation == nil && $0.rejoin != nil }
        return (tabs.count, local.filter(\.paused).count + remote.filter { $0.detached == true }.count, local.count + remote.count)
    }
    // A row called Saved has nothing to add about its sessions but the ones that didn't
    // save, which get an orange mark. An autosave never wrapped anything up, so it gives
    // its tabs alone.
    static func missed(_ snapshot: WorkspaceSnapshot) -> Int {
        let n = tally(snapshot)
        return n.sessions - n.paused
    }
    var missedSome: Bool { source.isSaved && Self.missed(snapshot) > 0 }
    static func counts(tabs: Int, missed: Int) -> String {
        counts(tabs: tabs) + (missed > 0 ? " · \(missed) didn’t save" : "")
    }
    var autosaveCounts: String { Self.counts(tabs: snapshot.tabCount) }

    // "5 tabs". The other counts are accepted but not shown.
    static func counts(tabs: Int, conversations: Int = 0, remote: Int = 0) -> String {
        "\(tabs) \(tabs == 1 ? "tab" : "tabs")"
    }

    // "Today at 9:41 AM · 5 tabs" for both a save and an autosave: the time it was last
    // saved, so the newer one shows at a glance.
    var summary: String { saidWhen + " · " + counts }
    var saidWhen: String {
        source.isSaved ? Self.day(finishedAt ?? snapshot.capturedAt) : Self.day(snapshot.endedAt ?? snapshot.capturedAt)
    }

    // The counts are the row's title; under it "Autosaved today at 1:05 AM".
    var autosavedLine: String { source.isSaved ? Self.paused(saidWhen) : Self.autosaved(saidWhen) }
    // Save All's row says "Saved today at 2:10 PM".
    static func paused(_ day: String) -> String { "Saved" + autosaved(day).dropFirst("Autosaved".count) }
    static func autosaved(_ day: String) -> String { "Autosaved " + lowered(day) }
    static func lowered(_ day: String) -> String {
        day.hasPrefix("Today") || day.hasPrefix("Yesterday") ? day.prefix(1).lowercased() + day.dropFirst() : day
    }
    // What made the save leads the row, with its time: "Saved today at 2:10 PM" or
    // "Autosaved today at 3:53 PM"; the counts go under it.
    static func headline(saved: Bool, day: String) -> String { (saved ? "Saved " : "Autosaved ") + lowered(day) }
    var headline: String { Self.headline(saved: source.isSaved, day: saidWhen) }

    // "Today at 9:41 AM", "Yesterday at…", "Nov 18 at…": on a line of its own.
    static func day(_ time: TimeInterval, calendar: Calendar = .current) -> String {
        let phrase = when(time, calendar: calendar)
        return calendar.isDateInToday(Date(timeIntervalSince1970: time)) ? "Today " + phrase
            : phrase.prefix(1).uppercased() + phrase.dropFirst()
    }

    static func when(_ time: TimeInterval, calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: time)
        let clock = date.formatted(.dateTime.hour().minute())
        if calendar.isDateInToday(date) { return "at " + clock }
        if calendar.isDateInYesterday(date) { return "yesterday at " + clock }
        return date.formatted(.dateTime.month(.abbreviated).day()) + " at " + clock
    }

    var progress: String {
        if let restoringItem, record.items.indices.contains(restoringItem) {
            return "Restoring " + record.title(record.items[restoringItem]) + "…"
        }
        let toOpen = record.items.filter { $0.state != .skipped }.count
        return record.items.contains { $0.state == .pending || $0.state == .requested }
            ? "Restoring \(min(record.tabsOpened + 1, toOpen)) of \(toOpen)…"
            : "Waiting for sessions to start…"
    }

    // Nil when there's nothing to offer. A new restore is offered only when
    // it would bring a conversation back (or the save holds plain tabs
    // only): a workspace whose conversations are all open already isn't.
    static func candidate(previous: WorkspaceSnapshot?, record: RestoreRecords.Loaded, inventory: Inventory?,
                          source: RestoreSource = .autosaved, name: String? = nil, savedInPlace: SavedInPlace = SavedInPlace(),
                          folderExists: ((String) -> Bool)? = nil, now: TimeInterval) -> RestoreOffer? {
        guard let previous, let inventory else { return nil }
        // Saved and still open counts as open: its own card restores it there.
        let open = Set(inventory.windows.flatMap { $0.tabs.flatMap { $0.terminals.compactMap(\.sessionID) } })
            .union(savedInPlace.conversations(in: inventory))
        let joins = Set(inventory.windows.flatMap { $0.tabs.flatMap { $0.terminals.compactMap(\.remote?.command) } })
            .union(savedInPlace.joins(in: inventory))
        func fresh() -> RestoreRecord {
            let plan = folderExists.map { RestorePlan.make(previous, openConversations: open, openJoins: joins, folderExists: $0) }
                ?? RestorePlan.make(previous, openConversations: open, openJoins: joins)
            return RestoreRecord(snapshot: previous.capturedAt, plan: plan, now: now)
        }
        var offer: RestoreOffer
        switch record {
        case .found(let saved):
            guard !saved.plan.windows.isEmpty else { return nil }
            // A restore cleared with Dismiss: the autosave is done with; a set stays
            // listed, with nothing to restore until a later Ghostty starts it afresh.
            if saved.dismissed {
                guard source.isSaved else { return nil }
                offer = RestoreOffer(snapshot: previous, record: saved)
                offer.nothingToRestore = true
                break
            }
            offer = RestoreOffer(snapshot: previous, record: saved)
            // Done, unless a tab of it has closed since: then it can come back. A set
            // you saved stays listed all the same, with nothing to restore.
            if saved.finished, !saved.items.indices.contains(where: { saved.reopenable($0, open: open, joins: joins) }) {
                guard source.isSaved else { return nil }
                offer.nothingToRestore = true
            }
        case .unreadable:
            var unknown = fresh()
            unknown.unreadable = true
            offer = RestoreOffer(snapshot: previous, record: unknown)
        case .missing:
            let made = fresh()
            let sends = made.items.filter { $0.state == .pending }.map(made.tab)
            let something = sends.contains(where: { $0.command != nil }) || (previous.conversations.isEmpty && !previous.windows.contains { $0.tabs.contains { $0.rejoin != nil } }
                    && !sends.isEmpty)
            // Nothing it would bring back: the autosave isn't offered; a set is still listed.
            guard something || source.isSaved else { return nil }
            offer = RestoreOffer(snapshot: previous, record: made)
            offer.nothingToRestore = !something
        }
        offer.source = source
        offer.name = name
        offer.ghosttyClosed = !inventory.running
        offer.openConversations = open
        offer.openJoins = joins
        return offer
    }
}

// Owns both offers and runs one at a time off the main thread. It never publishes to the
// view itself: the menu applies `offers` and `notes` only while it is open.
@MainActor
final class RestoreController {
    private let workspace: WorkspaceSnapshotStore
    private let records: RestoreRecords
    private let savedStore: SavedWorkspaceStore
    private let savedRecords: RestoreRecords
    private let ghostty: GhosttyCreating
    private let launchDate: () -> TimeInterval?
    private weak var reservations: ConversationReserving?
    private let verifyFor: TimeInterval
    private var current: [RestoreSource: RestoreOffer] = [:]
    // The sets' sources, newest set first, then the autosave.
    private var order: [RestoreSource] = [.autosaved]
    // The autosave's offer (kept by this name for the existing callers).
    var offer: RestoreOffer? { current[.autosaved] }
    var savedOffer: RestoreOffer? { current[.saved] }
    // Shown in this order: the user's sets, newest first, then the autosave.
    var offers: [RestoreOffer] {
        order.compactMap { source in
            guard var offer = current[source] else { return nil }
            offer.launching = resumeAfterLaunch?.source == source
            offer.launchFailed = launchFailed == source && !offer.launching
            return offer
        }
    }
    var running: Bool { current.values.contains { $0.running } }
    // The Claude sessions in the saved tabs offered, for their recaps.
    var savedSessionIDs: [String] {
        offers.flatMap { $0.snapshot.conversations.filter { $0.provider == .claude }.map(\.id) }
    }
    // What each record holds reserved, and the reservations this controller
    // holds. Only these are ever released, never another operation's.
    private var holding: [RestoreSource: RestoreRecord] = [:]
    private var owned: Set<String> = []
    // Notes for restored tabs' rows, by terminal ID; kept for an hour.
    private(set) var notes: [String: String] = [:]
    var onChange: (() -> Void)?
    static let notesLast: TimeInterval = 3600

    init(workspace: WorkspaceSnapshotStore, records: RestoreRecords? = nil,
         saved: SavedWorkspaceStore? = nil, savedRecords: RestoreRecords? = nil,
         ghostty: GhosttyCreating = GhosttyScripting(), reservations: ConversationReserving? = nil,
         launchDate: @escaping () -> TimeInterval? = { WorkspaceSnapshot.ghosttyLaunchDate() ?? GhosttyRunning.launchStart() },
         verifyFor: TimeInterval = RestoreRunner.verifySeconds) {
        self.workspace = workspace
        self.records = records ?? RestoreRecords(directory: workspace.directory.appendingPathComponent("restores", isDirectory: true))
        self.savedStore = saved ?? SavedWorkspaceStore(directory: workspace.directory)
        self.savedRecords = savedRecords ?? RestoreRecords(directory: workspace.directory.appendingPathComponent("restores/saved", isDirectory: true))
        self.ghostty = ghostty; self.launchDate = launchDate
        self.reservations = reservations; self.verifyFor = verifyFor
    }

    // Each set's restores are its own: the first set's where they always were
    // (restores/saved), every other set's in restores/sets/<id>.
    private var setRecords: [String: RestoreRecords] = [:]
    private func records(forSet id: String) -> RestoreRecords {
        if id == SavedWorkspaceStore.firstSetID { return savedRecords }
        if let known = setRecords[id] { return known }
        let made = RestoreRecords(directory: savedRecords.directory.deletingLastPathComponent()
            .appendingPathComponent("sets", isDirectory: true).appendingPathComponent(id, isDirectory: true))
        setRecords[id] = made
        return made
    }
    private func store(_ source: RestoreSource) -> RestoreRecords { source.isSaved ? records(forSet: source.id) : records }

    // A conversation Restore couldn't confirm that has since shown up in its
    // tab is restored after all.
    private func confirmSeen(_ loaded: RestoreRecords.Loaded, in records: RestoreRecords, _ inventory: Inventory?) -> RestoreRecords.Loaded {
        guard case .found(var saved) = loaded, let inventory else { return loaded }
        let live = Dictionary(inventory.windows.flatMap { $0.tabs.flatMap(\.terminals) }.compactMap { t in t.sessionID.map { (t.id, $0) } },
                              uniquingKeysWith: { first, _ in first })
        var changed = false
        for index in saved.items.indices where [.check, .opened].contains(saved.items[index].state) {
            if let terminal = saved.items[index].terminalID, live[terminal] == saved.items[index].conversationID {
                saved.items[index].state = .created; saved.items[index].note = nil; changed = true
            }
        }
        if changed, (try? records.save(saved)) != nil { return .found(saved) }
        return loaded
    }

    // One row, always the newest workspace that really ended. A run filed with how it
    // ended (its last window closed, or its Ghostty quit) counts, even from the Ghostty
    // still running. One without counts only if it was another Ghostty's, or ended
    // before this one started. Otherwise the live autosave is the row. Ghostty closed:
    // the newest. A run with nothing to bring back (plain shells only) never replaces
    // one with sessions that hasn't been reopened yet. Once the newest run with sessions
    // has been reopened or dismissed, the newest wins again. The store never prunes that
    // run. The same Ghostty launch, when both are known.
    static func sameLaunch(_ a: TimeInterval?, _ b: TimeInterval?) -> Bool {
        guard let a, let b else { return false }
        return abs(a - b) <= 2
    }

    static func offeredRun(_ runs: [WorkspaceSnapshot], runningSince launch: TimeInterval?,
                           reopened: (WorkspaceSnapshot) -> Bool = { _ in false }) -> WorkspaceSnapshot? {
        let ended = runs.filter { run in
            guard let launch else { return true }
            if run.endReason != nil { return true }
            if let started = run.ghosttyLaunchedAt { return abs(started - launch) > 2 }
            return (run.endedAt ?? run.capturedAt) <= launch + 2
        }
        guard let newest = ended.first else { return nil }
        if let sessions = ended.first(where: \.hasSomethingToReopen), !reopened(sessions) { return sessions }
        return newest
    }

    func refresh(_ inventory: Inventory?) {
        guard !running else { return }
        let now = Date().timeIntervalSince1970
        let launch = launchDate()

        // The autosave: the last Ghostty run that ended, and only one that ended before
        // the running Ghostty started.
        let previous = Self.offeredRun(workspace.previousRuns(), runningSince: launch) { [records] run in
            if case .found(let record) = records.load(run.capturedAt) { return record.finished || record.dismissed }
            return false
        }
        let autoLoaded = confirmSeen(previous.map { records.load($0.capturedAt) } ?? .missing, in: records, inventory)

        // The sets. A restore of one that finished or was dismissed in an earlier
        // Ghostty run is kept aside, so it can be restored again.
        var sets: [(source: RestoreSource, saved: SavedWorkspace, loaded: RestoreRecords.Loaded)] = []
        for saved in savedStore.sets {
            // By the snapshot's own time, the key its restore is filed under;
            // `savedAt` is a moment later and can round to another second.
            let setRecords = records(forSet: saved.setID)
            var loaded = setRecords.load(saved.snapshot.capturedAt)
            // So is one partly restored, one tab at a time, with nothing left unconfirmed:
            // the tabs it opened went with that Ghostty.
            if case .found(let done) = loaded, done.dismissed || !done.outstanding,
               let launch, done.startedAt < launch - 1,
               (try? setRecords.setAside(saved.snapshot.capturedAt, now: now, label: "done")) != nil {
                loaded = .missing
            }
            sets.append((.set(saved.setID), saved, confirmSeen(loaded, in: setRecords, inventory)))
        }

        var merged: [String: String] = [:]
        for loaded in [autoLoaded] + sets.map(\.loaded) {
            if case .found(let record) = loaded, !record.dismissed,
               now - (record.finishedAt ?? record.startedAt) < Self.notesLast || !record.finished {
                merged.merge(record.notes) { first, _ in first }
            }
        }
        notes = merged

        let savedInPlace = reservations?.savedInPlace ?? SavedInPlace()
        var next: [RestoreSource: RestoreOffer] = [:]
        next[.autosaved] = RestoreOffer.candidate(previous: previous, record: autoLoaded, inventory: inventory, savedInPlace: savedInPlace, now: now)
        // A set is kept until saved over or deleted, and the autosave never overwrites it.
        // An unreadable record counts as unresolved, never as absent history.
        // Every set is listed, always, on its own card: if a set could be hidden behind
        // the open tabs' card, one set of the same tabs could vanish behind another.
        for set in sets {
            guard var offer = RestoreOffer.candidate(previous: set.saved.snapshot, record: set.loaded, inventory: inventory,
                                                     source: set.source, name: set.saved.displayName, savedInPlace: savedInPlace, now: now)
            else { continue }
            offer.finishedAt = set.saved.finishedAt
            // Hidden only while its own tabs are all still open as saved, in the same
            // Ghostty run: that run's own row stands for it then. Any other set, or this
            // one once its tabs have changed, is offered.
            next[set.source] = offer
        }
        // The autosave of the same tabs as a set isn't offered beside it: one row.
        if let auto = next[.autosaved], !auto.needsRecovery,
           sets.contains(where: { next[$0.source].map { auto.snapshot.sameTabs(as: $0.snapshot) } ?? false }) {
            next[.autosaved] = nil
        }
        // Nor once that set has been reopened or dismissed: the autosave made as
        // Ghostty quit holds the same tabs, and would offer them all again.
        if let auto = next[.autosaved], !auto.needsRecovery, sets.contains(where: { set in
            if case .found(let done) = set.loaded, done.finished || done.dismissed { return auto.snapshot.sameTabs(as: set.saved.snapshot) }
            return false
        }) {
            next[.autosaved] = nil
        }
        order = sets.map(\.source) + [.autosaved]
        // A message about the last attempt stays until the next one.
        for source in order where next[source]?.record.snapshot == current[source]?.record.snapshot {
            next[source]?.error = current[source]?.error
        }
        current = next
        // After a restart too: whatever may already have been sent stays reserved.
        holding = [:]
        if case .found(let record) = autoLoaded { holding[.autosaved] = record } else { holding[.autosaved] = next[.autosaved]?.record }
        for set in sets {
            if case .found(let record) = set.loaded { holding[set.source] = record } else { holding[set.source] = next[set.source]?.record }
        }
        own(allHeld)
        onChange?()
    }

    // What must stay reserved for a record that isn't running: conversations
    // sent but unconfirmed (requested, uncertain, opened); all of them if the
    // record can't be read; none once dismissed or finished.
    nonisolated static func held(_ record: RestoreRecord?) -> Set<String> {
        guard let record, !record.dismissed else { return [] }
        if record.unreadable == true { return Set(record.plan.windows.flatMap(\.tabs).compactMap { $0.conversation?.id }) }
        return record.conversations(in: [.requested, .uncertain, .opened])
    }

    private var allHeld: Set<String> { holding.values.reduce(into: Set()) { $0.formUnion(Self.held($1)) } }

    // Makes the owned reservations exactly what's needed: reserves what's
    // missing (unless another operation has it) and releases the rest.
    @discardableResult
    private func own(_ needed: Set<String>, keeping extra: Set<String> = []) -> Set<String> {
        let wanted = needed.union(extra)
        let conflicts = reservations?.reserve(wanted.subtracting(owned)) ?? []
        owned.formUnion(wanted.subtracting(owned).subtracting(conflicts))
        let surplus = owned.subtracting(wanted)
        reservations?.release(surplus)
        owned.subtract(surplus)
        return conflicts
    }

    private func hold(_ source: RestoreSource, _ record: RestoreRecord?) {
        holding[source] = record
        own(allHeld)
    }

    // `item`: one saved tab's own Restore, that item of the same record, so Restore All
    // and it never open one tab twice. A tab restored before and closed since can be
    // asked again; what's open is read before anything is sent, as always.
    func restore(_ source: RestoreSource = .autosaved, item: Int? = nil) {
        // One restore at a time: the second would open its tabs among the first's.
        guard !running, var offer = current[source], !offer.stopped, !offer.ghosttyClosed,
              item != nil || !offer.nothingToRestore else { return }
        let records = store(source)
        // Always run from what's on disk, never from the menu's copy: a create
        // saved as requested must not be sent again.
        switch records.load(offer.record.snapshot) {
        case .found(let durable): offer.record = durable
        case .unreadable: offer.record.unreadable = true
        case .missing: break
        }
        // What has closed since comes back: that one tab, or for Restore All every one.
        if let item {
            guard offer.record.items.indices.contains(item), !offer.record.stopped, !offer.record.dismissed else { return }
            if offer.record.items[item].state != .pending {
                guard offer.record.reopenable(item, open: offer.openConversations, joins: offer.openJoins) else { return }
                offer.record.reopen(item)
            }
        } else if !offer.record.stopped {
            for index in offer.record.items.indices where offer.record.reopenable(index, open: offer.openConversations, joins: offer.openJoins) {
                offer.record.reopen(index)
            }
        }
        guard !offer.stopped, !offer.record.finished else {
            hold(source, offer.record)
            current[source] = offer
            if offer.record.finished { ended(source, offer.record) }
            onChange?()
            return
        }
        // Reserve every conversation this run may open before anything is sent, so a
        // saved row's Resume can't open one at the same time. The other restore's
        // unconfirmed sends block this one too: this controller already owns those
        // reservations, so reserve() alone wouldn't report them.
        let othersHeld = holding.keys.filter { $0 != source }
            .reduce(into: Set<String>()) { $0.formUnion(Self.held(holding[$1])) }
        holding[source] = offer.record
        let wanted = item.map { Set([offer.record.items[$0].conversationID].compactMap { $0 }) }
            ?? offer.record.conversations(in: [.pending, .opened])
        let busy = own(allHeld, keeping: wanted).intersection(wanted)
        for index in offer.record.items.indices where offer.record.items[index].state == .pending && (item == nil || item == index) {
            if let id = offer.record.items[index].conversationID, othersHeld.contains(id) {
                offer.record.items[index].state = .skipped
                offer.record.items[index].note = "An earlier Restore All may already have opened this session. Check Ghostty."
            }
        }
        for index in offer.record.items.indices where offer.record.items[index].state == .pending && (item == nil || item == index) {
            if let id = offer.record.items[index].conversationID, busy.contains(id) {
                offer.record.items[index].state = .skipped
                offer.record.items[index].note = "A save or restore was already under way."
            }
        }
        offer.running = true
        offer.restoringItem = item
        offer.error = nil
        current[source] = offer
        onChange?()
        let ghostty = ghostty, verifyFor = verifyFor
        let initial = offer.record
        // Asked afresh before each tab: one can be saved while a restore runs.
        let reservations = reservations
        let savedInPlace = { DispatchQueue.main.sync { MainActor.assumeIsolated { reservations?.savedInPlace ?? SavedInPlace() } } }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try RestoreRunner.run(record: initial, ghostty: ghostty, save: records.save, progress: { record in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.current[source]?.record.snapshot == record.snapshot else { return }
                        self.current[source]?.record = record
                        self.notes.merge(record.notes) { _, new in new }
                        self.onChange?()
                    }
                }, verifyFor: verifyFor, savedInPlace: savedInPlace, only: item)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.current[source]?.running = false
                self.current[source]?.restoringItem = nil
                var record = self.current[source]?.record
                switch result {
                case .success(let finished): record = finished
                case .failure(let error):
                    // What's on disk is the truth: an item saved as requested may
                    // have been sent even if saving what came next failed.
                    switch records.load(initial.snapshot) {
                    case .found(let durable): record = durable
                    case .unreadable: record?.unreadable = true
                    case .missing: break
                    }
                    self.current[source]?.error = (error as? RestoreError)?.errorDescription
                        ?? "Restore All couldn’t save its progress, so it stopped. " + error.localizedDescription
                    AppLog.write("restore \(source.id): stopped: \(error)")
                }
                if let record {
                    self.current[source]?.record = record
                    self.notes.merge(record.notes) { _, new in new }
                    // Anything that may have been sent stays reserved until it's
                    // confirmed, continued or dismissed; the rest is released.
                    self.hold(source, record)
                    if record.finished { self.ended(source, record) }
                }
                self.onChange?()
            }
        }
    }

    // After a stop: leave the unconfirmed tabs as they are and open the rest.
    func continueAfterStop(_ source: RestoreSource = .autosaved) {
        guard let offer = current[source], offer.canContinue, !running else { return }
        let accepted = RestoreRunner.acceptUncertain(offer.record)
        guard (try? store(source).save(accepted)) != nil else { return }
        current[source]?.record = accepted
        hold(source, accepted)
        if accepted.finished { ended(source, accepted); onChange?() } else { restore(source) }
    }

    func openGhostty() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: GhosttyReader.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // Resume All with Ghostty closed is one click: open Ghostty, then, once a read sees
    // it running, the same restore as the enabled button. Within a minute only, once
    // only; any other restore or a refusal just clears it.
    static let launchWait: TimeInterval = 60
    private(set) var resumeAfterLaunch: (source: RestoreSource, until: TimeInterval)?
    // The last one-click launch that timed out, shown on its row until the next click.
    private(set) var launchFailed: RestoreSource?
    // Tests stand in for opening the real app.
    var launch: (() -> Void)?

    func openGhosttyAndResume(_ source: RestoreSource, now: TimeInterval = Date().timeIntervalSince1970) {
        guard !running, resumeAfterLaunch == nil, let offer = current[source], offer.ghosttyClosed, !offer.stopped else { return }
        resumeAfterLaunch = (source, now + Self.launchWait)
        launchFailed = nil
        onChange?()
        if let launch { launch() } else { openGhostty() }
    }

    // Every inventory read, menu open or not.
    func ghosttyRead(_ inventory: Inventory?, now: TimeInterval = Date().timeIntervalSince1970) {
        guard let pending = resumeAfterLaunch else { return }
        guard now <= pending.until else {
            resumeAfterLaunch = nil
            launchFailed = pending.source
            onChange?()
            return
        }
        guard inventory?.running == true else { return }
        resumeAfterLaunch = nil
        refresh(inventory)
        restore(pending.source)
    }

    func dismiss(_ source: RestoreSource = .autosaved) {
        guard var record = current[source]?.record, current[source]?.running != true else { return }
        let records = store(source)
        let now = Date().timeIntervalSince1970
        if record.unreadable == true {
            // Keep the unreadable file; the dismissal goes beside it.
            guard (try? records.setAside(record.snapshot, now: now)) != nil else { return }
            record.unreadable = nil
        }
        record.dismissed = true
        guard (try? records.save(record)) != nil else { return }
        hold(source, nil)
        ended(source, record)
        notes = [:]
        onChange?()
    }

    // A restore of a card has ended (finished, continued to the end, or dismissed): the
    // autosave's card goes; a set's stays, with its record as it now stands and nothing
    // for Restore All to do until a refresh sees a tab of it closed.
    private func ended(_ source: RestoreSource, _ record: RestoreRecord) {
        guard source.isSaved, var offer = current[source] else { current[source] = nil; return }
        offer.record = record
        offer.running = false
        offer.restoringItem = nil
        offer.nothingToRestore = true
        current[source] = offer
    }

    // Why the saved workspace can't be replaced or deleted now: its restore is running,
    // or holds sends it couldn't confirm (requested, uncertain, opened, or an unreadable
    // record). Replacing it would drop that record from view and its reservations with
    // it.
    func unresolved(_ source: RestoreSource) -> String? {
        guard let offer = current[source] else {
            return Self.held(holding[source]).isEmpty ? nil
                : "Restore All stopped partway"
        }
        if offer.running { return "Restore All is still running" }
        if offer.stopped || !Self.held(holding[source]).isEmpty {
            return "Restore All stopped partway"
        }
        return nil
    }
    var savedRestoreUnresolved: String? { unresolved(.saved) }

    // Removes a set (kept in saved-history). Not while its restore runs or has
    // stopped with tabs unconfirmed: Continue or Dismiss first.
    @discardableResult
    func delete(_ source: RestoreSource) -> Bool {
        guard source.isSaved, unresolved(source) == nil else { return false }
        guard (try? savedStore.delete(id: source.id, now: Date().timeIntervalSince1970)) != nil else { return false }
        hold(source, nil)
        current[source] = nil
        order.removeAll { $0 == source }
        onChange?()
        return true
    }
    @discardableResult
    func deleteSaved() -> Bool { delete(.saved) }

    // Renames a set from its card. Nil when done (or nothing changed); otherwise why not,
    // in words for the card. Not while its restore runs or has stopped partway.
    func rename(_ source: RestoreSource, to name: String) -> String? {
        guard source.isSaved else { return nil }
        if let why = unresolved(source) { return why }
        let result: SavedWorkspaceStore.Renamed
        do { result = try savedStore.rename(id: source.id, to: name, now: Date().timeIntervalSince1970) }
        catch { return "Couldn't rename this set" }
        switch result {
        case .taken: return "Name already used"
        case .missing: return "This set is no longer saved"
        case .unchanged: return nil
        case .renamed:
            if case .found(let saved) = savedStore.load(id: source.id) { current[source]?.name = saved.displayName }
            onChange?()
            return nil
        }
    }
}

// Whether Ghostty is running, asked two ways. The app list alone, read off the main
// thread during a restore, can say "not running" while Ghostty is up; so it counts as
// not running only when the process table agrees.
enum GhosttyRunning {
    static func check(listed: () -> Bool = {
                          !NSRunningApplication.runningApplications(withBundleIdentifier: GhosttyReader.bundleID).isEmpty },
                      process: () -> Bool = processRunning) -> Bool {
        listed() || process()
    }

    static func processRunning() -> Bool { launch() != nil }

    // When the running Ghostty started, from the process table.
    static func launchStart() -> TimeInterval? {
        launch().flatMap { $0.split(separator: "@").dropFirst().first }.flatMap { TimeInterval($0) }
    }

    // Whether the Ghostty run that started at `launchedAt` has ended: no Ghostty process
    // started then is running. A read that only says "not running" isn't enough.
    static func runEnded(launchedAt: TimeInterval?, runningStart: TimeInterval? = launchStart()) -> Bool {
        // Not knowing which Ghostty ran it, a "not running" read ends nothing.
        guard let launchedAt else { return false }
        guard let runningStart else { return true }
        return abs(runningStart - launchedAt) > 2
    }

    // The running Ghostty's process and start time ("pid@seconds.micro"),
    // from the process table; nil when none is running.
    static func launch() -> String? {
        let executable = NSWorkspace.shared.urlForApplication(withBundleIdentifier: GhosttyReader.bundleID)
            .flatMap { Bundle(url: $0)?.executableURL?.resolvingSymlinksInPath().path }
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(count) * 2)
        let found = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var buffer = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(max(0, found)) where pid > 0 {
            guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            let path = String(cString: buffer)
            let matches = executable.map { path == $0 } ?? path.hasSuffix("/Ghostty.app/Contents/MacOS/ghostty")
            guard matches else { continue }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return "\(pid)" }
            return "\(pid)@\(info.pbi_start_tvsec).\(info.pbi_start_tvusec)"
        }
        return nil
    }
}
