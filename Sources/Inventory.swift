import AppKit
import Foundation

struct Terminal: Identifiable, Codable {
    let id: String
    let cwd: String
    var pid: Int32? = nil
    var tty: String? = nil
    var provider: AgentProvider? = nil
    var sessionID: String? = nil
    var processStart: String? = nil
    var processCommand: String? = nil
    // The conversation's own folder and the provider binary that runs it,
    // when the provider reports them (Claude does); used by the snapshot.
    var sessionCwd: String? = nil
    var executable: String? = nil
    // The Claude Code version this tab is actually running (from its process's
    // binary), when that can be read; compared with the installed one.
    var agentVersion: String? = nil
    // A tab joined to a session on another machine, and how to rejoin it.
    var remote: RemoteJoin? = nil
    // What its host says runs in that session (only Claude, and only when
    // the host's answer is unambiguous). Never makes the tab pausable here.
    var remoteAgent: AgentProvider? = nil
    // Pause All disconnected this joined tab; its shell waits for Resume.
    var detached: Bool? = nil
    // That joined tab's title before it was disconnected ("✳ mobile on devbox"). Its row's
    // name is what Ghostty shows now ("~"); this goes on the second line and into the
    // save.
    var detachedName: String? = nil
    // What the agent is doing (Claude only: idle, busy, waiting), from
    // `claude agents --json` here or, for a joined tab, on its host.
    var agentActivity: AgentActivity? = nil

    var displayedFolder: String {
        let home = URL(fileURLWithPath: NSHomeDirectory()).path
        if cwd == home { return "~" }
        if cwd.hasPrefix(home + "/") { return "~" + cwd.dropFirst(home.count) }
        return cwd.isEmpty ? "Folder unavailable" : cwd
    }
}

struct GhosttyTab: Identifiable, Codable {
    let id: String
    let name: String
    let terminals: [Terminal]
    var focusedTerminalID: String? = nil
    // A title set by hand in Ghostty (empty when the program sets the title).
    var nameOverride: String? = nil
    var displayName: String { name.isEmpty ? "Untitled tab" : name }
    var provider: AgentProvider? {
        if let focusedTerminalID { return terminals.first { $0.id == focusedTerminalID }?.provider }
        return terminals.count == 1 ? terminals.first?.provider : nil
    }
}

struct GhosttyWindow: Identifiable, Codable {
    let id: String
    let tabs: [GhosttyTab]
    var selectedTabID: String? = nil
}

struct Inventory: Codable {
    let running: Bool
    let windows: [GhosttyWindow]
    var capturedAt: TimeInterval? = nil
    // False when a tab runs Claude but its conversation couldn't be identified
    // (Claude's list failed or hasn't caught up). Restore won't open a
    // conversation on an incomplete read.
    var claudeIdentityComplete: Bool? = nil
    // Terminals whose front job couldn't be read, so whether each holds a
    // joined session isn't known.
    var unresolvedTerminals: [String]? = nil
    // The Claude Code version a new or restarted conversation would run.
    var installedClaudeVersion: String? = nil
    var tabCount: Int { windows.reduce(0) { $0 + $1.tabs.count } }

    // Claude tabs still on an older version than the installed one: Claude Code updates
    // itself, but an open conversation keeps its old version until it restarts. Zero
    // when either is unknown.
    var claudeTabsOnOlderVersion: Int {
        guard let installed = installedClaudeVersion else { return 0 }
        var count = 0
        for window in windows {
            for tab in window.tabs {
                for terminal in tab.terminals where terminal.provider == .claude {
                    if let version = terminal.agentVersion, ClaudeVersions.isOlder(version, than: installed) { count += 1 }
                }
            }
        }
        return count
    }
}

enum InventoryError: LocalizedError {
    case permission
    case timeout
    case malformed
    case sessionGone
    case unsupportedIdentifier
    case automation(String)

    var errorDescription: String? {
        switch self {
        case .permission:
            return "Allow Intermission to access Ghostty in System Settings → Privacy & Security → Automation, then open this menu again."
        case .timeout:
            return "Ghostty took too long to respond. Open this menu again to retry."
        case .malformed:
            return "Ghostty’s list of tabs couldn’t be understood. Open this menu again to retry."
        case .sessionGone:
            return "That tab is no longer open."
        case .unsupportedIdentifier:
            return "Intermission can’t open that tab."
        case .automation(let message):
            return "Couldn’t read Ghostty’s tabs. " + message
        }
    }
}

enum GhosttyReader {
    static let bundleID = "com.mitchellh.ghostty"

    // Read-only Apple Events. No focus, text input, terminal creation or closing. Lists
    // preserve arbitrary Unicode, quotes, tabs and newlines in names/paths. Each
    // property is fetched for every tab at once (seven Apple events, not several per
    // terminal): 0.23 s instead of 0.95 s with six tabs, which was most of the delay
    // before the menu filled. A tab opening or closing between events leaves the lists
    // out of step; that fails as "Can’t get item" / "Invalid index" and is retried like
    // any mid-read change.
    static let source = """
    with timeout of 8 seconds
        tell application id "com.mitchellh.ghostty"
            set wIDs to id of every window
            set tIDs to id of every tab of every window
            set tNames to name of every tab of every window
            set pIDs to id of every terminal of every tab of every window
            set pCwds to working directory of every terminal of every tab of every window
            set pPids to missing value
            set pTtys to missing value
            try
                set pPids to «class Gpid» of every terminal of every tab of every window
                set pTtys to «class Gtty» of every terminal of every tab of every window
            end try
            set focused to missing value
            try
                set focused to id of «class GTfT» of every tab of every window
            end try
            set overrides to missing value
            try
                set overrides to «class GTno» of every tab of every window
            end try
            set selectedIDs to missing value
            try
                set selectedIDs to id of «class GWsT» of every window
            end try
        end tell
    end timeout
    set inventoryRows to {}
    repeat with w from 1 to count of wIDs
        set tabRows to {}
        repeat with t from 1 to count of item w of tIDs
            set terminalRows to {}
            set ids to item t of item w of pIDs
            repeat with k from 1 to count of ids
                set processID to 0
                set devicePath to ""
                try
                    set processID to (item k of item t of item w of pPids) as integer
                    set devicePath to (item k of item t of item w of pTtys) as text
                end try
                set end of terminalRows to {(item k of ids) as text, (item k of item t of item w of pCwds) as text, processID, devicePath}
            end repeat
            set focusedID to ""
            try
                set focusedID to (item t of item w of focused) as text
            end try
            set overrideName to ""
            try
                set overrideName to (item t of item w of overrides) as text
            end try
            set end of tabRows to {(item t of item w of tIDs) as text, (item t of item w of tNames) as text, terminalRows, focusedID, overrideName}
        end repeat
        set selectedID to ""
        try
            set selectedID to (item w of selectedIDs) as text
        end try
        set end of inventoryRows to {(item w of wIDs) as text, tabRows, selectedID}
    end repeat
    return inventoryRows
    """

    // The app keeps one of these running (`--reader`) and asks it for the tabs every
    // few seconds: "read ID" in, "ID +JSON" or "ID -message" out, one line each. A
    // new process for every read counted as a new app opening with macOS each time,
    // about 17,000 a day. Ends when the app closes its end of the pipe.
    static func serve() -> Never {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        while let request = readLine() {
            autoreleasepool {
                let parts = request.split(separator: " ", maxSplits: 1)
                guard parts.count == 2, parts[0] == "read", let id = Int(parts[1]) else { return }
                let answer: String
                do { answer = "+" + String(decoding: try encoder.encode(read()), as: UTF8.self) }
                catch { answer = "-" + error.localizedDescription.replacingOccurrences(of: "\n", with: " ") }
                FileHandle.standardOutput.write(Data("\(id) \(answer)\n".utf8))
            }
        }
        exit(0)
    }

    static func read() throws -> Inventory {
        let capturedAt = Date().timeIntervalSince1970
        // Avoid launching or locating Ghostty when it is already absent.
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
            return Inventory(running: false, windows: [])
        }
        guard let script = NSAppleScript(source: source) else { throw InventoryError.malformed }
        var error: NSDictionary?
        var result = script.executeAndReturnError(&error)
        // A tab opening or closing while the script walks the list makes Ghostty
        // answer "Invalid index" or "Can’t get"; the list is fine a moment later.
        for _ in 0..<3 {
            guard let failed = error, isTransient((failed[NSAppleScript.errorNumber] as? NSNumber)?.intValue) else { break }
            Thread.sleep(forTimeInterval: 0.15)
            error = nil
            result = script.executeAndReturnError(&error)
        }
        if let error {
            switch (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue {
            case -1743: throw InventoryError.permission
            case -1712: throw InventoryError.timeout
            case -600, -609: return Inventory(running: false, windows: [])
            case -1708: throw InventoryError.malformed
            default:
                throw InventoryError.automation(error[NSAppleScript.errorMessage] as? String ?? "Open this menu again to retry.")
            }
        }
        let inventory = try parse(result)
        let processes = AgentProcess.read(pids: inventory.windows.flatMap { $0.tabs.flatMap { $0.terminals.compactMap { $0.pid } } })
        let hasClaude = inventory.windows.flatMap { $0.tabs.flatMap { $0.terminals } }.contains {
            processes[$0.pid ?? 0]?.provider(matchingTTY: $0.tty) == .claude
        }
        let claudeList = hasClaude ? ClaudeSessions.read() : [:]
        let sessions = claudeList ?? [:]
        let installedClaude = hasClaude ? ClaudeVersions.installed() : nil
        var wrappers: [Int32: String] = [:]
        for terminal in inventory.windows.flatMap({ $0.tabs.flatMap(\.terminals) }) {
            if let pid = terminal.pid, let process = processes[pid], process.tty != "??",
               terminal.tty == "/dev/" + process.tty, process.provider(matchingTTY: terminal.tty) == nil {
                wrappers[pid] = process.tty
            }
        }
        let wrapped = AgentProcess.readWrapped(wrappers)
        // A login shell ("-zsh") at its prompt joins nothing; anything else
        // in front without an agent may be a remote session.
        let candidates = wrappers.filter { pid, _ in
            wrapped[pid] == nil && !(processes[pid]?.command.hasPrefix("-") ?? true)
        }
        let (remotes, unresolvedJobs) = RemoteJoin.read(candidates, rejoinCommands: AppSettings.rejoinCommands())
        let identified = Inventory(running: inventory.running, windows: inventory.windows.map { window in
            GhosttyWindow(id: window.id, tabs: window.tabs.map { tab in
                GhosttyTab(id: tab.id, name: tab.name, terminals: tab.terminals.map { terminal in
                    var identified = terminal
                    identified.provider = processes[terminal.pid ?? 0]?.provider(matchingTTY: terminal.tty)
                        ?? wrapped[terminal.pid ?? 0]
                    if let process = processes[terminal.pid ?? 0], process.tty != "??", terminal.tty == "/dev/" + process.tty {
                        identified.processStart = process.start
                        identified.processCommand = process.command
                    }
                    if identified.provider == nil { identified.remote = remotes[terminal.pid ?? 0] }
                    // What the far side runs is asked by the app, not this
                    // one-read helper (RemoteAgentCache.decorate).
                    if identified.provider == .claude, let session = sessions[terminal.pid ?? 0] {
                        identified.sessionID = session.id
                        identified.sessionCwd = session.cwd
                        identified.executable = session.executable
                        identified.agentActivity = session.activity
                    }
                    if identified.provider == .claude, let installedClaude, let pid = terminal.pid {
                        identified.agentVersion = ClaudeVersions.running(pid: pid, alongside: installedClaude)
                    }
                    return identified
                }, focusedTerminalID: tab.focusedTerminalID, nameOverride: tab.nameOverride)
            }, selectedTabID: window.selectedTabID)
        }, capturedAt: capturedAt)
        var complete = identified
        complete.installedClaudeVersion = installedClaude?.version
        complete.unresolvedTerminals = Self.unresolved(identified.windows.flatMap { $0.tabs.flatMap(\.terminals) }, processes: processes, jobs: unresolvedJobs)
        complete.claudeIdentityComplete = claudeList != nil && !identified.windows.contains { window in
            window.tabs.contains { $0.terminals.contains { $0.provider == .claude && $0.sessionID == nil } }
        }
        return complete
    }

    // A tab with no front process is unknown too: that is also how a failed read of it
    // arrives. One that isn't in the process list, or is on another terminal, changed
    // while this was read.
    static func unresolved(_ terminals: [Terminal], processes: [Int32: AgentProcess], jobs: Set<Int32>) -> [String] {
        terminals.filter { terminal in
            guard terminal.provider == nil, terminal.remote == nil else { return false }
            guard let pid = terminal.pid, let process = processes[pid], process.tty != "??", terminal.tty == "/dev/" + process.tty else { return true }
            return jobs.contains(pid)
        }.map(\.id)
    }

    // -1719 Invalid index, -1728 Can't get: the tab list changed mid-read.
    static func isTransient(_ errorNumber: Int?) -> Bool { errorNumber == -1719 || errorNumber == -1728 }

    static func select(windowID: String, tabID: String, terminalID: String? = nil) throws {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
            throw InventoryError.sessionGone
        }
        // IDs, never titles or folders, identify the destination. Only literal-safe
        // identifier characters from Ghostty's dictionary are accepted here.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard ([windowID, tabID] + (terminalID.map { [$0] } ?? [])).allSatisfy({ !$0.isEmpty && $0.count < 128 &&
            $0.unicodeScalars.allSatisfy { allowed.contains($0) } }) else {
            throw InventoryError.unsupportedIdentifier
        }
        let source = """
        with timeout of 8 seconds
            tell application id "com.mitchellh.ghostty"
                set targetWindow to first window whose id is "\(windowID)"
                set targetTab to first tab of targetWindow whose id is "\(tabID)"
                select tab targetTab
                \(terminalID.map { "focus (first terminal of targetTab whose id is \"" + $0 + "\")" } ?? "")
                activate window targetWindow
                if id of selected tab of targetWindow is not "\(tabID)" then
                    error "Ghostty couldn’t select that tab. Try again."
                end if
            end tell
        end timeout
        """
        guard let script = NSAppleScript(source: source) else { throw InventoryError.malformed }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        if let error {
            switch (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue {
            case -1743: throw InventoryError.permission
            case -1712: throw InventoryError.timeout
            case -600, -609, -1728: throw InventoryError.sessionGone
            default: throw InventoryError.automation(error[NSAppleScript.errorMessage] as? String ?? "Try again.")
            }
        }
    }

    static func parse(_ root: NSAppleEventDescriptor) throws -> Inventory {
        func list(_ item: NSAppleEventDescriptor?) throws -> [NSAppleEventDescriptor] {
            guard let item, item.descriptorType == typeAEList else { throw InventoryError.malformed }
            return try (0..<item.numberOfItems).map {
                guard let child = item.atIndex($0 + 1) else { throw InventoryError.malformed }
                return child
            }
        }
        func string(_ item: NSAppleEventDescriptor) throws -> String {
            guard let value = item.stringValue else { throw InventoryError.malformed }
            return value
        }
        func optionalString(_ item: NSAppleEventDescriptor) throws -> String? {
            let value = try string(item)
            return value.isEmpty ? nil : value
        }
        let windows = try list(root).map { window -> GhosttyWindow in
            let fields = try list(window)
            guard fields.count == 2 || fields.count == 3 else { throw InventoryError.malformed }
            let tabs = try list(fields[1]).map { tab -> GhosttyTab in
                let fields = try list(tab)
                guard (3...5).contains(fields.count) else { throw InventoryError.malformed }
                let terminals = try list(fields[2]).map { terminal -> Terminal in
                    let fields = try list(terminal)
                    guard fields.count == 2 || fields.count == 4 else { throw InventoryError.malformed }
                    let pid = fields.count == 4 ? fields[2].int32Value : 0
                    return try Terminal(id: string(fields[0]), cwd: string(fields[1]),
                                        pid: pid > 0 ? pid : nil,
                                        tty: fields.count == 4 ? optionalString(fields[3]) : nil)
                }
                return try GhosttyTab(id: string(fields[0]), name: string(fields[1]), terminals: terminals,
                                     focusedTerminalID: fields.count >= 4 ? optionalString(fields[3]) : nil,
                                     nameOverride: fields.count == 5 ? optionalString(fields[4]) : nil)
            }
            return try GhosttyWindow(id: string(fields[0]), tabs: tabs,
                                     selectedTabID: fields.count == 3 ? optionalString(fields[2]) : nil)
        }
        return Inventory(running: true, windows: windows)
    }
}

@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var inventory: Inventory?
    @Published private(set) var error: String?
    @Published private(set) var loading = false
    @Published private(set) var openingTabID: String?
    @Published private(set) var actionError: String?
    private var updates: Timer?
    private var background: Timer?
    private let worker = GhosttyWorker()
    private let reader = GhosttyReaderClient()
    private static let hasReadKey = "HasReadGhostty"

    init() {}
    // Offscreen renders and tests: a store that already holds a read.
    init(preview: Inventory) { inventory = preview }
    // Marks the joined tabs Pause All disconnected (set by the app).
    var decorateDetached: ((Inventory) -> Inventory)?

    // Keep the list fresh while the menu is closed, so opening it shows current sessions
    // at once. Only after a first successful read, so a new install never raises the
    // Automation prompt at login, before anyone has clicked anything.
    func startBackgroundIfTrusted() {
        guard UserDefaults.standard.bool(forKey: Self.hasReadKey) else { return }
        startBackground()
        refresh()
    }

    private func startBackground() {
        guard background == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.updates == nil, self.error == nil else { return }
                self.refresh()
            }
        }
        background = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private var consecutiveFailures = 0

    // Three failed reads in a row (about six seconds) is a real problem worth
    // showing; fewer, with sessions already on screen, is a passing race.
    static func keepsLastInventory(hasInventory: Bool, consecutiveFailures: Int) -> Bool {
        hasInventory && consecutiveFailures < 3
    }

    func startUpdates() {
        stopUpdates()
        error = nil
        consecutiveFailures = 0
        refresh()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.error == nil else { return }
                self.refresh()
            }
        }
        updates = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stopUpdates() {
        updates?.invalidate()
        updates = nil
        // Let the current operation finish: an Automation consent dialog can
        // dismiss the popover too. The worker's deadline still bounds the read.
    }

    func refresh() {
        guard !loading, openingTabID == nil else { return }
        loading = true
        reader.read { result in
            self.loading = false
            switch result.flatMap({ data in Result { try JSONDecoder().decode(Inventory.self, from: data) } }) {
                case .success(let inventory):
                    let decorated = RemoteAgentCache.shared.decorate(inventory)
                    self.inventory = self.decorateDetached?(decorated) ?? decorated
                    self.consecutiveFailures = 0
                    if !UserDefaults.standard.bool(forKey: Self.hasReadKey) {
                        UserDefaults.standard.set(true, forKey: Self.hasReadKey)
                    }
                    self.startBackground()
                case .failure(let error):
                    self.consecutiveFailures += 1
                    // One bad read (a tab closed mid-read) must not blank the list:
                    // keep the last sessions and read again on the next tick.
                    guard !SessionStore.keepsLastInventory(hasInventory: self.inventory != nil,
                                                          consecutiveFailures: self.consecutiveFailures) else { return }
                    self.error = error.localizedDescription
                    self.inventory = nil
                    self.stopUpdates()
            }
        }
    }

    func open(_ tab: GhosttyTab, in window: GhosttyWindow, completion: @escaping () -> Void) {
        guard openingTabID == nil else { return }
        reader.cancel()
        worker.cancel()
        loading = false
        openingTabID = tab.id
        actionError = nil
        worker.run(arguments: ["--select", window.id, tab.id] + (tab.terminals.count == 1 ? [tab.terminals[0].id] : [])) { result in
            self.openingTabID = nil
            switch result {
            case .success: completion()
            case .failure(let error):
                self.actionError = error.localizedDescription
                self.refresh()
            }
        }
    }
}

// The menu's reads go to one long-lived `--reader`, started on the first read and
// replaced only when it stops answering or exits. Each read still has the deadline a
// one-off helper had: a read that stalls (a permission prompt, a frozen Ghostty) ends
// that reader, and the next read starts a fresh one.
@MainActor
final class GhosttyReaderClient {
    private let executableURL: URL?
    private let arguments: [String]
    private let timeout: TimeInterval
    private var process: Process?
    private var input: FileHandle?
    private var nextID = 0
    private var pending: (id: Int, completion: (Result<Data, Error>) -> Void)?
    private var diagnostics = CapturedData()

    init(executableURL: URL? = Bundle.main.executableURL, arguments: [String] = ["--reader"], timeout: TimeInterval = 12) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.timeout = timeout
    }

    // The running reader, for tests and the log.
    var processIdentifier: Int32? { process.map(\.processIdentifier) }

    func read(completion: @escaping (Result<Data, Error>) -> Void) {
        cancel()
        nextID += 1
        let id = nextID
        do {
            try start()
            try input?.write(contentsOf: Data("read \(id)\n".utf8))
        } catch {
            stop()
            completion(.failure(error))
            return
        }
        pending = (id, completion)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.pending?.id == id else { return }
            AppLog.write("reader: no answer in \(Int(self.timeout)) s; stopped")
            self.stop()
            self.finish(id, .failure(InventoryError.timeout))
        }
    }

    // Drops the read in flight. The reader still finishes it; that answer is ignored.
    func cancel() { pending = nil }

    private func start() throws {
        if let process, process.isRunning { return }
        guard let executableURL else { throw InventoryError.malformed }
        let child = Process()
        let toReader = Pipe(), fromReader = Pipe(), errors = Pipe()
        child.executableURL = executableURL
        child.arguments = arguments
        child.standardInput = toReader
        child.standardOutput = fromReader
        child.standardError = errors
        let lines = CapturedData()
        fromReader.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            for line in lines.appendLines(chunk) {
                DispatchQueue.main.async { self?.receive(line) }
            }
        }
        let captured = CapturedData()
        diagnostics = captured
        errors.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            captured.appendTail(chunk, limit: 4096)
        }
        child.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async { self?.ended(ended) }
        }
        try child.run()
        process = child
        input = toReader.fileHandleForWriting
    }

    private func receive(_ line: Data) {
        guard let space = line.firstIndex(of: UInt8(ascii: " ")),
              let id = Int(String(decoding: line[..<space], as: UTF8.self)) else { return }
        let rest = line[line.index(after: space)...]
        guard let mark = rest.first else { return }
        let payload = Data(rest.dropFirst())
        if mark == UInt8(ascii: "+") { finish(id, .success(payload)) }
        else {
            let message = String(decoding: payload, as: UTF8.self)
            finish(id, .failure(NSError(domain: "Intermission.Automation", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message.isEmpty ? "Couldn’t reach Ghostty. Open this menu again to retry." : message])))
        }
    }

    private func ended(_ child: Process) {
        guard process === child else { return }
        process = nil
        input = nil
        guard let pending else { return }
        let message = String(decoding: diagnostics.get(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        AppLog.write("reader: exited (\(child.terminationStatus)) during a read")
        finish(pending.id, .failure(NSError(domain: "Intermission.Automation", code: Int(child.terminationStatus),
            userInfo: [NSLocalizedDescriptionKey: message.isEmpty ? "Couldn’t reach Ghostty. Open this menu again to retry." : message])))
    }

    private func stop() {
        guard let child = process else { return }
        process = nil
        try? input?.close()
        input = nil
        if child.isRunning {
            child.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            }
        }
    }

    private func finish(_ id: Int, _ result: Result<Data, Error>) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        pending.completion(result)
    }
}

// Each pipe has its own reader; diagnostics cannot corrupt the JSON payload.
private final class CapturedData: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    func set(_ data: Data) { lock.lock(); defer { lock.unlock() }; storage = data }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return storage }
    // Adds a chunk and takes out every complete line, without its newline.
    func appendLines(_ chunk: Data) -> [Data] {
        lock.lock(); defer { lock.unlock() }
        storage.append(chunk)
        var lines: [Data] = []
        while let end = storage.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(Data(storage[storage.startIndex..<end]))
            storage = Data(storage[storage.index(after: end)...])
        }
        return lines
    }
    // Keeps only the last `limit` bytes: what a reader said just before it ended.
    func appendTail(_ chunk: Data, limit: Int) {
        lock.lock(); defer { lock.unlock() }
        storage.append(chunk)
        if storage.count > limit { storage = Data(storage.suffix(limit)) }
    }
}

// AppleScript runs on a disposable helper's main thread. Pipes are drained
// concurrently, and a wall-clock deadline covers even a stalled permission prompt.
// Cancelling invalidates late results and terminates only the child we started.
@MainActor
final class GhosttyWorker {
    private var process: Process?
    private var generation = 0
    private let executableURL: URL?
    private let timeout: TimeInterval

    init(executableURL: URL? = Bundle.main.executableURL, timeout: TimeInterval = 12) {
        self.executableURL = executableURL
        self.timeout = timeout
    }

    func cancel() {
        generation += 1
        if let process, process.isRunning {
            process.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        process = nil
    }

    func run(arguments: [String], completion: @escaping (Result<Data, Error>) -> Void) {
        cancel()
        let token = generation
        let child = Process()
        let output = Pipe()
        let diagnostics = Pipe()
        child.executableURL = executableURL
        child.arguments = arguments
        child.standardOutput = output
        child.standardError = diagnostics
        do { try child.run() }
        catch { completion(.failure(error)); return }
        process = child
        let messages = CapturedData()
        let diagnosticReader = DispatchGroup()
        diagnosticReader.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            messages.set(diagnostics.fileHandleForReading.readDataToEndOfFile())
            diagnosticReader.leave()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            diagnosticReader.wait()
            child.waitUntilExit()
            DispatchQueue.main.async {
                guard token == self.generation else { return }
                self.process = nil
                if child.terminationStatus == 0 { completion(.success(data)) }
                else {
                    let message = String(decoding: messages.get(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    completion(.failure(NSError(domain: "Intermission.Automation", code: Int(child.terminationStatus),
                        userInfo: [NSLocalizedDescriptionKey: message.isEmpty ? "Couldn’t reach Ghostty. Open this menu again to retry." : message])))
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            guard token == self.generation, self.process === child else { return }
            self.cancel()
            completion(.failure(InventoryError.timeout))
        }
    }
}


// What Intermission did and why anything failed, one line each, for whoever has to
// explain it afterwards. Only the app writes it, not the tests, --probe or --reader.
enum AppLog {
    static var url = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Logs/Intermission/intermission.log")
    static var enabled = Bundle.main.bundleIdentifier != nil && !CommandLine.arguments.contains("--probe") && !CommandLine.arguments.contains("--reader")
    private static let queue = DispatchQueue(label: "co.electricmonk.intermission.log")

    static func write(_ message: String) {
        guard enabled else { return }
        let line = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                               formatOptions: [.withInternetDateTime, .withFractionalSeconds]) + " " + message + "\n"
        queue.async {
            let manager = FileManager.default
            try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Keep it small: past 5 MB the old log becomes intermission.1.log.
            if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 5_000_000 {
                let old = url.deletingPathExtension().appendingPathExtension("1.log")
                try? manager.removeItem(at: old); try? manager.moveItem(at: url, to: old)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}
