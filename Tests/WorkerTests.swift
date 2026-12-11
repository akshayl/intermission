import AppKit
import Carbon.HIToolbox
import SwiftUI

// A read captured after everything before it (the app's reads carry the time
// they were taken; a disconnected tab's record yields only to a newer one).
func freshInventory(windows: [GhosttyWindow]) -> Inventory {
    var read = Inventory(running: true, windows: windows)
    read.capturedAt = Date().timeIntervalSince1970 + 1
    return read
}

@main
struct WorkerTests {
    @MainActor
    static func readOnce(_ reader: GhosttyReaderClient) async -> Result<Data, Error> {
        await withCheckedContinuation { continuation in
            reader.read { continuation.resume(returning: $0) }
        }
    }

    @MainActor
    static func run(_ worker: GhosttyWorker, _ arguments: [String]) async -> Result<Data, Error> {
        await withCheckedContinuation { continuation in
            worker.run(arguments: arguments) { continuation.resume(returning: $0) }
        }
    }

    @MainActor
    // The Settings window's frame, drawn for offscreen renders only:
    // a render can't draw the real title bar or translucent sidebar, so the
    // traffic lights, title and sidebar rows are stood in; the detail is the
    // app's own SwiftUI.
    struct SettingsChrome<Detail: View>: View {
        let title: String
        let section: SettingsSection
        let detail: Detail
        var body: some View {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.25)],
                                id: \.self) { Circle().fill($0).frame(width: 12, height: 12) }
                        Spacer()
                        Image(systemName: "sidebar.left").foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 18).frame(height: 52)
                    ForEach(SettingsSection.allCases) { item in
                        HStack(spacing: 8) {
                            Image(systemName: item.symbol).foregroundStyle(Color.accentColor).frame(width: 20)
                            Text(item.title)
                        }
                        .font(.system(size: 13))
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(item == section ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .padding(.horizontal, 10)
                    Spacer()
                }
                .frame(width: 200)
                .background(Color.primary.opacity(0.05))
                .background(Color(nsColor: .windowBackgroundColor))
                Divider()
                VStack(spacing: 0) {
                    HStack { Text(title).font(.system(size: 13, weight: .semibold)); Spacer() }
                        .padding(.horizontal, 20).frame(height: 52)
                    detail
                }
                .background(Color(nsColor: .windowBackgroundColor))
            }
            .frame(width: 720, height: 560)
        }
    }

    // An offscreen stand-in for the window's frame: its buttons, the toolbar and a hairline.
    struct WindowFrame<Toolbar: View, Content: View>: View {
        let toolbar: Toolbar
        let content: Content
        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ForEach([NSColor.systemRed, .systemYellow, .systemGreen], id: \.self) { Circle().fill(Color(nsColor: $0)).frame(width: 12, height: 12) }
                    Spacer()
                    toolbar
                }.padding(.horizontal, 16).frame(height: 52).background(Color(nsColor: .windowBackgroundColor))
                Divider()
                content
            }
            .frame(width: 760)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
        }
    }

    @MainActor
    static func render<V: View>(_ view: V, width: CGFloat, appearance: NSAppearance.Name, to url: URL) throws {
        // At most `width` across, as a window that wide would lay it out; a view of
        // fixed size keeps its own.
        let hosting = NSHostingView(rootView: view.frame(maxWidth: width))
        hosting.appearance = NSAppearance(named: appearance)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 700)
        hosting.layoutSubtreeIfNeeded()
        hosting.frame.size = hosting.fittingSize
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { fatalError("No bitmap") }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("No PNG") }
        try data.write(to: url)
    }

    // Two saved Docs records that share one retained shell, which must show as one row.
    static func retainedDocsFixture(_ phase: String) -> (Inventory, [String: PauseSnapshot]) {
        let terminalID = "EEEEEEEE-0000-4000-8000-00000000000E"
        let conversation = "c0c0c0c0-0000-4000-8000-00000000d0c5"
        let cwd = NSHomeDirectory() + "/projects/docs"
        let shell = PauseShell(pid: 40922, tty: "/dev/ttys004", start: "Mon Nov 16 01:44:03 2026", command: "-/bin/zsh")
        let operation = PauseSnapshot(surfaceID: conversation, phase: phase, activities: [], summary: "",
            detail: phase == "resuming" ? "Resuming the conversation…" : "", name: "✳ docs",
            identity: PauseIdentity(provider: .claude, sessionID: conversation, cwd: cwd),
            retryStage: phase == "resuming" ? "resume" : nil, terminalID: terminalID,
            pausedAt: 1794887331.63276, shell: shell, exitShell: shell)
        let oldRunning = PauseSnapshot(surfaceID: terminalID, phase: "running", activities: [], summary: "", detail: "", name: "✳ docs",
            identity: PauseIdentity(provider: .claude, sessionID: "c0c0c0c0-0000-4000-8000-00000000d0c6", cwd: cwd),
            terminalID: "AAAAAAAA-0000-4000-8000-00000000000A",
            shell: PauseShell(pid: 49504, tty: "/dev/ttys005", start: "Tue Nov 17 01:10:53 2026", command: "-/bin/zsh"), exitShell: shell)
        let terminal = phase == "paused"
            ? Terminal(id: terminalID, cwd: cwd, pid: 40922, tty: shell.tty, processStart: shell.start, processCommand: shell.command)
            : Terminal(id: terminalID, cwd: cwd, pid: 51000, tty: shell.tty, provider: .claude,
                sessionID: phase == "running" ? conversation : nil, processStart: "Tue Nov 17 04:01:00 2026", processCommand: "claude")
        let inventory = Inventory(running: true, windows: [GhosttyWindow(id: "window", tabs: [GhosttyTab(id: "docs", name: phase == "paused" ? "~/projects/docs" : "docs", terminals: [terminal])])])
        return (inventory, [operation.surfaceID: operation, oldRunning.surfaceID: oldRunning])
    }

    // After Save Workspace: each paused conversation's tab is back at its shell (Ghostty
    // shows the shell's title), with the exact shell recorded by its pause;
    // `stillRunning` tabs keep Claude open. One realistic workspace for every render:
    // three windows joined on devbox (two running Claude, one Codex, so the plain
    // globe), then two local Claude tabs, ops and intermission.
    static func remoteTabs(_ home: String) -> [GhosttyTab] {
        [("mobile", "◑ mobile on devbox", AgentProvider.claude), ("billing", "✳ billing on devbox", .claude), ("api", "api on devbox", .codex)]
            .map { name, title, agent in
                GhosttyTab(id: "devbox-" + name, name: title, terminals: [Terminal(id: "t-devbox-" + name, cwd: home,
                    pid: 14800 + Int32(name.count), tty: "/dev/ttys00" + String(name.count), processStart: "Sun Nov 22 08:47:11 2026",
                    remote: RemoteJoin(command: home + "/.local/bin/hop " + name, host: "devbox"), remoteAgent: agent)])
            }
    }
    static func localTabs(_ home: String) -> [GhosttyTab] {
        [GhosttyTab(id: "ops", name: "✳ ops", terminals: [Terminal(id: "t-ops", cwd: home + "/projects/ops", provider: .claude, sessionID: "s-ops")]),
         GhosttyTab(id: "intermission", name: "◐ intermission", terminals: [Terminal(id: "t-intermission", cwd: home + "/projects/intermission", provider: .claude, sessionID: "s-intermission")])]
    }
    static func realisticTabs(_ home: String) -> [GhosttyTab] { remoteTabs(home) + localTabs(home) }

    static func savedWorkspaceFixture(stillRunning: Set<String> = [], local: [(String, String)]? = nil,
                                      before: [GhosttyTab] = [], plainTab: Bool = true) -> (Inventory, [String: PauseSnapshot]) {
        let home = NSHomeDirectory()
        let tabs: [(String, String)] = local ?? [("mobile", home + "/work/mobile"), ("billing", home + "/projects/billing"),
                                        ("intermission", home + "/projects/intermission")]
        var ghosttyTabs: [GhosttyTab] = before
        var operations: [String: PauseSnapshot] = [:]
        for (index, (name, cwd)) in tabs.enumerated() {
            let terminalID = "t-" + name, conversation = "s-" + name
            if stillRunning.contains(name) {
                ghosttyTabs.append(GhosttyTab(id: name, name: "✳ " + name, terminals: [Terminal(id: terminalID, cwd: cwd, pid: Int32(52000 + index),
                    tty: "/dev/ttys01\(index)", provider: .claude, sessionID: conversation, processStart: "Wed Nov 18 09:00:00 2026", processCommand: "claude")]))
                continue
            }
            let shell = PauseShell(pid: Int32(41000 + index), tty: "/dev/ttys01\(index)", start: "Wed Nov 18 08:00:00 2026", command: "-/bin/zsh")
            operations[conversation] = PauseSnapshot(surfaceID: conversation, phase: "paused", activities: [], summary: "", detail: "",
                name: "✳ " + name, identity: PauseIdentity(provider: .claude, sessionID: conversation, cwd: cwd),
                terminalID: terminalID, pausedAt: Date().timeIntervalSince1970 - 120, shell: shell, exitShell: shell)
            ghosttyTabs.append(GhosttyTab(id: name, name: "~/" + (cwd as NSString).lastPathComponent, terminals: [Terminal(id: terminalID, cwd: cwd,
                pid: shell.pid, tty: shell.tty, processStart: shell.start, processCommand: shell.command)]))
        }
        if plainTab { ghosttyTabs.append(GhosttyTab(id: "code", name: "~/code", terminals: [Terminal(id: "t-code", cwd: home + "/code")])) }
        return (Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: ghosttyTabs)]), operations)
    }

    // Claude Code's recaps, as its transcripts hold them (2.1.340): a system line with
    // subtype away_summary and the words in content.
    static func recapLine(_ text: String, at: String = "2026-12-08T11:19:07.674Z") -> String {
        let object: [String: Any] = ["type": "system", "subtype": "away_summary", "content": text, "timestamp": at,
                                     "sessionId": "s", "isMeta": false]
        return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)! + "\n"
    }

    @MainActor
    static func recapTests() async throws {
        // A recap cut short at three lines still shows its age, beside the last line;
        // the age is in its own text, not the one that's truncated.
        do {
            // Yesterday at this time, so it reads "Yesterday" at any hour, DST included.
            let long = Recap(text: String(repeating: "Moved the billing jobs onto the new queue and checked every retry. ", count: 12),
                             at: Calendar.current.date(byAdding: .day, value: -1, to: Date())!)
            let host = NSHostingView(rootView: RecapBlock(recap: long).frame(width: 450))
            host.frame = NSRect(x: 0, y: 0, width: 450, height: 200); host.layoutSubtreeIfNeeded()
            let ageWidth = NSHostingView(rootView: Text(long.age()).font(.system(size: 12)).fixedSize()).fittingSize.width
            precondition(long.age() == "Yesterday" && ageWidth > 20 && host.fittingSize.height < 70, "\(host.fittingSize)")
            precondition(RecapBlock.fits(full: 45, threeLines: 45) && !RecapBlock.fits(full: 60, threeLines: 45), "Cut short only when it runs past three lines")
        }
        print("PASS: a long recap is cut at three lines and keeps its age")
        // The last recap wins; other lines, a user message quoting the word, a recap
        // with no words, a broken line and an unfinished last line are passed over.
        let user = #"{"type":"user","message":{"content":"what is \"away_summary\"?"}}"# + "\n"
        let empty = #"{"type":"system","subtype":"away_summary","content":"  "}"# + "\n"
        let lines = recapLine("First recap.", at: "2026-12-08T07:45:56.266Z") + #"{"type":"assistant"}"# + "\n"
            + recapLine("Second recap.") + user + empty + #"{"type":"system","subtype":"away_summary","content":"cut"# + "\n"
            + #"{"type":"system","subtype":"turn_duration"}"#
        let found = RecapReader.latest(in: Data(lines.utf8))
        precondition(found?.text == "Second recap.", "\(String(describing: found))")
        precondition(found.map { abs($0.at.timeIntervalSince1970 - 1796728747.674) < 0.01 } == true)
        precondition(RecapReader.latest(in: Data(user.utf8)) == nil && RecapReader.latest(in: Data()) == nil)

        // Its age, never passing for what the session is doing now.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = ISO8601DateFormatter().date(from: "2026-12-08T23:40:00Z")!   // 3:40 PM there
        func age(_ seconds: TimeInterval) -> String { Recap(text: "", at: now.addingTimeInterval(-seconds)).age(now: now, calendar: calendar) }
        precondition(age(20) == "just now" && age(12 * 60) == "12 min ago" && age(3 * 3600 + 100) == "3 h ago")
        precondition(age(20 * 3600) == "Yesterday", age(20 * 3600))
        precondition(age(3 * 86400).hasPrefix("Dec"), age(3 * 86400))

        // The store: found in the transcript, read again only where it grew, an
        // unfinished line left for later, a replaced transcript read afresh.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("recaps-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("projects/-Users-example-projects-ops")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("s-ops.jsonl")
        try Data((#"{"type":"user"}"# + "\n" + recapLine("Getting the build server ready.")).utf8).write(to: file)
        let suite = "recap-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecapStore(defaults: defaults, root: root)
        let tabs = [
            GhosttyTab(id: "ops", name: "ops", terminals: [Terminal(id: "t-ops", cwd: "/p/ops", provider: .claude, sessionID: "s-ops")]),
            GhosttyTab(id: "gone", name: "gone", terminals: [Terminal(id: "t-gone", cwd: "/p/gone", provider: .claude, sessionID: "s-none")]),
            GhosttyTab(id: "far", name: "far", terminals: [Terminal(id: "t-far", cwd: "/", provider: .claude, sessionID: "s-far",
                remote: RemoteJoin(command: "/bin/hop far", host: "devbox"))]),
            GhosttyTab(id: "codex", name: "codex", terminals: [Terminal(id: "t-codex", cwd: "/", provider: .codex, sessionID: "s-codex")])]
        let inventory = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: tabs)])
        precondition(RecapStore.sessionIDs(inventory) == ["s-ops", "s-none"], "only local Claude sessions")
        func settle(_ check: () -> Bool) async throws {
            for _ in 0..<100 { if check() { return }; try await Task.sleep(nanoseconds: 20_000_000) }
            preconditionFailure("recaps never settled")
        }
        store.refresh(inventory)
        try await settle { store.recap("s-ops")?.text == "Getting the build server ready." }
        precondition(store.recap("s-none") == nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((recapLine("The build server is updating.").dropLast() + "").utf8))   // no newline yet
        store.refresh(inventory)
        try await Task.sleep(nanoseconds: 200_000_000)
        precondition(store.recap("s-ops")?.text == "Getting the build server ready.", "an unfinished line waits")
        try handle.write(contentsOf: Data("\n".utf8))
        try handle.close()
        store.refresh(inventory)
        try await settle { store.recap("s-ops")?.text == "The build server is updating." }
        try Data(recapLine("A new transcript.").utf8).write(to: file)   // shorter: replaced
        store.refresh(inventory)
        try await settle { store.recap("s-ops")?.text == "A new transcript." }

        // A long transcript: only its end is read, from the middle of a line.
        let long = folder.appendingPathComponent("s-long.jsonl")
        var filler = Data(repeating: 0x61, count: 1000); filler.append(0x0A)
        var big = Data(recapLine("Too far back.").utf8)
        for _ in 0..<(Int(RecapStore.firstReadBytes) / 1000 + 10) { big.append(filler) }
        big.append(Data(recapLine("Near the end.").utf8))
        try big.write(to: long)
        let longTabs = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [GhosttyTab(id: "l", name: "l",
            terminals: [Terminal(id: "t-l", cwd: "/", provider: .claude, sessionID: "s-long")])] + tabs)])
        store.refresh(longTabs)
        try await settle { store.recap("s-long")?.text == "Near the end." }

        // Open and closed, one or all, kept between launches; a session that's gone is
        // forgotten, and one without a recap never counts as open.
        precondition(!store.isOpen("s-ops"))
        store.toggle("s-ops")
        precondition(store.isOpen("s-ops") && store.allOpen(["s-ops", "s-none"]), "s-none has no recap, so it doesn't count")
        store.toggleAll(["s-ops", "s-long"])
        precondition(store.isOpen("s-long") && store.isOpen("s-ops"), "not all open, so all open")
        store.toggleAll(["s-ops", "s-long"])
        precondition(!store.isOpen("s-long") && !store.isOpen("s-ops"), "all open, so all closed")
        store.toggleAll(["s-ops", "s-long"])
        let reopened = RecapStore(defaults: defaults, root: root)
        precondition(reopened.open == ["s-ops", "s-long"], "kept between launches")
        store.refresh(inventory)   // s-long's tab is closed
        try await settle { !store.open.contains("s-long") }
        precondition(store.open == ["s-ops"])

        // Which rows have one: a Claude tab open here, not a saved, remote or Codex one.
        let window = GhosttyWindow(id: "w", tabs: tabs)
        let local = PanelSession(window: window, tab: tabs[0])
        precondition(SessionPanel.recapSessionID(local) == "s-ops")
        for (tab, saved, present) in [(tabs[0], true, false), (tabs[2], false, true), (tabs[3], false, true)] {
            precondition(SessionPanel.recapSessionID(PanelSession(window: window, tab: tab, present: present, saved: saved)) == nil)
        }
        try? FileManager.default.removeItem(at: root)
        print("PASS: a session's recap comes from its transcript, newest first, read only where it grew, shown with its age, opened one or all, and kept between launches")
    }

    @MainActor
    // Intermission's save of the workspace, from real tab shapes: three Claude tabs, two
    // Codex tabs behind a launcher, and the paused Docs shell.
    static func workspaceTests() throws {
        let home = NSHomeDirectory()
        // Claude reports each conversation's own folder; only absolute ones count.
        let rows = """
        [{"cwd":"\(home)/work/mobile","kind":"interactive","name":"mobile","pid":31360,"sessionId":"a1a1a1a1-0000-4000-8000-000000000001","startedAt":1,"status":"idle"},
         {"cwd":"relative/path","pid":28401,"sessionId":"b2b2b2b2-0000-4000-8000-000000000002"},
         {"cwd":"\(home)/projects/docs","pid":92923,"sessionId":"not-a-uuid"}]
        """
        let parsed = ClaudeSessions.parse(Data(rows.utf8), executable: "/bin/claude")!
        precondition(ClaudeSessions.parse(Data("not json".utf8), executable: "/bin/claude") == nil, "A failed read isn’t an empty one")
        precondition(parsed[31360] == ClaudeSession(id: "a1a1a1a1-0000-4000-8000-000000000001", cwd: home + "/work/mobile", executable: "/bin/claude", activity: .idle))
        precondition(parsed[28401]?.cwd == nil && parsed[28401]?.id == "b2b2b2b2-0000-4000-8000-000000000002")
        precondition(parsed[92923] == nil && parsed.count == 2)
        // Claude's own state for each conversation.
        precondition(parsed[28401]?.activity == nil, "No status reported: unknown, not idle")
        let states = AgentActivity.parse([["pid": 1, "status": "busy"], ["pid": 2, "status": "waiting"],
                                          ["pid": 3, "status": "idle"], ["pid": 4, "status": "thinking"], ["status": "busy"]])
        precondition(states == [1: .busy, 2: .waiting, 3: .idle], "Only Claude's words count")
        // "shell": its turn ended with a background shell command still running; that's
        // work, so the thinking orb.
        precondition(AgentActivity.parse([["pid": 5, "status": "shell"]]) == [5: .busy], "Background shell work reads as working")
        let withShell = ClaudeSessions.parse(Data(#"[{"pid":7,"sessionId":"a1a1a1a1-0000-4000-8000-000000000007","status":"shell"}]"#.utf8), executable: "/bin/claude")
        precondition(withShell?[7]?.activity == .busy)
        precondition(AgentMark.resolve(status: .running, activity: AgentActivity.from("shell")) == .working)
        precondition(AgentActivity.from("thinking") == nil && AgentActivity.from(nil) == nil, "Unknown words stay unknown")

        // Ghostty's answer: a window's selected tab and a hand-set tab name.
        func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
            let result = NSAppleEventDescriptor.list()
            for (index, item) in items.enumerated() { result.insert(item, at: index + 1) }
            return result
        }
        func text(_ value: String) -> NSAppleEventDescriptor { NSAppleEventDescriptor(string: value) }
        let terminalRow = list([text("t1"), text("/w"), NSAppleEventDescriptor(int32: 0), text("")])
        let answer = list([list([text("w1"), list([list([text("tab1"), text("✳ mobile"), list([terminalRow]), text("t1"), text("")]),
                                                   list([text("tab2"), text("notes"), list([terminalRow]), text(""), text("notes")])]), text("tab2")])])
        let read = try GhosttyReader.parse(answer)
        precondition(read.windows[0].selectedTabID == "tab2" && read.windows[0].tabs[0].nameOverride == nil
            && read.windows[0].tabs[1].nameOverride == "notes" && read.windows[0].tabs[0].focusedTerminalID == "t1")
        let older = list([list([text("w1"), list([list([text("tab1"), text("x"), list([terminalRow])])])])])
        let olderRead = try GhosttyReader.parse(older); precondition(olderRead.windows[0].selectedTabID == nil)

        let (docsInventory, docsOperations) = retainedDocsFixture("paused")
        let docsTab = docsInventory.windows[0].tabs[0]
        func claude(_ id: String, _ name: String, _ tabCwd: String, _ sessionCwd: String) -> GhosttyTab {
            GhosttyTab(id: id, name: name, terminals: [Terminal(id: id + "-t", cwd: tabCwd, provider: .claude,
                sessionID: id + "-0000-4000-8000-000000000000", sessionCwd: sessionCwd, executable: home + "/.local/bin/claude")])
        }
        func codex(_ id: String, _ name: String) -> GhosttyTab {
            GhosttyTab(id: id, name: name, terminals: [Terminal(id: id + "-t", cwd: home + "/work/api", provider: .codex)])
        }
        let workspace = Inventory(running: true, windows: [GhosttyWindow(id: "w1", tabs: [
            claude("aaaaaaaa", "✳ mobile", home, home + "/work/mobile"),
            codex("api", "api | work"),
            claude("bbbbbbbb", "✳ billing", home + "/projects/billing", home + "/projects/billing"),
            codex("iapi", "intermission | work"),
            claude("cccccccc", "◑ intermission", home + "/projects/intermission", home + "/projects/intermission"),
            GhosttyTab(id: docsTab.id, name: docsTab.name, terminals: docsTab.terminals, nameOverride: "docs"),
            GhosttyTab(id: "plain", name: "~/code", terminals: [Terminal(id: "plain-t", cwd: home + "/code")]),
        ], selectedTabID: "bbbbbbbb")])
        let now = 1794890000.0
        let snapshot = WorkspaceSnapshot.capture(workspace, operations: docsOperations, ghosttyLaunchedAt: 100, now: now)!
        let tabs = snapshot.windows[0].tabs
        precondition(snapshot.windows.count == 1 && tabs.count == 7 && snapshot.windows[0].selectedTab == 2)
        // A running conversation resumes in its own folder, not the tab's.
        precondition(tabs[0].conversation == WorkspaceSnapshot.Conversation(provider: .claude, id: "aaaaaaaa-0000-4000-8000-000000000000",
            cwd: home + "/work/mobile", executable: home + "/.local/bin/claude", paused: false))
        precondition(tabs[0].title == "mobile" && tabs[0].nameOverride == nil && tabs[0].cwd == home)
        precondition(tabs[1].title == "api | work" && tabs[4].title == "intermission")
        // Claude's mark flipping (◑ working, ✳ idle) is the same workspace: no rewrite.
        var flipped = workspace
        flipped = Inventory(running: true, windows: [GhosttyWindow(id: "w1", tabs: workspace.windows[0].tabs.map { tab in
            GhosttyTab(id: tab.id, name: tab.name.hasPrefix("✳ ") ? "◐ " + tab.name.dropFirst(2) : tab.name,
                       terminals: tab.terminals, nameOverride: tab.nameOverride)
        }, selectedTabID: "bbbbbbbb")])
        precondition(WorkspaceSnapshot.capture(flipped, operations: docsOperations, ghosttyLaunchedAt: 100, now: now + 5)!.sameWorkspace(as: snapshot))
        // Codex is recorded as Codex, with no guessed conversation.
        precondition(tabs[1].provider == .codex && tabs[1].conversation == nil && tabs[3].provider == .codex)
        // The paused Docs shell holds its paused conversation.
        precondition(tabs[5].nameOverride == "docs" && tabs[5].provider == .claude
            && tabs[5].conversation?.id == "c0c0c0c0-0000-4000-8000-00000000d0c5" && tabs[5].conversation?.paused == true
            && tabs[5].conversation?.cwd == home + "/projects/docs")
        precondition(tabs[6].provider == nil && tabs[6].conversation == nil && tabs[6].cwd == home + "/code")
        precondition(snapshot.conversations.count == 4)
        // Nothing to save is never saved.
        precondition(WorkspaceSnapshot.capture(Inventory(running: false, windows: []), operations: [:], ghosttyLaunchedAt: nil, now: now) == nil)
        precondition(WorkspaceSnapshot.capture(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [])]), operations: [:], ghosttyLaunchedAt: 1, now: now) == nil)
        print("PASS: the workspace snapshot records order, names, folders and each tab’s exact conversation, running or paused")

        // The restore plan for that workspace, worked out offline.
        let folders: Set<String> = [home, home + "/work/mobile", home + "/work/api", home + "/projects/billing",
                                    home + "/projects/intermission", home + "/projects/docs", home + "/code"]
        let plan = RestorePlan.make(snapshot, openConversations: [], home: home, folderExists: folders.contains)
        let planned = plan.windows[0].tabs
        precondition(plan.windows.count == 1 && planned.count == 7 && plan.skipped.isEmpty && plan.windows[0].selectedTab == 2)
        precondition(planned.map(\.title) == ["mobile", "api | work", "billing", "intermission | work", "intermission", "docs", "~/code"])
        precondition(planned[0].folder == home + "/work/mobile"
            && planned[0].command == "'" + home + "/.local/bin/claude' --resume 'aaaaaaaa-0000-4000-8000-000000000000'"
            && planned[0].note == "Not wrapped up before Ghostty closed; it continues from its last reply.")
        precondition(planned[1].command == nil && planned[1].folder == home + "/work/api"
            && planned[1].note == "Codex couldn’t be identified, so it wasn’t restarted.")
        // A paused conversation comes back clean, under the name set for its tab.
        precondition(planned[5].command == "'claude' --resume 'c0c0c0c0-0000-4000-8000-00000000d0c5'" && planned[5].note == nil
            && planned[5].nameOverride == "docs" && planned[5].folder == home + "/projects/docs")
        precondition(planned[6].command == nil && planned[6].note == nil && planned[6].folder == home + "/code")
        precondition(plan.resumes == 4 && plan.tabCount == 7)
        // A conversation already open elsewhere is never opened twice: it stays in the
        // plan, marked, so the saved tab can come back once that tab closes; its
        // restore item starts skipped.
        let partial = RestorePlan.make(snapshot, openConversations: ["aaaaaaaa-0000-4000-8000-000000000000"], home: home, folderExists: folders.contains)
        precondition(partial.skipped.isEmpty && partial.windows[0].tabs.count == 7 && partial.windows[0].selectedTab == 2
            && partial.windows[0].tabs[0].alreadyOpen == true && partial.windows[0].tabs[1].alreadyOpen == nil)
        let partialRecord = RestoreRecord(snapshot: 1, plan: partial, now: 2)
        precondition(partialRecord.items[0].state == .skipped && partialRecord.items[1...].allSatisfy { $0.state == .pending })
        // A folder that's gone: the shell opens at home and says so.
        let gone = RestorePlan.make(snapshot, openConversations: [], home: home, folderExists: { $0 != home + "/code" && $0 != home + "/projects/billing" })
        precondition(gone.windows[0].tabs[6].folder == home && gone.windows[0].tabs[6].note == "Its folder no longer exists; opened in your home folder.")
        precondition(gone.windows[0].tabs[2].command == nil && gone.windows[0].tabs[2].note == "Its folder no longer exists, so the session couldn’t be restored.")
        // Quoting survives a quote in a path.
        precondition(RestorePlan.resumeCommand(.init(provider: .claude, id: "x", cwd: "/", executable: "/o'neil/claude", paused: true))
            == "'/o'\\''neil/claude' --resume 'x'")
        print("PASS: the restore plan reopens every tab in order, resumes each conversation in its own folder and never opens one twice")
        // A remote tab's agent goes into the save, so its saved row shows Claude with the
        // globe as its open row does; it doesn't make the tabs differ.
        do {
            let join = RemoteJoin(command: "/Users/a/.local/bin/hop mobile", host: "devbox")
            func read(_ agent: AgentProvider?) -> WorkspaceSnapshot {
                var terminal = Terminal(id: "t", cwd: "/", remote: join); terminal.remoteAgent = agent
                return WorkspaceSnapshot.capture(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [GhosttyTab(id: "a", name: "mobile on devbox", terminals: [terminal])])]),
                                                 operations: [:], ghosttyLaunchedAt: 1, now: 2)!
            }
            precondition(read(.claude).windows[0].tabs[0].remoteAgent == .claude && read(nil).windows[0].tabs[0].remoteAgent == nil)
            precondition(read(.claude).sameTabs(as: read(nil)))
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func shot(_ names: [String], launch: TimeInterval, at time: TimeInterval) -> WorkspaceSnapshot {
            WorkspaceSnapshot(ghosttyLaunchedAt: launch, capturedAt: time,
                              windows: [.init(tabs: names.map { .init(title: $0, cwd: "/" + $0) })])
        }
        var store = WorkspaceSnapshotStore(directory: directory)
        func observe(_ snapshot: WorkspaceSnapshot?) -> Bool { try! store.observe(snapshot) }
        precondition(observe(shot(["a", "b", "c"], launch: 100, at: 1000)))
        precondition(!observe(shot(["a", "b", "c"], launch: 100, at: 1005)))   // unchanged: no write
        precondition(observe(shot(["a", "b", "c", "d"], launch: 100, at: 1100)))
        precondition(store.previousRuns().isEmpty)
        // Intermission restarting inside the same Ghostty run files nothing.
        store = WorkspaceSnapshotStore(directory: directory)
        precondition(store.current?.tabCount == 4)
        precondition(!observe(shot(["a", "b", "c", "d"], launch: 100, at: 1200)))
        precondition(store.previousRuns().isEmpty)
        // Ghostty quits: the read sees nothing, and the workspace is filed at once.
        precondition(observe(nil))
        precondition(store.previousRuns().map(\.tabCount) == [4] && store.current == nil)
        precondition(!observe(nil))
        precondition(observe(shot(["fresh"], launch: 300, at: 2000)))
        precondition(store.previousRuns().map(\.tabCount) == [4])
        // Ghostty relaunched between two reads (a crash, an update): same result.
        precondition(observe(shot(["fresh", "two"], launch: 300, at: 2100)))
        precondition(observe(shot(["after"], launch: 500, at: 3000)))
        precondition(store.previousRuns().map(\.tabCount) == [2, 4])
        // A read during the quit saw windows closing: the fuller one is kept.
        precondition(observe(shot(["p", "q", "r", "s", "t"], launch: 500, at: 3100)))
        precondition(observe(shot(["p"], launch: 500, at: 3104)))
        precondition(observe(shot(["x"], launch: 700, at: 4000)))
        precondition(store.previousRuns().first?.tabCount == 5)
        // Closing tabs at leisure before quitting is what's saved.
        precondition(observe(shot(["k", "l", "m"], launch: 700, at: 4100)))
        precondition(observe(shot(["k"], launch: 700, at: 4200)))
        precondition(observe(shot(["y"], launch: 900, at: 5000)))
        precondition(store.previousRuns().first?.tabCount == 1)
        // Only the last ten runs are kept.
        for run in 0..<12 {
            precondition(observe(shot(["r\(run)"], launch: 1000 + Double(run) * 100, at: 6000 + Double(run) * 100)))
        }
        precondition(store.previousRuns().count == WorkspaceSnapshotStore.keptRuns)
        precondition(store.previousRuns().first?.windows[0].tabs[0].title == "r10")
        // Six tabs, then more than ten plain-shell runs, none reopening them. The six
        // stay on disk and stay the row, also with an unreadable restore record; once
        // reopened, the newest wins.
        do {
            let protected = directory.appendingPathComponent("protected")
            var keeper = WorkspaceSnapshotStore(directory: protected)
            var six = shot(["m", "f", "b", "h"], launch: 100, at: 1000)
            six.windows[0].tabs = six.windows[0].tabs.map { var tab = $0; tab.rejoin = RemoteJoin(command: "hop " + tab.title, host: "devbox"); tab.detached = true; return tab }
            six.windows[0].tabs.append(.init(title: "intermission", cwd: "/i", provider: .claude,
                                             conversation: .init(provider: .claude, id: "i", cwd: "/i", paused: true)))
            precondition(try! keeper.observe(six) && (try! keeper.observe(nil, endedBecause: .processEnded)))
            for run in 0..<12 {
                let start = 2000 + Double(run) * 100
                precondition(try! keeper.observe(shot(["~"], launch: start, at: start + 1)))
                precondition(try! keeper.observe(nil, endedBecause: .processEnded))
            }
            keeper = WorkspaceSnapshotStore(directory: protected)
            let runs = keeper.previousRuns()
            precondition(runs.count == WorkspaceSnapshotStore.keptRuns + 1 && runs.last?.capturedAt == 1000, "\(runs.map(\.capturedAt))")
            let records = RestoreRecords(directory: protected.appendingPathComponent("restores"))
            func reopened(_ run: WorkspaceSnapshot) -> Bool {
                if case .found(let record) = records.load(run.capturedAt) { return record.finished || record.dismissed }
                return false
            }
            precondition(RestoreController.offeredRun(runs, runningSince: nil, reopened: reopened)?.capturedAt == 1000, "Six tabs stay the row")
            try! FileManager.default.createDirectory(at: records.directory, withIntermediateDirectories: true)
            try! Data("not json".utf8).write(to: records.directory.appendingPathComponent("1000.json"))
            precondition(RestoreController.offeredRun(runs, runningSince: 5000, reopened: reopened)?.capturedAt == 1000, "Unreadable record: still the row")
            precondition(RestoreController.offeredRun(runs, runningSince: nil) { $0.capturedAt == 1000 }?.capturedAt == runs.first?.capturedAt,
                         "Reopened: the newest wins")
        }
        // An older file with no end reason (filed on a wrong "not running" read) that
        // has sessions, newer than a six-tab save, while that Ghostty keeps running and
        // its last window is closed twelve times. The six must stay.
        do {
            let legacyDir = directory.appendingPathComponent("legacy-pin")
            var keeper = WorkspaceSnapshotStore(directory: legacyDir)
            var six = shot(["m", "f", "b", "h", "o"], launch: 100, at: 1000)
            six.windows[0].tabs = six.windows[0].tabs.map { var tab = $0; tab.rejoin = RemoteJoin(command: "hop " + tab.title, host: "devbox"); return tab }
            six.windows[0].tabs.append(.init(title: "intermission", cwd: "/i", provider: .claude,
                                             conversation: .init(provider: .claude, id: "i", cwd: "/i", paused: true)))
            precondition(try! keeper.observe(six) && (try! keeper.observe(nil, endedBecause: .processEnded)))
            var stale = six
            stale.capturedAt = 2000; stale.ghosttyLaunchedAt = 1900; stale.endedAt = 2000; stale.endReason = nil
            let encoder = JSONEncoder()
            try! encoder.encode(stale).write(to: keeper.previousDirectory.appendingPathComponent("2000.json"))
            let launch: TimeInterval = 1900
            precondition(RestoreController.offeredRun(keeper.previousRuns(), runningSince: launch)?.capturedAt == 1000, "Before: the six")
            for run in 0..<12 {
                let at = 3000 + Double(run) * 1000
                precondition(try! keeper.observe(shot(["~"], launch: launch, at: at)))
                precondition(try! keeper.observe(nil, endedBecause: .lastWindowClosed))
            }
            keeper = WorkspaceSnapshotStore(directory: legacyDir)
            let runs = keeper.previousRuns()
            precondition(runs.contains { $0.capturedAt == 1000 } && runs.contains { $0.capturedAt == 2000 }, "\(runs.map(\.capturedAt))")
            precondition(RestoreController.offeredRun(runs, runningSince: launch)?.capturedAt == 1000, "After twelve closes: still the six")
            precondition(RestoreController.offeredRun(runs, runningSince: 99_999)?.capturedAt == 2000, "Another Ghostty: the legacy run is newer and counts")
        }
        print("PASS: the saved workspace survives a quit, crash or relaunch, keeps the fuller one in a quit race, and keeps ten runs")

        // What must survive files that are missing, unreadable or written twice.
        func count(_ tabs: Int, _ time: TimeInterval, _ launch: TimeInterval = 100) -> WorkspaceSnapshot {
            WorkspaceSnapshot(ghosttyLaunchedAt: launch, capturedAt: time,
                windows: [.init(tabs: (0..<tabs).map { .init(title: "tab\($0)", cwd: "/") })])
        }
        func archived(_ name: String, _ steps: [WorkspaceSnapshot?]) -> Int {
            let review = WorkspaceSnapshotStore(directory: directory.appendingPathComponent(name))
            for step in steps { _ = try! review.observe(step) }
            return review.previousRuns().first?.tabCount ?? 0
        }
        // 1a. Unchanged for a long time, then windows closing as Ghostty quits:
        // the time it was last seen counts, not the time it last changed.
        precondition(archived("stable-then-quit", [count(5, 1000), count(5, 2000), count(1, 2004), nil, count(1, 2100, 200)]) == 5)
        // 1b. Several reads during one quit: the original full set is kept.
        precondition(archived("multi-shrink", [count(5, 1000), count(3, 1003), count(1, 1006), nil, count(1, 1100, 200)]) == 5)
        // 1c. Tabs closed on purpose and left that way, then a quit: the closed
        // tabs don't come back.
        precondition(archived("intentional-shrink", [count(5, 1000), count(1, 1004), count(1, 2000), nil, count(1, 2100, 200)]) == 1)
        // 1d. A relaunch between reads, mid-quit, keeps the fuller one too.
        precondition(archived("relaunch-mid-quit", [count(5, 1000), count(5, 2000), count(2, 2003), count(1, 2100, 200)]) == 5)
        // 2. A failed write changes nothing in memory and is retried on the
        // next read, even of an unchanged workspace; the failure is visible.
        do {
            let failing = directory.appendingPathComponent("failed-write")
            let blocker = failing.appendingPathComponent("current.json")
            try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
            let review = WorkspaceSnapshotStore(directory: failing)
            var failed = false
            do { try review.observe(count(5, 1000)) } catch { failed = true }
            precondition(failed && review.savingFailed && review.current == nil)
            try FileManager.default.removeItem(at: blocker)
            let retried = try review.observe(count(5, 1005)); precondition(retried && !review.savingFailed)
            precondition(FileManager.default.fileExists(atPath: blocker.path) && review.current?.tabCount == 5)
        }
        // 3. The last window closing is a run's end even if Intermission
        // restarts before Ghostty opens a new window under the same launch.
        do {
            let restarting = directory.appendingPathComponent("windowless-restart")
            var review = WorkspaceSnapshotStore(directory: restarting)
            _ = try review.observe(count(5, 1000))
            _ = try review.observe(nil)
            review = WorkspaceSnapshotStore(directory: restarting)
            _ = try review.observe(count(1, 2000))
            _ = try review.observe(count(2, 2100))
            precondition(review.previousRuns().map(\.tabCount) == [5] && review.current?.tabCount == 2)
        }
        // 4. One conversation saved in two tabs is resumed once.
        do {
            let conversation = WorkspaceSnapshot.Conversation(provider: .claude, id: "aaaaaaaa-0000-4000-8000-000000000000", cwd: "/", paused: false)
            let tab = WorkspaceSnapshot.Tab(title: "same", cwd: "/", provider: .claude, conversation: conversation)
            let twice = WorkspaceSnapshot(capturedAt: 1000, windows: [.init(tabs: [tab]), .init(tabs: [tab])])
            let plan = RestorePlan.make(twice, openConversations: [], folderExists: { _ in true })
            precondition(plan.resumes == 1 && plan.skipped == [RestorePlan.Skipped(title: "same", reason: "Already restored in another tab.")])
        }
        // An older file holding one bare snapshot still loads.
        do {
            let legacy = directory.appendingPathComponent("legacy")
            try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
            try JSONEncoder().encode(count(3, 900)).write(to: legacy.appendingPathComponent("current.json"))
            try Data("{}".utf8).write(to: legacy.appendingPathComponent("before.json"))
            let review = WorkspaceSnapshotStore(directory: legacy)
            precondition(review.current?.tabCount == 3 && !FileManager.default.fileExists(atPath: legacy.appendingPathComponent("before.json").path))
        }
        print("PASS: a quit keeps the fullest recent workspace, closed tabs stay closed, failed saves retry, the last window’s close survives a restart, and one conversation restores once")
        // The autosave is always shown as its own Autosaved row, not a footer line.
        do {
            let now = Date().timeIntervalSince1970
            func note(_ store: WorkspaceSnapshotStore) -> AutosaveNote? {
                SessionPanel.autosaveNote(savedAt: store.lastSavedAt, error: store.lastSaveError, current: store.current)
            }
            let clock = { (time: TimeInterval) in RestoreOffer.day(time) }
            // Nothing before the first save.
            let fresh = WorkspaceSnapshotStore(directory: directory.appendingPathComponent("note-fresh"))
            precondition(note(fresh) == nil, "No autosave line before anything is saved")
            // After a write: the time it was saved, not a warning.
            _ = try fresh.observe(count(3, now - 120))
            precondition(note(fresh) == AutosaveNote(text: clock(now - 120), warning: false, help: nil, counts: "3 tabs", live: true, blank: true, snapshot: fresh.current))
            // Seen again unchanged: still the time it last changed.
            _ = try fresh.observe(count(3, now - 60))
            precondition(note(fresh)?.text == clock(now - 120))
            // A change: the new time.
            _ = try fresh.observe(count(4, now - 5))
            precondition(note(fresh)?.text == clock(now - 5))
            // Ghostty closed: the time the run closed, which Restore offers.
            _ = try fresh.observe(nil)
            precondition(fresh.current == nil && note(fresh)?.text == clock(now - 5) && note(fresh)?.live == false,
                         "Closed: no live row; the real Autosaved offer takes over")
            // And after Intermission restarts with Ghostty still closed.
            let reopened = WorkspaceSnapshotStore(directory: directory.appendingPathComponent("note-fresh"))
            precondition(note(reopened)?.text == clock(now - 5))
            // An older day names the day.
            let old = now - 4 * 86_400
            let older = WorkspaceSnapshotStore(directory: directory.appendingPathComponent("note-older"))
            _ = try older.observe(count(2, old))
            let olderText = note(older)?.text ?? ""
            precondition(olderText == RestoreOffer.day(old) && olderText.contains(Date(timeIntervalSince1970: old).formatted(.dateTime.month(.abbreviated).day())),
                         "An older save shows its date: \(olderText)")
            // A failing save is a warning, with the reason when known, until
            // the next write succeeds.
            let failing = directory.appendingPathComponent("note-failing")
            let blocker = failing.appendingPathComponent("current.json")
            try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
            let broken = WorkspaceSnapshotStore(directory: failing)
            do { try broken.observe(count(3, now)) } catch {}
            let warning = note(broken)
            precondition(warning?.warning == true && warning?.text.hasPrefix("Autosave isn’t working") == true && warning?.help != nil)
            try FileManager.default.removeItem(at: blocker)
            _ = try broken.observe(count(3, now + 5))
            precondition(note(broken) == AutosaveNote(text: clock(now + 5), warning: false, help: nil, counts: "3 tabs", live: true, blank: true, snapshot: broken.current))
            precondition(SessionPanel.autosaveNote(savedAt: nil, error: CocoaError(.fileWriteOutOfSpace))?.text
                         == "Autosave isn’t working — the disk is full")
            precondition(SessionPanel.autosaveNote(savedAt: now, error: CocoaError(.fileWriteUnknown))?.text == "Autosave isn’t working")
        }
        // The row: shown with Resume All disabled while its run is open, hidden
        // once a real Autosaved offer stands in its place, but kept whenever
        // saving fails; a Paused offer doesn't hide it.
        do {
            let model = SessionPanelModel()
            let live = SessionPanel.autosaveNote(savedAt: Date().timeIntervalSince1970, error: nil,
                current: WorkspaceSnapshot(ghosttyLaunchedAt: 1, capturedAt: 1, windows: [.init(tabs: [.init(title: "a", cwd: "/a")])]))
            precondition(model.liveAutosave == nil, "Nothing before the first save")
            model.autosave = live
            precondition(model.liveAutosave == live && live?.counts == "1 tab")
            let snapshot = WorkspaceSnapshot(ghosttyLaunchedAt: 1, capturedAt: 1, windows: [.init(tabs: [.init(title: "a", cwd: "/a")])])
            let plan = RestorePlan.make(snapshot, openConversations: [], folderExists: { _ in true })
            model.restores = [RestoreOffer(snapshot: snapshot, record: RestoreRecord(snapshot: 1, plan: plan, now: 0), source: .saved)]
            precondition(model.liveAutosave == nil, "Plain shells only beside a saved row: no live row")
            let working = SessionPanel.autosaveNote(savedAt: Date().timeIntervalSince1970, error: nil,
                current: WorkspaceSnapshot(ghosttyLaunchedAt: 1, capturedAt: 1, windows: [.init(tabs: [.init(title: "a", cwd: "/a", provider: .claude,
                    conversation: .init(provider: .claude, id: "new", cwd: "/a", paused: false))])]))
            model.autosave = working
            precondition(model.liveAutosave == working, "A Paused offer doesn’t hide the live Autosaved row")
            model.restores.append(RestoreOffer(snapshot: snapshot, record: RestoreRecord(snapshot: 1, plan: plan, now: 0)))
            precondition(model.liveAutosave == nil, "A real Autosaved offer takes the row’s place")
            model.autosave = SessionPanel.autosaveNote(savedAt: nil, error: CocoaError(.fileWriteOutOfSpace), current: snapshot)
            precondition(model.liveAutosave?.warning == true, "A failing save is always shown")
            model.autosave = SessionPanel.autosaveNote(savedAt: 5, error: nil, current: nil)
            model.restores = []
            precondition(model.liveAutosave == nil, "Ghostty closed and its offer dismissed: no row that can’t do anything")
            precondition(SessionPanel.liveAutosaveHelp == "Available once these tabs are saved or closed")
            // One place to restore: the open tabs' card must be there whenever some of
            // them are saved in place, whatever else is offered.
            let auto = RestoreOffer(snapshot: snapshot, record: RestoreRecord(snapshot: 1, plan: plan, now: 0))
            let mine = RestoreOffer(snapshot: snapshot, record: RestoreRecord(snapshot: 1, plan: plan, now: 0), source: .saved)
            model.autosave = working
            model.restores = [auto]
            precondition(model.liveRow(restorable: false) == nil && model.liveRow(restorable: true) == working,
                         "Save All, then a new tab, with an older autosave offered")
            model.restores = [mine, auto]
            precondition(model.liveRow(restorable: true) == working)
            // A set of these very tabs is listed: its own card is theirs (restoring saved
            // ones in place included), never a second card for them.
            let these = working!.snapshot!
            let mineOfThese = RestoreOffer(snapshot: these, record: RestoreRecord(snapshot: 1,
                plan: RestorePlan.make(these, openConversations: [], folderExists: { _ in true }), now: 0), source: .saved)
            model.restores = [mineOfThese, auto]
            precondition(model.liveRow(restorable: false) == nil && model.liveRow(restorable: true) == nil, "Never two cards for one set's tabs")
            model.restores = []
        }
        print("PASS: the Autosaved row says when the workspace was last autosaved, names an older day, warns while saving fails, and shows a disabled Resume All while its workspace is open")
    }

    // Stands in for Ghostty: records every create, fails where told, and
    // starts a tab's conversation unless told not to.
    class FakeGhostty: GhosttyCreating, @unchecked Sendable {
        var calls: [String] = []
        // What each created tab was given to type, in order.
        var typed: [String?] = []
        var failAt: Int? = nil
        var notRunningAt: Int? = nil
        // Says "not running" just once, at this call, then carries on.
        var notRunningOnceAt: Int? = nil
        var liveReadNotSentOnce = false
        // Which Ghostty run is up; a hook runs at each sleep of a restore.
        var launchID: String? = "run-1"
        func launch() -> String? { launchID }
        var duringSleep: () -> Void = {}
        var goneWindows: Set<String> = []
        var live: [String: String] = [:]
        var startsConversations = true
        var liveReadFails = false
        // Joined tabs open now: command by terminal ID.
        var joins: [String: String] = [:]
        var joinReadFails = false
        // Tabs beyond those, whole, as the real one's probe would give them.
        var shells: Inventory?
        // One read of everything: what runs, what's joined, and the rest.
        func openTabs() throws -> Inventory {
            let running = try liveConversations().map { id, conversation in
                GhosttyTab(id: id, name: id, terminals: [Terminal(id: id, cwd: "/", provider: .claude, sessionID: conversation)]) }
            let joined = joins.map { id, command in
                GhosttyTab(id: id, name: id, terminals: [Terminal(id: id, cwd: "/", remote: RemoteJoin(command: command, host: "devbox"))]) }
            var all = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: running + joined)] + (shells?.windows ?? []))
            all.claudeIdentityComplete = shells?.claudeIdentityComplete ?? true
            all.unresolvedTerminals = joinReadFails ? ["unread"] : shells?.unresolvedTerminals ?? []
            return all
        }
        // The window open as a restore starts.
        var open: OpenWindow?
        func openWindow(launch: String) throws -> OpenWindow? { open }
        // Ghostty knowing the window by another ID once it has a second tab.
        var renamed: String?
        func window(of terminal: String, launch: String) -> String? { renamed ?? open?.id }
        // The window's tabs in order, by terminal, when a test sets them.
        var layout: [String] = []
        func position(of terminal: String, in window: String, launch: String) -> Int? { layout.firstIndex(of: terminal) }
        private var windows = 0, terminals = 0
        private func check(_ call: String) throws {
            if calls.count == notRunningAt { throw RestoreError.notSent }
            if calls.count == notRunningOnceAt { notRunningOnceAt = nil; throw RestoreError.notSent }
            calls.append(call)
            if calls.count - 1 == failAt { throw RestoreError.unconfirmed }
        }
        private func started(_ tab: RestorePlan.Tab) -> String {
            terminals += 1
            if startsConversations, let id = tab.conversation?.id { live["t\(terminals)"] = id }
            if !layout.isEmpty { layout.append("t\(terminals)") }
            return "t\(terminals)"
        }
        func newWindow(_ tab: RestorePlan.Tab) throws -> (window: String, terminal: String) {
            try check("window " + tab.title + " @" + tab.folder + (tab.command.map { " $ " + $0 } ?? ""))
            typed.append(tab.command)
            windows += 1
            return ("w\(windows)", started(tab))
        }
        func newTab(_ tab: RestorePlan.Tab, in window: String) throws -> String {
            if goneWindows.contains(window) { throw RestoreError.windowGone }
            try check("tab " + tab.title + " in " + window)
            typed.append(tab.command)
            return started(tab)
        }
        func selectTab(_ index: Int, in window: String) throws { calls.append("select \(index) in " + window) }
        func liveConversations() throws -> [String: String] {
            if liveReadFails { throw RestoreError.couldNotCheck }
            if liveReadNotSentOnce { liveReadNotSentOnce = false; throw RestoreError.notSent }
            return live
        }
    }

    @MainActor
    static func restoreTests() async throws {
        let tab = { (title: String, id: String?) in
            RestorePlan.Tab(title: title, folder: "/" + title, command: id.map { "'claude' --resume '\($0)'" },
                            conversation: id.map { .init(provider: .claude, id: $0, cwd: "/" + title, paused: true) })
        }
        let plan = RestorePlan(windows: [.init(tabs: [tab("mobile", "c1"), tab("code", nil), tab("docs", "c2")], selectedTab: 1),
                                         .init(tabs: [tab("notes", nil)], selectedTab: nil)], skipped: [])
        var saves: [RestoreRecord] = []
        func run(_ record: RestoreRecord, _ ghostty: FakeGhostty) throws -> RestoreRecord {
            try RestoreRunner.run(record: record, ghostty: ghostty, save: { saves.append($0) }, verifyFor: 0, now: { 5000 },
                                  sleep: { _ in ghostty.duringSleep() })
        }
        // A full run: windows and tabs in order, the saved tab selected, each
        // create recorded as requested before it was sent, and each
        // conversation counted only once it's seen running in its own tab.
        let fresh = RestoreRecord(snapshot: 1000, plan: plan, now: 2000)
        let ghostty = FakeGhostty()
        let done = try run(fresh, ghostty)
        precondition(ghostty.calls == ["window mobile @/mobile $ 'claude' --resume 'c1'", "tab code in w1", "tab docs in w1",
                                       "select 1 in w1", "window notes @/notes"], "\(ghostty.calls)")
        precondition(done.finished && done.items.allSatisfy { $0.state == .created } && done.finishedAt == 5000)
        precondition(done.items[0].windowID == "w1" && done.items[2].windowID == "w1" && done.items[2].terminalID == "t3")
        precondition(saves.contains { $0.items[0].state == .requested && $0.items[0].terminalID == nil })
        precondition(saves.contains { $0.items[0].state == .opened }, "Opened before it was confirmed")
        // One saved tab's own Restore: that tab alone, the rest left pending; Restore All
        // after it opens the rest and never that one again.
        do {
            let one = FakeGhostty()
            let first = try RestoreRunner.run(record: fresh, ghostty: one, save: { _ in }, verifyFor: 0, now: { 5000 }, sleep: { _ in }, only: 2)
            precondition(one.calls == ["window docs @/docs $ 'claude' --resume 'c2'"], "\(one.calls)")
            precondition(first.items[2].state == .created && [0, 1, 3].allSatisfy { first.items[$0].state == .pending } && !first.finished)
            let rest = try RestoreRunner.run(record: first, ghostty: one, save: { _ in }, verifyFor: 0, now: { 5000 }, sleep: { _ in })
            precondition(rest.finished && one.calls.filter { $0.contains("'c2'") || $0.contains("docs") }.count == 1, "\(one.calls)")
            precondition(one.calls.contains("tab mobile in w1") && one.calls.contains("tab code in w1"), "The rest join its window: \(one.calls)")
        }
        // Ghostty doesn't confirm the second tab: it is uncertain, Restore
        // stops, nothing after it is sent, and a re-run sends nothing.
        let failing = FakeGhostty(); failing.failAt = 1
        let stopped = try run(fresh, failing)
        precondition(failing.calls == ["window mobile @/mobile $ 'claude' --resume 'c1'", "tab code in w1"])
        precondition(stopped.stopped && stopped.items[1].state == .uncertain && stopped.items[2].state == .pending)
        precondition(stopped.uncertainTitles == ["code"])
        let again = FakeGhostty()
        let rerun = try run(stopped, again); precondition(rerun.stopped && again.calls.isEmpty)
        // Continue after a stop: the unconfirmed tab is never sent again; the rest opens.
        let continued = FakeGhostty()
        let rest = try run(RestoreRunner.acceptUncertain(stopped), continued)
        // (The saved tab was the unconfirmed one, so nothing is selected.)
        precondition(continued.calls == ["tab docs in w1", "window notes @/notes"] && rest.finished, "\(continued.calls)")
        precondition(rest.items[1].state == .check && rest.items[1].note != nil)
        // Intermission quit mid-create: an item left "requested" is never re-sent.
        var interrupted = fresh
        interrupted.items[0].state = .created; interrupted.items[0].windowID = "w9"
        interrupted.items[1].state = .requested
        let resumed = FakeGhostty()
        let afterQuit = try run(interrupted, resumed)
        precondition(resumed.calls.isEmpty && afterQuit.items[1].state == .uncertain && afterQuit.stopped)
        // Carrying on in the stored window; if that window was closed since,
        // the rest of its tabs go in a new one (nothing was created).
        var partial = fresh
        partial.items[0].state = .created; partial.items[0].windowID = "w9"
        let carry = FakeGhostty()
        let carried = try run(partial, carry); precondition(carried.finished)
        precondition(carry.calls == ["tab code in w9", "tab docs in w9", "window notes @/notes"], "\(carry.calls)")
        let closed = FakeGhostty(); closed.goneWindows = ["w9"]
        let reopened = try run(partial, closed); precondition(reopened.finished)
        precondition(closed.calls == ["window code @/code", "tab docs in w1", "select 0 in w1", "window notes @/notes"], "\(closed.calls)")
        // Re-running a finished record sends nothing.
        let finished = FakeGhostty()
        let rerunDone = try run(done, finished); precondition(rerunDone.finished && finished.calls.isEmpty)
        // Ghostty quit before a create was sent: back to pending, nothing sent.
        let gone = FakeGhostty(); gone.notRunningAt = 2
        var notSent: RestoreError?
        do { _ = try run(fresh, gone) } catch let error as RestoreError { notSent = error }
        precondition(notSent == .notSent && gone.calls.count == 2)
        precondition(saves.last?.items[2].state == .pending && saves.last?.stopped == false)
        // A single false "Ghostty isn't running", at the check or at a send, while
        // Ghostty was up. Every tab still comes back, once.
        let flicker = FakeGhostty(); flicker.notRunningOnceAt = 1; flicker.liveReadNotSentOnce = true
        let flickered = try run(fresh, flicker)
        precondition(flickered.finished && flicker.calls.filter { !$0.hasPrefix("select") }.count == fresh.items.count,
                     "Every tab restored, none twice: \(flicker.calls)")
        precondition(GhosttyRunning.check(listed: { false }, process: { true }), "The process table overrules a blank app list")
        precondition(GhosttyRunning.check(listed: { true }, process: { false }))
        precondition(!GhosttyRunning.check(listed: { false }, process: { false }), "Both agree: not running")
        // A retry never opens a conversation that was opened meanwhile, and never
        // crosses to another Ghostty run.
        do {
            let opened = FakeGhostty(); opened.notRunningOnceAt = 0
            let conversationTab = fresh.items.firstIndex { fresh.plan.windows[$0.window].tabs[$0.tab].conversation != nil }!
            let first = fresh.items[conversationTab]
            let conversationID = fresh.plan.windows[first.window].tabs[first.tab].conversation!.id
            precondition(conversationTab == 0, "The first tab to restore is a conversation (mobile)")
            do {
                opened.duringSleep = { opened.live["manual"] = conversationID; opened.duringSleep = {} }
                let result = try run(fresh, opened)
                precondition(result.items[0].state == .skipped && !opened.live.keys.contains("t1"),
                             "Opened by hand during the wait: not opened again \(opened.calls)")
            }
            let relaunched = FakeGhostty(); relaunched.notRunningOnceAt = 0
            relaunched.duringSleep = { relaunched.launchID = "run-2"; relaunched.duringSleep = {} }
            var stopped: RestoreError?
            do { _ = try run(fresh, relaunched) } catch let error as RestoreError { stopped = error }
            precondition(stopped == .notSent && relaunched.calls.isEmpty, "Another Ghostty run: nothing sent \(relaunched.calls)")
            precondition(saves.last?.items[0].state == .pending)
            // The run is checked right before each create, after every read and save. A
            // relaunch while the check is being re-read, or while the request is being
            // saved, sends nothing; and an unknown run is never taken for the same.
            let slowRead = FakeGhostty(); slowRead.notRunningOnceAt = 0
            slowRead.duringSleep = {
                if !slowRead.liveReadFails { slowRead.liveReadFails = true }
                else { slowRead.launchID = "run-2"; slowRead.liveReadFails = false; slowRead.duringSleep = {} }
            }
            var slowStopped: RestoreError?
            do { _ = try run(fresh, slowRead) } catch let error as RestoreError { slowStopped = error }
            precondition(slowStopped == .notSent && slowRead.calls.isEmpty, "Relaunched during the re-read: nothing sent \(slowRead.calls)")
            let afterSave = FakeGhostty()
            var savesSeen = 0
            do {
                _ = try RestoreRunner.run(record: fresh, ghostty: afterSave, save: { record in
                    saves.append(record)
                    if record.items[0].state == .requested { savesSeen += 1; afterSave.launchID = "run-2" }
                }, verifyFor: 0, now: { 5000 }, sleep: { _ in })
                preconditionFailure("A relaunch during the request's save must stop the restore")
            } catch RestoreError.notSent {}
            precondition(savesSeen == 1 && afterSave.calls.isEmpty, "Relaunched during the save: nothing sent")
            let unknownRun = FakeGhostty(); unknownRun.launchID = nil
            var unknownStopped: RestoreError?
            do { _ = try run(fresh, unknownRun) } catch let error as RestoreError { unknownStopped = error }
            precondition(unknownStopped == .notSent && unknownRun.calls.isEmpty, "No run known: never sent")
            let lateRun = FakeGhostty(); lateRun.launchID = nil
            lateRun.duringSleep = { lateRun.launchID = "run-1"; lateRun.duringSleep = {} }
            let lateResult = try run(fresh, lateRun)
            precondition(lateResult.finished, "Ghostty seen before anything was sent: that run is pinned and used")
            // The creates go to the pinned process itself, by its ID, so they can't
            // reach or launch another Ghostty. A gone process gets nothing; Ghostty is
            // never addressed by name.
            precondition(GhosttyEvents(launch: "77597@1795301605.847671")?.pid == 77597 && GhosttyEvents(launch: "") == nil)
            let ended = Process(); ended.executableURL = URL(fileURLWithPath: "/usr/bin/true"); try ended.run(); ended.waitUntilExit()
            do { _ = try GhosttyEvents(pid: ended.processIdentifier).windowIDs(); preconditionFailure("A gone process can't answer") }
            catch GhosttyEvents.Failure.notDelivered {}
            let scripting = GhosttyScripting()
            let sample = RestorePlan.Tab(title: "t", folder: "/tmp", command: nil, conversation: nil)
            for attempt in [{ _ = try scripting.newWindow(sample) }, { _ = try scripting.newTab(sample, in: "w") }, { try scripting.selectTab(0, in: "w") },
                            { _ = try scripting.newWindow(sample, launch: "\(ended.processIdentifier)@1.2") },
                            { _ = try scripting.newTab(sample, in: "w", launch: "\(ended.processIdentifier)@1.2") }] {
                do { try attempt(); preconditionFailure("must not send") } catch RestoreError.notSent {}
            }
            let byID = GhosttyEvents.element("Gwnd", id: "tab-group-1", of: nil)
            precondition(byID.descriptorType == DescType(typeObjectSpecifier)
                         && byID.forKeyword(AEKeyword(keyAEKeyForm))?.enumCodeValue == OSType(formUniqueID)
                         && byID.forKeyword(AEKeyword(keyAEKeyData))?.stringValue == "tab-group-1")
            precondition(GhosttyEvents(pid: 1).event("Ghst", "NWin").attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr))?.descriptorType
                         == DescType(typeKernelProcessID), "Addressed by process ID, not by name")
            let unreadableMeanwhile = FakeGhostty(); unreadableMeanwhile.notRunningOnceAt = 0
            unreadableMeanwhile.duringSleep = { unreadableMeanwhile.liveReadFails = true }
            do {
                var unchecked: RestoreError?
                do { _ = try run(fresh, unreadableMeanwhile) } catch let error as RestoreError { unchecked = error }
                precondition(unchecked == .couldNotCheck && unreadableMeanwhile.calls.isEmpty, "Can't check again: nothing sent")
            }
        }
        // What's open can't be read before a conversation tab: nothing is sent.
        let unreadable = FakeGhostty(); unreadable.liveReadFails = true
        var unchecked: RestoreError?
        do { _ = try run(fresh, unreadable) } catch let error as RestoreError { unchecked = error }
        precondition(unchecked == .couldNotCheck && unreadable.calls.isEmpty && saves.last?.items[0].state == .pending)
        // Opened meanwhile: rechecked right before its create, then skipped,
        // keeping its place; the selected tab counts only opened tabs.
        let meanwhile = FakeGhostty(); meanwhile.live = ["elsewhere": "c1"]
        let skipping = try run(fresh, meanwhile)
        precondition(meanwhile.calls == ["window code @/code", "tab docs in w1", "select 0 in w1", "window notes @/notes"], "\(meanwhile.calls)")
        precondition(skipping.items[0].state == .skipped && skipping.items[0].note == "Already open in another tab." && skipping.finished)
        // A conversation that never shows up: its tab exists, so it isn't
        // retried; the row says to check it.
        let silent = FakeGhostty(); silent.startsConversations = false
        let unseen = try run(fresh, silent)
        precondition(unseen.finished && unseen.items[0].state == .check && unseen.items[2].state == .check && unseen.items[1].state == .created)
        precondition(unseen.notes["t1"] == "Couldn’t confirm this session started. Check this tab." && silent.calls.count == 5)

        // How a restore's record survives being interrupted, unreadable or dismissed.
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("restore-review-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let id = "aaaaaaaa-0000-4000-8000-000000000000"
        let conversation = WorkspaceSnapshot.Conversation(provider: .claude, id: id, cwd: "/", paused: true)
        let snapshot = WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1000,
            windows: [.init(tabs: [.init(title: "saved", cwd: "/", provider: .claude, conversation: conversation)])])
        let empty = Inventory(running: true, windows: [])
        let live = Inventory(running: true, windows: [.init(id: "live", tabs: [.init(id: "tab", name: "saved",
            terminals: [.init(id: "t", cwd: "/", provider: .claude, sessionID: id)])])])
        let savedPlan = RestorePlan.make(snapshot, openConversations: [], folderExists: { _ in true })
        let savedRecord = RestoreRecord(snapshot: 1000, plan: savedPlan, now: 2000)
        // 1. Tabs closed on purpose stay closed even if Intermission restarts
        // between their closing and Ghostty's quit.
        do {
            let path = base.appendingPathComponent("stable-shrink-restart")
            func shot(_ count: Int, _ time: Double) -> WorkspaceSnapshot {
                WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: time, windows: [.init(tabs: (0..<count).map { .init(title: "tab\($0)", cwd: "/") })])
            }
            var store = WorkspaceSnapshotStore(directory: path)
            _ = try store.observe(shot(5, 1000)); _ = try store.observe(shot(1, 1004)); _ = try store.observe(shot(1, 2000))
            store = WorkspaceSnapshotStore(directory: path)
            _ = try store.observe(nil)
            precondition(store.previousRuns().first?.tabCount == 1)
        }
        // 2a. A saved plan whose conversation is now open opens nothing.
        do {
            let offer = RestoreOffer.candidate(previous: snapshot, record: .found(savedRecord), inventory: live, folderExists: { _ in true }, now: 3000)!
            let ghost = FakeGhostty(); ghost.live = ["t": id]
            let result = try run(offer.record, ghost)
            precondition(ghost.calls.isEmpty && result.items[0].state == .skipped)
        }
        // 4. An unreadable record is a stop with unknown intent: Dismiss only,
        // nothing sent, and the file is kept aside rather than overwritten.
        do {
            let records = RestoreRecords(directory: base.appendingPathComponent("corrupt-record"))
            var requested = savedRecord; requested.items[0].state = .requested
            try records.save(requested)
            try Data("{broken".utf8).write(to: records.directory.appendingPathComponent("1000.json"))
            precondition(records.load(1000) == .unreadable && records.load(999) == .missing)
            let offer = RestoreOffer.candidate(previous: snapshot, record: records.load(1000), inventory: empty, folderExists: { _ in true }, now: 3000)!
            precondition(offer.stopped && !offer.canContinue && offer.message?.contains("can’t tell which of these tabs it already opened") == true)
            let ghost = FakeGhostty()
            _ = try run(offer.record, ghost)
            precondition(ghost.calls.isEmpty)
            let store = WorkspaceSnapshotStore(directory: base.appendingPathComponent("corrupt-workspace"))
            _ = try store.observe(snapshot); _ = try store.observe(nil)
            let controller = RestoreController(workspace: store, records: records, ghostty: ghost, verifyFor: 0)
            controller.refresh(empty)
            precondition(controller.offer?.stopped == true)
            controller.restore()
            precondition(controller.offer?.running == false && ghost.calls.isEmpty)
            controller.dismiss()
            let kept = try FileManager.default.contentsOfDirectory(atPath: records.directory.path)
            precondition(kept.contains { $0.contains("unreadable") } && controller.offer == nil)
            if case .found(let dismissed) = records.load(1000) { precondition(dismissed.dismissed) } else { preconditionFailure("No dismissal saved") }
        }
        // 2b. Reserved before anything is sent: a saved row's Resume for the
        // same conversation is refused while Restore runs, and released after.
        // 3. Restored only once the conversation is seen in its own tab.
        do {
            let pause = PauseCoordinator(directory: base.appendingPathComponent("reserve-operations"))
            pause.receive(PauseSnapshot(surfaceID: id, phase: "paused", activities: [], summary: "", detail: "", name: "saved",
                                        identity: PauseIdentity(provider: .claude, sessionID: id, cwd: "/")))
            let store = WorkspaceSnapshotStore(directory: base.appendingPathComponent("reserve-workspace"))
            _ = try store.observe(snapshot); _ = try store.observe(nil)
            let ghost = FakeGhostty()
            let controller = RestoreController(workspace: store, records: RestoreRecords(directory: base.appendingPathComponent("reserve-records")),
                                               ghostty: ghost, reservations: pause, verifyFor: 0)
            controller.refresh(empty)
            controller.restore()
            precondition(pause.reserved == [id], "Reserved at the moment of sending")
            pause.run("resume", surface: id, name: "saved")
            precondition(pause.preflightErrors[id] == "Restore All is opening this session." && !pause.busy.contains(id))
            for _ in 0..<200 where controller.offer?.running == true { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(controller.offer == nil && pause.reserved.isEmpty && ghost.calls.count == 1)
            // A conversation that never started stays a note until it's seen.
            let silentStore = WorkspaceSnapshotStore(directory: base.appendingPathComponent("silent-workspace"))
            _ = try silentStore.observe(snapshot); _ = try silentStore.observe(nil)
            let silentGhost = FakeGhostty(); silentGhost.startsConversations = false
            let silentRecords = RestoreRecords(directory: base.appendingPathComponent("silent-records"))
            let quiet = RestoreController(workspace: silentStore, records: silentRecords, ghostty: silentGhost, reservations: pause, verifyFor: 0)
            quiet.refresh(empty)
            quiet.restore()
            for _ in 0..<200 where quiet.offer?.running == true { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(quiet.notes["t1"]?.contains("Couldn’t confirm") == true)
            quiet.refresh(Inventory(running: true, windows: [.init(id: "w1", tabs: [.init(id: "x", name: "saved",
                terminals: [.init(id: "t1", cwd: "/", provider: .claude, sessionID: id)])])]))
            precondition(quiet.notes.isEmpty || quiet.notes["t1"] == nil)
            if case .found(let resolved) = silentRecords.load(1000) { precondition(resolved.items[0].state == .created) } else { preconditionFailure() }
        }
        // 5. Ghostty closed before anything was sent: Open Ghostty is offered,
        // and Restore works again once Ghostty is running.
        do {
            let store = WorkspaceSnapshotStore(directory: base.appendingPathComponent("not-sent-workspace"))
            _ = try store.observe(snapshot); _ = try store.observe(nil)
            // A closed Ghostty is asked a few times before the restore stops.
            let savedEvery = RestoreRunner.checkEvery
            RestoreRunner.checkEvery = 0.01
            defer { RestoreRunner.checkEvery = savedEvery }
            let ghost = FakeGhostty(); ghost.notRunningAt = 0
            let controller = RestoreController(workspace: store, records: RestoreRecords(directory: base.appendingPathComponent("not-sent-records")),
                                               ghostty: ghost, verifyFor: 0)
            controller.refresh(empty); controller.restore()
            for _ in 0..<200 where controller.offer?.running == true { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(controller.offer?.stopped == false && controller.offer?.message == RestoreError.notSent.errorDescription)
            controller.refresh(Inventory(running: false, windows: []))
            precondition(controller.offer?.ghosttyClosed == true && !controller.offer!.stopped)
            ghost.notRunningAt = nil
            controller.refresh(empty)
            precondition(controller.offer?.ghosttyClosed == false)
            controller.restore()
            for _ in 0..<200 where controller.offer?.running == true { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.calls.count == 1 && controller.offer == nil)
        }
        // With Ghostty closed, Resume All is one click — it opens Ghostty, then resumes
        // once a read sees it running; once only, within a minute, and nothing before
        // Ghostty answers.
        do {
            let store = WorkspaceSnapshotStore(directory: base.appendingPathComponent("launch-workspace"))
            _ = try store.observe(snapshot); _ = try store.observe(nil)
            let ghost = FakeGhostty()
            let controller = RestoreController(workspace: store, records: RestoreRecords(directory: base.appendingPathComponent("launch-records")),
                                               ghostty: ghost, verifyFor: 0)
            var launches = 0
            controller.launch = { launches += 1 }
            let closed = Inventory(running: false, windows: [])
            controller.refresh(closed)
            precondition(controller.offer?.ghosttyClosed == true)
            controller.openGhosttyAndResume(.autosaved, now: 100)
            controller.openGhosttyAndResume(.autosaved, now: 101)
            precondition(launches == 1 && controller.resumeAfterLaunch?.source == .autosaved, "One launch for a double click")
            // The row says it's opening Ghostty while it waits.
            precondition(controller.offers.first?.launching == true && controller.offers.first?.launchFailed == false)
            controller.ghosttyRead(closed, now: 110)
            precondition(ghost.calls.isEmpty && controller.resumeAfterLaunch != nil, "Nothing until Ghostty answers")
            controller.ghosttyRead(empty, now: 120)
            precondition(controller.resumeAfterLaunch == nil)
            for _ in 0..<200 where controller.offer?.running == true { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.calls.count == 1 && controller.offer == nil, "Resumed once, after Ghostty was running")
            controller.ghosttyRead(empty, now: 130)
            precondition(ghost.calls.count == 1, "Never twice")
            // Ghostty that never comes up: the wait lapses and nothing is sent later.
            let lateStore = WorkspaceSnapshotStore(directory: base.appendingPathComponent("launch-late-workspace"))
            _ = try lateStore.observe(snapshot); _ = try lateStore.observe(nil)
            let lateGhost = FakeGhostty()
            let late = RestoreController(workspace: lateStore, records: RestoreRecords(directory: base.appendingPathComponent("launch-late-records")),
                                         ghostty: lateGhost, verifyFor: 0)
            late.launch = {}
            late.refresh(closed)
            late.openGhosttyAndResume(.autosaved, now: 100)
            late.ghosttyRead(closed, now: 100 + RestoreController.launchWait + 1)
            // Gave up: the row says so, until the next click.
            precondition(late.offers.first?.launching == false && late.offers.first?.message == RestoreOffer.launchFailedNote)
            late.ghosttyRead(empty, now: 100 + RestoreController.launchWait + 2)
            precondition(late.resumeAfterLaunch == nil && lateGhost.calls.isEmpty)
            late.refresh(closed)
            late.openGhosttyAndResume(.autosaved, now: 500)
            precondition(late.offers.first?.launching == true && late.offers.first?.message == nil, "A new click clears it")
        }
        print("PASS: with Ghostty closed, Resume All opens it and resumes once it’s running, once, within a minute")

        // What a restore holds while it is unresolved, and when it lets go.
        func archived(_ label: String) throws -> WorkspaceSnapshotStore {
            let store = WorkspaceSnapshotStore(directory: base.appendingPathComponent(label))
            _ = try store.observe(snapshot); _ = try store.observe(nil)
            return store
        }
        func savedPause(_ label: String) -> PauseCoordinator {
            let coordinator = PauseCoordinator(directory: base.appendingPathComponent(label))
            coordinator.receive(PauseSnapshot(surfaceID: id, phase: "paused", activities: [], summary: "", detail: "", name: "saved",
                identity: PauseIdentity(provider: .claude, sessionID: id, cwd: "/")))
            return coordinator
        }
        // 1. Saving fails after a tab was created: the create is never sent
        // again, the conversation stays reserved, and Restore is stopped.
        do {
            let records = RestoreRecords(directory: base.appendingPathComponent("save-failure-records"))
            let coordinator = savedPause("save-failure-pause")
            let file = records.directory.appendingPathComponent("1000.json")
            let backup = records.directory.appendingPathComponent("requested-backup.json")
            final class FailingSave: GhosttyCreating {
                var creates = 0
                var firstCreate: () throws -> Void = {}
                func newWindow(_ tab: RestorePlan.Tab) throws -> (window: String, terminal: String) {
                    creates += 1
                    if creates == 1 { try firstCreate() }
                    return ("w\(creates)", "t\(creates)")
                }
                func newTab(_ tab: RestorePlan.Tab, in window: String) throws -> String { preconditionFailure("unexpected") }
                func selectTab(_ index: Int, in window: String) throws {}
                func liveConversations() throws -> [String: String] { [:] }
                func openTabs() throws -> Inventory { var none = Inventory(running: true, windows: []); none.unresolvedTerminals = []; return none }
            }
            let ghost = FailingSave()
            ghost.firstCreate = {
                try FileManager.default.moveItem(at: file, to: backup)
                try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            }
            let controller = RestoreController(workspace: try archived("save-failure-workspace"), records: records, ghostty: ghost,
                                               reservations: coordinator, verifyFor: 0)
            controller.refresh(empty); controller.restore()
            for _ in 0..<200 where controller.offer?.running == true { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.creates == 1 && controller.offer?.stopped == true && coordinator.reserved.contains(id))
            try FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: backup, to: file)
            controller.restore()
            for _ in 0..<200 where controller.offer?.running == true { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.creates == 1 && controller.offer?.stopped == true)
            // Once the record reads again, the menu names the tab to check.
            controller.refresh(empty)
            precondition(ghost.creates == 1 && controller.offer?.stopped == true && controller.offer?.message?.contains("“saved”") == true
                && coordinator.reserved.contains(id))
        }
        // A save that fails before the send leaves nothing sent: it can be retried.
        do {
            let records = RestoreRecords(directory: base.appendingPathComponent("pre-send-records"))
            let ghost = FakeGhostty()
            var failing = true
            let result = try? RestoreRunner.run(record: savedRecord, ghostty: ghost, save: { record in
                if failing { throw CocoaError(.fileWriteNoPermission) }
                try records.save(record)
            }, verifyFor: 0, sleep: { _ in })
            precondition(result == nil && ghost.calls.isEmpty && records.load(1000) == .missing)
            failing = false
            let retried = try RestoreRunner.run(record: savedRecord, ghostty: ghost, save: records.save, verifyFor: 0, sleep: { _ in })
            precondition(retried.finished && ghost.calls.count == 1)
        }
        // 2a. A record left requested by a restart is a stop, reserved at once.
        do {
            let records = RestoreRecords(directory: base.appendingPathComponent("restart-requested-records"))
            var requested = savedRecord; requested.items[0].state = .requested
            try records.save(requested)
            let coordinator = savedPause("restart-requested-pause")
            let controller = RestoreController(workspace: try archived("restart-requested-workspace"), records: records,
                                               ghostty: FakeGhostty(), reservations: coordinator, verifyFor: 0)
            controller.refresh(empty)
            precondition(coordinator.reserved.contains(id) && controller.offer?.stopped == true && controller.offer?.canContinue == true)
        }
        // A restart after a tab opened but before its conversation was seen: still
        // reserved at once, and confirmed from a fresh read.
        do {
            let records = RestoreRecords(directory: base.appendingPathComponent("restart-opened-records"))
            var opened = savedRecord
            opened.items[0].state = .opened; opened.items[0].terminalID = "t7"; opened.items[0].windowID = "w7"
            try records.save(opened)
            let coordinator = savedPause("restart-opened-pause")
            let controller = RestoreController(workspace: try archived("restart-opened-workspace"), records: records,
                                               ghostty: FakeGhostty(), reservations: coordinator, verifyFor: 0)
            controller.refresh(empty)
            precondition(coordinator.reserved.contains(id), "Sent but unconfirmed stays reserved after a restart")
            controller.refresh(Inventory(running: true, windows: [.init(id: "w7", tabs: [.init(id: "x", name: "saved",
                terminals: [.init(id: "t7", cwd: "/", provider: .claude, sessionID: id)])])]))
            precondition(!coordinator.reserved.contains(id) && controller.offer == nil)
            if case .found(let seen) = records.load(1000) { precondition(seen.items[0].state == .created) } else { preconditionFailure() }
        }
        // Continue on a stop whose only tab was requested: the offer ends and
        // so does the reservation.
        do {
            let records = RestoreRecords(directory: base.appendingPathComponent("continue-release-records"))
            var requested = savedRecord; requested.items[0].state = .requested
            try records.save(requested)
            let coordinator = savedPause("continue-release-pause")
            let ghost = FakeGhostty()
            let controller = RestoreController(workspace: try archived("continue-release-workspace"), records: records,
                                               ghostty: ghost, reservations: coordinator, verifyFor: 0)
            controller.refresh(empty)
            precondition(coordinator.reserved.contains(id))
            controller.continueAfterStop()
            controller.refresh(empty)
            precondition(controller.offer == nil && !coordinator.reserved.contains(id) && ghost.calls.isEmpty)
        }
        // Dismissing an unreadable record releases what it held, and never
        // another operation's reservation.
        do {
            let records = RestoreRecords(directory: base.appendingPathComponent("unreadable-release-records"))
            try records.save(savedRecord)
            try Data("{broken".utf8).write(to: records.directory.appendingPathComponent("1000.json"))
            let coordinator = savedPause("unreadable-release-pause")
            precondition(coordinator.reserve(["someone-else"]).isEmpty)
            let controller = RestoreController(workspace: try archived("unreadable-release-workspace"), records: records,
                                               ghostty: FakeGhostty(), reservations: coordinator, verifyFor: 0)
            controller.refresh(empty)
            precondition(coordinator.reserved == [id, "someone-else"], "Unknown intent holds every conversation in the plan")
            controller.dismiss()
            controller.refresh(empty)
            precondition(controller.offer == nil && coordinator.reserved == ["someone-else"])
        }
        // 2b. A pause that has started but not yet identified its conversation
        // still blocks Restore from reserving it.
        do {
            let coordinator = PauseCoordinator(directory: base.appendingPathComponent("busy-placeholder"),
                helperURL: base.appendingPathComponent("no-helper"), interpreter: URL(fileURLWithPath: "/usr/bin/false"))
            coordinator.run("prepare", surface: "surface", name: "saved", expectedSessionID: id)
            precondition(coordinator.busy.contains("surface") && coordinator.reserve([id]) == [id] && !coordinator.reserved.contains(id))
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        // 3. Ghostty lists a Claude tab whose conversation couldn't be read:
        // Restore doesn't open anything.
        do {
            var incomplete = Inventory(running: true, windows: [.init(id: "w", tabs: [.init(id: "x", name: "x",
                terminals: [.init(id: "t9", cwd: "/", provider: .claude)])])])
            incomplete.claudeIdentityComplete = false
            var threw = false
            do { _ = try GhosttyScripting.conversations(in: incomplete) } catch { threw = true }
            precondition(threw && RestoreError.couldNotCheck.errorDescription == "Couldn’t check which sessions are open; try again.")
            incomplete.claudeIdentityComplete = true
            let liveRead = try GhosttyScripting.conversations(in: live); precondition(liveRead == ["t": id])
            let blind = FakeGhostty(); blind.liveReadFails = true
            var stoppedBy: RestoreError?
            do { _ = try run(savedRecord, blind) } catch let error as RestoreError { stoppedBy = error }
            precondition(stoppedBy == .couldNotCheck && blind.calls.isEmpty)
            // After a Mac restart: a tab this restore just opened, its Claude still
            // starting, doesn't block the check; any other unknown Claude tab still
            // does.
            let started = try GhosttyScripting.conversations(in: incomplete, starting: ["t9"])
            precondition(started.isEmpty)
            incomplete.claudeIdentityComplete = false
            var stillThrew = false
            do { _ = try GhosttyScripting.conversations(in: incomplete, starting: ["other"]) } catch { stillThrew = true }
            precondition(stillThrew)
            // A read that fails at first and then works is tried again, not given up on.
            final class SlowStart: FakeGhostty {
                var failures = 3
                override func liveConversations() throws -> [String: String] {
                    if failures > 0 { failures -= 1; throw RestoreError.couldNotCheck }
                    return try super.liveConversations()
                }
            }
            let slow = SlowStart()
            _ = try run(savedRecord, slow)
            precondition(slow.failures == 0 && !slow.calls.isEmpty, "Retried, then restored")
        }
        // 4. "Closed at" is when the run was last seen, not when it last changed.
        do {
            let workspace = WorkspaceSnapshotStore(directory: base.appendingPathComponent("closed-time"))
            _ = try workspace.observe(snapshot)
            var stable = snapshot; stable.capturedAt = 2000
            _ = try workspace.observe(stable); _ = try workspace.observe(nil)
            let filed = workspace.previousRuns()[0]
            precondition(filed.capturedAt == 1000 && filed.endedAt == 2000)
            let shown = RestoreOffer(snapshot: filed, record: savedRecord)
            precondition(shown.summary.contains(RestoreOffer.when(2000)))
        }

        // The offer's words and its rules.
        let now = Date().timeIntervalSince1970
        precondition(RestoreOffer.day(now).hasPrefix("Today at ") && RestoreOffer.day(now - 86400).hasPrefix("Yesterday at "))
        precondition(RestoreOffer.when(now).hasPrefix("at ") && RestoreOffer.when(now - 86400).hasPrefix("yesterday at ")
            && !RestoreOffer.when(now - 5 * 86400).contains("yesterday") && RestoreOffer.when(now - 5 * 86400).contains(" at "))
        let twoTabs = WorkspaceSnapshot(capturedAt: now, windows: [.init(tabs: [
            .init(title: "mobile", cwd: "/", provider: .claude, conversation: .init(provider: .claude, id: id, cwd: "/", paused: false)),
            .init(title: "code", cwd: "/")])])
        precondition(RestoreOffer.candidate(previous: nil, record: .missing, inventory: live, now: 0) == nil)
        precondition(RestoreOffer.candidate(previous: twoTabs, record: .missing, inventory: nil, now: 0) == nil)
        // Its only conversation is open again: restoring would bring nothing back, so
        // nothing is offered.
        precondition(RestoreOffer.candidate(previous: twoTabs, record: .missing, inventory: live, folderExists: { _ in true }, now: 0) == nil)
        let full = RestoreOffer.candidate(previous: twoTabs, record: .missing, inventory: empty, folderExists: { _ in true }, now: 0)!
        precondition(full.title == "Autosaved" && full.summary.hasPrefix("Today at ")
            && full.summary.hasSuffix(" · 2 tabs"), full.summary)
        let plainOnly = WorkspaceSnapshot(capturedAt: now, windows: [.init(tabs: [.init(title: "code", cwd: "/")])])
        let offer = RestoreOffer.candidate(previous: plainOnly, record: .missing, inventory: live, folderExists: { _ in true }, now: 0)!
        precondition(offer.plan.tabCount == 1 && offer.summary.hasSuffix(" · 1 tab"), "A save of plain tabs only is still offered")
        var dismissed = offer.record; dismissed.dismissed = true
        precondition(RestoreOffer.candidate(previous: twoTabs, record: .found(dismissed), inventory: live, now: 0) == nil)
        // Finished: not offered while its sessions are open; once one closes, it can come
        // back.
        var twoDone = RestoreRecord(snapshot: now, plan: RestorePlan.make(twoTabs, openConversations: [], folderExists: { _ in true }), now: 0)
        for index in twoDone.items.indices { twoDone.items[index].state = .created }
        precondition(RestoreOffer.candidate(previous: twoTabs, record: .found(twoDone), inventory: live, now: 0) == nil)
        precondition(RestoreOffer.candidate(previous: twoTabs, record: .found(twoDone), inventory: empty, now: 0)?.canRestore(twoTabs.windows[0].tabs[0]) == true)
        precondition(RestoreOffer.candidate(previous: twoTabs, record: .found(twoDone), inventory: empty, now: 0)?.canRestore(twoTabs.windows[0].tabs[1]) == false,
                     "A plain shell never comes back twice")
        // A set's restore that left a tab to check: listed, nothing to restore, and its
        // reason doesn't claim the tabs are open.
        var checked = twoDone; checked.items[0].state = .check
        let unsure = RestoreOffer.candidate(previous: twoTabs, record: .found(checked), inventory: empty, source: .saved, now: 0)
        precondition(unsure?.nothingToRestore == true && unsure?.nothingToRestoreReason != "All of these tabs are open")
        let allBack = RestoreOffer.candidate(previous: twoTabs, record: .found(twoDone), inventory: live, source: .saved, now: 0)
        precondition(allBack?.nothingToRestore == true && allBack?.nothingToRestoreReason == "All of these tabs are open")
        let named = RestoreOffer(snapshot: twoTabs, record: stopped)
        precondition(named.canContinue && named.message?.contains("“code”") == true)
        print("PASS: Restore reserves its conversations, rechecks before each create, confirms each conversation, never repeats an unconfirmed create, and recovers when Ghostty was closed")
    }

    // Pause All: one slot, saved before anything is paused, kept apart from the
    // autosave, and never "safe to quit" unless it is. One click, no name.
    @MainActor
    static func saveWorkspaceTests() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("save-workspace-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let c1 = "11111111-0000-4000-8000-000000000001", c2 = "22222222-0000-4000-8000-000000000002"
        func shot(launch: TimeInterval?, at time: TimeInterval, cwd: String = "/") -> WorkspaceSnapshot {
            WorkspaceSnapshot(ghosttyLaunchedAt: launch, capturedAt: time, windows: [.init(tabs: [
                .init(title: "✳ mobile", cwd: cwd, provider: .claude, conversation: .init(provider: .claude, id: c1, cwd: "/", paused: false)),
                .init(title: "billing", cwd: "/", provider: .claude, conversation: .init(provider: .claude, id: c2, cwd: "/", paused: false)),
                .init(title: "~/code", cwd: "/")])])
        }
        // The same sessions plus one more tab: a different set of tabs.
        func other(launch: TimeInterval?, at time: TimeInterval) -> WorkspaceSnapshot {
            var snapshot = shot(launch: launch, at: time, cwd: "/elsewhere")
            snapshot.windows[0].tabs.append(.init(title: "new", cwd: "/new"))
            return snapshot
        }
        func paused(_ id: String) -> PauseSnapshot {
            PauseSnapshot(surfaceID: id, phase: "paused", activities: [], summary: "", detail: "", name: "x",
                          identity: PauseIdentity(provider: .claude, sessionID: id, cwd: "/"))
        }

        // The save's name on disk is the date and time.
        let noon = Date(timeIntervalSince1970: 1794998520) // Nov 18 2026, 10:42 AM UTC
        let fixedName = WorkspaceSaver.defaultName(noon, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!)
        precondition(fixedName == "Nov 18 at 10:42 AM", fixedName)
        let store = SavedWorkspaceStore(directory: base.appendingPathComponent("slot"))
        let saver = WorkspaceSaver(store: store)
        let stamp = WorkspaceSaver.defaultName(noon)

        // Saved, durably, before the pauses start; the pause outcomes are
        // written back once they finish.
        var pauseStarted = false
        var finishPauses: (@MainActor () -> Void)?
        saver.save(snapshot: shot(launch: 100, at: 1000), now: noon, pauseAll: { done in
            precondition(store.current?.name == stamp, "Saved before anything was paused")
            precondition(store.current?.snapshot.conversations.allSatisfy { !$0.paused } == true)
            pauseStarted = true; finishPauses = done
            return 2
        }, operations: { ["s1": paused(c1)] })
        precondition(pauseStarted && saver.phase == .pausing(name: stamp, total: 2))
        precondition(WorkspaceSaver.status(saver.phase!, stillRunning: ["mobile", "billing"], remaining: 2, autosaveFailing: false)
            == "Saving 1 of 2…")
        // A second click while it works does nothing.
        saver.save(snapshot: shot(launch: 100, at: 1050), now: noon, pauseAll: { _ in preconditionFailure("No second Pause All") }, operations: { [:] })
        finishPauses?()
        precondition(saver.phase == .done(name: stamp, launch: 100))
        let recorded = store.current!.snapshot.conversations
        precondition(recorded.first { $0.id == c1 }?.paused == true && recorded.first { $0.id == c2 }?.paused == false,
                     "Only the conversation that actually paused is marked paused")

        // What the line says: names whatever is still running, never "safe"
        // while anything runs or the autosave can't be written.
        let done = saver.phase!
        precondition(WorkspaceSaver.status(done, stillRunning: [], remaining: 0, autosaveFailing: false)
            == "Safe to quit Ghostty")
        let partial = WorkspaceSaver.status(done, stillRunning: ["billing"], remaining: 0, autosaveFailing: false)
        precondition(partial == "1 tab didn’t save", partial)
        precondition(!partial.contains("billing"), "No tab names in the banner")
        precondition(WorkspaceSaver.status(done, stillRunning: ["a", "b", "c"], remaining: 0, autosaveFailing: false) == "3 tabs didn’t save")
        // The wording: fragments, outcome first, no full stop.
        precondition(WorkspaceSaver.status(done, stillRunning: nil, remaining: 0, autosaveFailing: false) == "Not safe to quit: can’t reach Ghostty")
        precondition(WorkspaceSaver.status(.pausing(name: "x", total: 5), stillRunning: [], remaining: 4, autosaveFailing: false) == "Saving 2 of 5…")
        precondition(!WorkspaceSaver.isSafe(done, stillRunning: ["billing"], autosaveFailing: false))
        let failing = WorkspaceSaver.status(done, stillRunning: [], remaining: 0, autosaveFailing: true)
        precondition(failing == "Not safe to quit: autosave isn’t working")
        precondition(!WorkspaceSaver.isSafe(done, stillRunning: [], autosaveFailing: true))
        precondition(WorkspaceSaver.isSafe(done, stillRunning: [], autosaveFailing: false))
        precondition(!WorkspaceSaver.isSafe(.pausing(name: "x", total: 1), stillRunning: [], autosaveFailing: false))
        // Still running = any tab with Claude or Codex open now; plain shells
        // and paused tabs don't count.
        let running = WorkspaceSaver.runningAgents(Inventory(running: true, windows: [.init(id: "w", tabs: [
            .init(id: "1", name: "✳ mobile", terminals: [.init(id: "t1", cwd: "/", provider: .claude, sessionID: c1)]),
            .init(id: "2", name: "api | work", terminals: [.init(id: "t2", cwd: "/", provider: .codex)]),
            .init(id: "3", name: "~/code", terminals: [.init(id: "t3", cwd: "/")])])]))
        precondition(running == ["mobile", "api | work (Codex)"], "\(running)")
        // After a real Save Workspace each paused tab keeps its named row with Paused
        // and Resume (its retained shell), and nothing reads as running.
        for running in [Set<String>(), ["billing"]] {
            let (after, operations) = savedWorkspaceFixture(stillRunning: running)
            let afterPause = PauseCoordinator(directory: base.appendingPathComponent("after-save-\(running.count)"))
            for operation in operations.values { afterPause.receive(operation) }
            let model = SessionPanelModel()
            model.update(after, operations: afterPause.operations, reset: true)
            let names = model.openSessions.map { SessionPanelRow.displayName($0, operation: $0.operationID.flatMap { afterPause.operations[$0] }) }
            // Each row is named as its Ghostty tab is now, the shell's title; what it
            // held goes on the second line.
            let expected = ["mobile", "billing", "intermission"].map { running.contains($0) ? $0 : "~/" + $0 } + ["~/code"]
            precondition(names == expected, "\(names)")
            let lines = model.openSessions.map { session in
                let operation = session.operationID.flatMap { afterPause.operations[$0] }
                return SessionPanelRow.secondLine(session, operation: operation, name: SessionPanelRow.displayName(session, operation: operation),
                                                  paused: SessionRowPresentation(session: session, operation: operation).status == .paused)
            }
            precondition(lines[0] == "mobile · saved" && lines[2] == "intermission · saved", "\(lines)")
            precondition(lines[1] == (running.isEmpty ? "billing · saved" : "~/projects/billing"), "\(lines)")
            // The save lists them as they were before the pause.
            let saved = WorkspaceSnapshot.capture(after, operations: afterPause.operations, ghosttyLaunchedAt: 1, now: Date().timeIntervalSince1970)!
            precondition(saved.windows[0].tabs.map(\.title) == ["mobile", "billing", "intermission", "~/code"], "\(saved.windows[0].tabs.map(\.title))")
            precondition(model.savedConversations.isEmpty && model.pausedCount(afterPause.operations) == 3 - running.count)
            for session in model.openSessions where session.operationID != nil {
                let row = SessionRowPresentation(session: session, operation: afterPause.operations[session.operationID!])
                precondition(row.status == .paused && row.action == .resume)
            }
            precondition(WorkspaceSaver.runningAgents(after) == running.sorted())
            // Reopened elsewhere: a paused conversation running in another tab is no
            // longer a saved row.
            do {
                let elsewhere = Inventory(running: true, windows: [.init(id: "w2", tabs: [
                    .init(id: "n1", name: "mobile", terminals: [.init(id: "new-1", cwd: "/", provider: .claude, sessionID: "s-mobile")])])])
                let reopened = SessionPanelModel()
                var moved = afterPause.operations
                for key in moved.keys { moved[key]?.terminalID = "gone-" + key }
                reopened.update(elsewhere, operations: moved, reset: true)
                let savedIDs = reopened.savedConversations.compactMap { $0.operationID.flatMap { moved[$0]?.identity?.sessionID } }
                precondition(!savedIDs.contains("s-mobile") && savedIDs.contains("s-intermission"), "\(savedIDs)")
            }
            // Resume All: the row's Resume on exactly the tabs paused in place.
            precondition(model.openSessions.filter { afterPause.canResume($0) }.count == 3 - running.count)
            precondition(!model.openSessions.contains { afterPause.canResume($0) && afterPause.canPrepare($0, settings: SettingsStore()) })
            // The saved-tabs card's Restore Tabs, the one restore for all of them: on as
            // soon as any tab is saved in place, off while a save or another restore is
            // under way.
            func cardRestores(saving: Bool = false, restoring: Bool = false) -> Bool {
                SessionPanel.canRestoreInPlace(model.sessions, pause: afterPause, saving: saving, restoring: restoring)
            }
            precondition(cardRestores() == (running.count < 3))
            precondition(!cardRestores(saving: true) && !cardRestores(restoring: true))
        }
        // The outcome stays until Ghostty quits or relaunches.
        saver.refresh(ghosttyRunning: true, launch: 100); precondition(saver.phase != nil)
        saver.refresh(ghosttyRunning: true, launch: 500); precondition(saver.phase == nil)
        // "Safe to quit Ghostty" ends with its job: no windows left, or any Resume,
        // Resume All or single Pause; never re-read afterwards.
        do {
            let banner = WorkspaceSaver(store: SavedWorkspaceStore(directory: base.appendingPathComponent("banner-slot")))
            func paused() { banner.save(snapshot: shot(launch: 100, at: 1000), now: noon, pauseAll: { done in done(); return 0 }, operations: { [:] }) }
            paused()
            if case .done = banner.phase {} else { preconditionFailure("\(String(describing: banner.phase))") }
            banner.refresh(ghosttyRunning: true, launch: 100, windows: 2); precondition(banner.phase != nil, "Still the same windows")
            banner.refresh(ghosttyRunning: true, launch: 100, windows: 0); precondition(banner.phase == nil, "Ghostty’s last window closed")
            paused()
            banner.endResult(); precondition(banner.phase == nil, "Resume All ends it")
            // A resume or single Pause from a row ends it through the coordinator.
            paused()
            let rowPause = PauseCoordinator(directory: base.appendingPathComponent("banner-pause"))
            rowPause.onUserAction = { [weak banner] _ in banner?.endResult() }
            rowPause.run("resume", surface: "nothing-here", name: "x")
            precondition(banner.phase == nil, "A row’s Resume ends it")
            paused()
            precondition(rowPause.resumeAll([]) == 0 && banner.phase == nil, "Resume All on the heading ends it")
            // A Pause All under way is never cut short.
            banner.save(snapshot: shot(launch: 100, at: 1000), now: noon, pauseAll: { _ in 1 }, operations: { [:] })
            banner.endResult()
            if case .pausing = banner.phase {} else { preconditionFailure("\(String(describing: banner.phase))") }
        }

        // A second Pause All replaces the slot and keeps the old one aside.
        let later = noon.addingTimeInterval(60)
        saver.save(snapshot: shot(launch: 100, at: 1100), now: later, pauseAll: { done in done(); return 0 }, operations: { [:] })
        precondition(store.current?.savedAt == later.timeIntervalSince1970 && store.current?.snapshot.capturedAt == 1100)
        precondition(saver.phase == .done(name: WorkspaceSaver.defaultName(later), launch: 100))
        let history = try FileManager.default.contentsOfDirectory(atPath: store.historyDirectory.path)
        precondition(history.count == 1 && history[0].hasPrefix("replaced-"))

        // A save that can't be written pauses nothing; nor does an unread workspace.
        let blocked = base.appendingPathComponent("blocked")
        try Data().write(to: blocked)
        let broken = WorkspaceSaver(store: SavedWorkspaceStore(directory: blocked))
        var pausedAnyway = false
        broken.save(snapshot: shot(launch: 100, at: 1000), now: noon, pauseAll: { _ in pausedAnyway = true; return 1 }, operations: { [:] })
        if case .failed(let message) = broken.phase { precondition(message == "Nothing saved: couldn’t write the tabs to disk") }
        else { preconditionFailure("A failed save must say so") }
        precondition(!pausedAnyway)
        broken.save(snapshot: nil, now: noon, pauseAll: { _ in pausedAnyway = true; return 1 }, operations: { [:] })
        precondition(!pausedAnyway && broken.phase != nil)
        // Pause All with nothing to pause finishes at once.
        let coordinator = PauseCoordinator(directory: base.appendingPathComponent("no-targets"))
        var finished = false
        precondition(coordinator.pauseAll([], settings: SettingsStore(), completion: { finished = true }) == 0 && finished)

        // The Restore section: the named save and the autosave, told apart.
        func restoreSetup(_ label: String) throws -> (WorkspaceSnapshotStore, SavedWorkspaceStore) {
            let workspace = WorkspaceSnapshotStore(directory: base.appendingPathComponent(label))
            return (workspace, SavedWorkspaceStore(directory: workspace.directory))
        }
        let empty = Inventory(running: true, windows: [])
        do {
            let (workspace, slot) = try restoreSetup("two-rows")
            var named = SavedWorkspace(name: "before update", savedAt: 1000, snapshot: shot(launch: 100, at: 1000))
            for w in named.snapshot.windows.indices { for t in named.snapshot.windows[w].tabs.indices {
                named.snapshot.windows[w].tabs[t].conversation?.paused = true } }
            try slot.replace(with: named, now: 1000)
            var launch: TimeInterval? = 100
            let ghost = FakeGhostty()
            let controller = RestoreController(workspace: workspace, ghostty: ghost, launchDate: { launch }, verifyFor: 0)
            // In the Ghostty run it was saved in, its paused tabs are right there, as the
            // autosave records them: the set is listed on its own card, nothing for Restore
            // All to open (its tabs are saved in place: the card restores them there).
            let oneWindow = Inventory(running: true, windows: [.init(id: "w", tabs: [
                .init(id: "a", name: "~", terminals: [.init(id: "x0", cwd: "/")])])])
            var inPlace = named.snapshot; inPlace.capturedAt = 1000.5
            _ = try workspace.observe(inPlace)
            controller.refresh(oneWindow)
            precondition(controller.offers.map(\.source) == [.saved])
            // Those tabs closed, the same Ghostty still running: the save is offered.
            _ = try workspace.observe(WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1000.7, windows: [.init(tabs: [.init(title: "~", cwd: "/")])]))
            controller.refresh(oneWindow)
            precondition(controller.savedOffer != nil, "Its tabs are gone: offered in the same run")
            // Pause All, quit, open Ghostty again: one row, the user's save, "Saved
            // today at …"; the autosave of the same tabs isn't offered beside it, though
            // it was written later.
            var autosave = shot(launch: 100, at: 1001)
            autosave.windows[0].tabs[0].title = "~/work/mobile"
            for w in autosave.windows.indices { for t in autosave.windows[w].tabs.indices {
                autosave.windows[w].tabs[t].conversation?.paused = true } }
            _ = try workspace.observe(autosave); _ = try workspace.observe(nil, endedBecause: .processEnded)
            launch = 200
            controller.refresh(empty)
            precondition(controller.offers.map(\.source) == [.saved], "\(controller.offers.map(\.source))")
            let row = controller.savedOffer!
            precondition(row.title == "Saved" && row.autosavedLine.hasPrefix("Saved "), row.autosavedLine)
            precondition(row.summary.hasSuffix(" · 3 tabs"), row.summary)
            // Ghostty opened and closed again with one blank tab: still only that save.
            _ = try workspace.observe(WorkspaceSnapshot(ghosttyLaunchedAt: 200, capturedAt: 1500, windows: [.init(tabs: [.init(title: "~", cwd: "/")])]))
            _ = try workspace.observe(nil, endedBecause: .processEnded)
            launch = 250
            controller.refresh(empty)
            precondition(controller.offers.map(\.source) == [.saved], "Blank run: \(controller.offers.map(\.source))")
            // The tabs, and only for a save the user made, the ones that didn't save.
            precondition(RestoreOffer.counts(tabs: 5, missed: 0) == "5 tabs" && RestoreOffer.counts(tabs: 1, missed: 0) == "1 tab")
            precondition(RestoreOffer.counts(tabs: 6, missed: 1) == "6 tabs · 1 didn’t save")
            precondition(RestoreOffer.counts(tabs: 6, missed: 6) == "6 tabs · 6 didn’t save")
            // The grey line under the counts.
            precondition(RestoreOffer.autosaved("Today at 1:05 AM") == "Autosaved today at 1:05 AM")
            precondition(RestoreOffer.autosaved("Yesterday at 11:40 PM") == "Autosaved yesterday at 11:40 PM")
            precondition(RestoreOffer.autosaved("Nov 21 at 9:00 PM") == "Autosaved Nov 21 at 9:00 PM")
            precondition(RestoreOffer.paused("Today at 1:05 AM") == "Saved today at 1:05 AM")
            precondition(RestoreOffer.headline(saved: true, day: "Today at 1:05 AM") == "Saved today at 1:05 AM")
            precondition(RestoreOffer.headline(saved: false, day: "Nov 21 at 9:00 PM") == "Autosaved Nov 21 at 9:00 PM")
            // A different set of tabs autosaved afterwards (more work, then Ghostty
            // crashed): both rows, the user's save first.
            _ = try workspace.observe(other(launch: 250, at: 3000)); _ = try workspace.observe(nil, endedBecause: .processEnded)
            launch = 300
            controller.refresh(empty)
            precondition(controller.offers.map(\.source) == [.saved, .autosaved] && controller.offer?.snapshot.capturedAt == 3000)
            let shownBoth = SessionPanelModel(); shownBoth.restores = controller.offers
            precondition(shownBoth.shownRestores.map(\.source) == [.saved, .autosaved])
            // Nothing to bring back when all its conversations are open.
            let allOpen = Inventory(running: true, windows: [.init(id: "w", tabs: [
                .init(id: "a", name: "mobile", terminals: [.init(id: "x1", cwd: "/", provider: .claude, sessionID: c1)]),
                .init(id: "b", name: "billing", terminals: [.init(id: "x2", cwd: "/", provider: .claude, sessionID: c2)])])])
            controller.refresh(allOpen)
            // The autosave that would open nothing is hidden; a set you saved stays listed,
            // its Restore All off (a set must never vanish).
            precondition(controller.offers.map(\.source) == [.saved] && controller.savedOffer?.nothingToRestore == true,
                         "\(controller.offers.map(\.source))")
            // Tabs saved and still open, and an older autosave holding the same ones and
            // one more: it must open only the missing one, not a second tab for each.
            for scenario in ["planned", "journal", "closed", "busy", "shared shell", "shared shell, journal",
                             "just saved, then reused", "just saved, unreadable", "joined tab unreadable",
                             "resumed by hand", "unidentified Claude", "joined by hand"] {
                let base = base.appendingPathComponent("overlap-" + scenario)
                let home = NSHomeDirectory()
                let hop = RemoteJoin(command: home + "/.local/bin/hop editor", host: "devbox")
                let prompt = ShellIdentity(pid: 77600, start: "Sun Nov 22 08:00:00 2026", name: "zsh")
                let joined = GhosttyTab(id: "editor", name: "✳ editor on devbox", terminals: [Terminal(id: "t-editor", cwd: home, pid: 14800,
                    tty: "/dev/ttys020", processStart: "Sun Nov 22 08:47:11 2026", remote: hop, remoteAgent: .claude)])
                var (shells, operations) = savedWorkspaceFixture(before: [joined], plainTab: false)
                let pause = PauseCoordinator(directory: base.appendingPathComponent("pause"))
                pause.rejoinCommands = { ["hop"] }
                pause.detacher = { _ in .done(prompt) }
                for operation in operations.values { pause.receive(operation) }
                let before = SessionPanelModel(); before.update(shells, operations: operations, reset: true)
                pause.pauseRemote(before.openSessions[0])
                for _ in 0..<300 where !pause.detaching.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
                // As Ghostty now reports it: four tabs, each at its shell's prompt.
                var tabs = shells.windows[0].tabs
                tabs[0] = GhosttyTab(id: "editor", name: "~", terminals: [Terminal(id: "t-editor", cwd: home, pid: prompt.pid, tty: "/dev/ttys020",
                                                                                  processStart: prompt.start, processCommand: "-zsh")])
                shells = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: tabs)])
                let shown = pause.decorateDetached(shells)
                var older = WorkspaceSnapshot.capture(shown, operations: operations, ghosttyLaunchedAt: 100, now: 1000)!
                precondition(older.conversations.count == 3 && older.windows[0].tabs[0].rejoin == hop)
                older.windows[0].tabs.append(.init(title: "older-only", cwd: "/", provider: .claude,
                    conversation: .init(provider: .claude, id: "older-only-id", cwd: "/", paused: false)))
                let workspace = WorkspaceSnapshotStore(directory: base.appendingPathComponent("workspace"))
                _ = try workspace.observe(older); _ = try workspace.observe(nil, endedBecause: .processEnded)
                let ghost = FakeGhostty()
                ghost.open = OpenWindow(id: "w", tabs: 4)
                ghost.shells = shells
                let controller = RestoreController(workspace: workspace, ghostty: ghost, reservations: pause, launchDate: { 200 }, verifyFor: 0)
                let model = SessionPanelModel(); model.update(shown, operations: operations, reset: true)
                precondition(SessionPanel.canRestoreInPlace(model.sessions, pause: pause, saving: false, restoring: false))
                var expected = ["tab older-only in w"]
                switch scenario {
                case "planned":
                    controller.refresh(shown)
                    precondition(controller.offer?.record.toSend.count == 1 && controller.offer?.record.toSend.first?.conversation != nil, "\(String(describing: controller.offer?.plan))")
                    // A conversation saved earlier in the shell editor was then joined
                    // from: the tab is editor's, so Restore Tabs types only the join.
                    do {
                        let co = PauseCoordinator(directory: base.appendingPathComponent("pause"))
                        co.rejoinCommands = { ["hop"] }
                        let same = PauseShell(pid: prompt.pid, tty: "/dev/ttys020", start: prompt.start, command: "-zsh")
                        let earlier = PauseSnapshot(surfaceID: "s-earlier", phase: "paused", activities: [], summary: "", detail: "", name: "earlier",
                            identity: PauseIdentity(provider: .claude, sessionID: "s-earlier", cwd: home), terminalID: "t-editor",
                            pausedAt: 1000, shell: same, exitShell: same)
                        co.receive(earlier)
                        let rows = SessionPanelModel()
                        rows.update(co.decorateDetached(shells), operations: ["s-earlier": earlier], reset: true)
                        let editor = rows.openSessions[0]
                        precondition(co.canRejoin(editor) && !co.canResume(editor) && rows.savedConversations.map(\.operationID) == ["s-earlier"])
                        precondition(co.savedInPlace.joins(in: shells) == [hop.command] && !co.savedInPlace.conversations(in: shells).contains("s-earlier"))
                    }
                case "journal":
                    // Planned before they were saved there: the check before each tab decides.
                    controller.refresh(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [])]))
                    precondition(controller.offer?.record.toSend.count == 5)
                case "closed":
                    // One saved tab was closed since: it comes back, the others don't.
                    tabs.removeLast()
                    ghost.shells = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: tabs)])
                    controller.refresh(ghost.shells.map(pause.decorateDetached))
                    expected = ["tab intermission in w", "tab older-only in w"]
                case "busy":
                    // Something else runs in that tab now: its save has no tab, so it comes back.
                    var other = tabs[3].terminals[0]; other.pid = 99999; other.processCommand = "vim"; other.processStart = "Thu Dec 3 20:00:00 2026"
                    operations["s-intermission"]?.pausedAt = 1
                    pause.receive(operations["s-intermission"]!)
                    tabs[3] = GhosttyTab(id: tabs[3].id, name: "vim", terminals: [other])
                    ghost.shells = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: tabs)])
                    controller.refresh(ghost.shells.map(pause.decorateDetached))
                    expected = ["tab intermission in w", "tab older-only in w"]
                case "shared shell", "shared shell, journal":
                    // Another conversation was run and saved later in intermission's
                    // shell: the shell is the newer one's, and the older, now a
                    // Saved Session with no tab, comes back.
                    var newer = operations["s-intermission"]!
                    newer = PauseSnapshot(surfaceID: "s-newer", phase: newer.phase, activities: [], summary: "", detail: "", name: "newer",
                        identity: PauseIdentity(provider: .claude, sessionID: "s-newer", cwd: home), terminalID: newer.terminalID,
                        pausedAt: newer.pausedAt! + 60, shell: newer.shell, exitShell: newer.exitShell)
                    pause.receive(newer)
                    let rows = SessionPanelModel(); rows.update(shown, operations: pause.operations, reset: true)
                    precondition(rows.openSessions.contains { $0.operationID == "s-newer" } && rows.savedConversations.map(\.operationID) == ["s-intermission"])
                    controller.refresh(scenario == "shared shell" ? shown : Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [])]))
                    precondition(controller.offer?.record.toSend.count == (scenario == "shared shell" ? 2 : 5))
                    expected = ["tab intermission in w", "tab older-only in w"]
                case "just saved, then reused", "just saved, unreadable":
                    // Saved seconds ago, so the menu still shows it in its tab, whatever
                    // is in front: that never decides a restore. It waits until it can tell.
                    var recent = operations["s-intermission"]!
                    recent.pausedAt = Date().timeIntervalSince1970 - 9
                    pause.receive(recent)
                    var other = tabs[3].terminals[0]
                    if scenario.hasSuffix("reused") { other.pid = 99999; other.processCommand = "vim"; other.processStart = "Thu Dec 3 20:00:00 2026" }
                    else { other.pid = nil; other.tty = nil; other.processStart = nil; other.processCommand = nil }
                    tabs[3] = GhosttyTab(id: tabs[3].id, name: "x", terminals: [other])
                    ghost.shells = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: tabs)])
                    precondition(recent.matchesRetainedShell(other) && recent.holdsShell(other) == nil)
                    controller.refresh(ghost.shells.map(pause.decorateDetached))
                    precondition(controller.offer?.record.toSend.count == 2, "Still to send while it can't be told")
                    expected = scenario.hasSuffix("reused") ? ["tab intermission in w", "tab older-only in w"] : []
                case "resumed by hand", "unidentified Claude":
                    // Planned while it was closed; by the check, its own tab runs
                    // Claude again: that conversation, or one not yet known.
                    controller.refresh(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [])]))
                    var claude = tabs[3].terminals[0]
                    claude.provider = .claude; claude.pid = 52000; claude.processCommand = "claude"; claude.processStart = "Thu Dec 3 20:00:00 2026"
                    if scenario == "resumed by hand" { claude.sessionID = "s-intermission" }
                    tabs[3] = GhosttyTab(id: tabs[3].id, name: "✳ intermission", terminals: [claude])
                    ghost.shells = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: tabs)])
                    ghost.shells?.claudeIdentityComplete = scenario == "resumed by hand"
                    if scenario == "unidentified Claude" { expected = [] }
                case "joined by hand":
                    controller.refresh(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [])]))
                    tabs[0] = joined
                    ghost.shells = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: tabs)])
                default:
                    // Its tab is there but can't be read: nothing is opened for it on a guess.
                    tabs[0] = GhosttyTab(id: "editor", name: "~", terminals: [Terminal(id: "t-editor", cwd: home)])
                    ghost.shells = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: tabs)])
                    controller.refresh(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [])]))
                    expected = []
                }
                let every = RestoreRunner.checkEvery
                RestoreRunner.checkEvery = 0.15
                defer { RestoreRunner.checkEvery = every }
                controller.restore(.autosaved)
                for _ in 0..<1000 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
                if expected.isEmpty {
                    precondition(controller.offer?.error == RestoreError.couldNotCheck.errorDescription, scenario)
                    let waiting = scenario.hasPrefix("joined") ? nil : "s-intermission"
                    precondition(controller.offer?.record.items.first { $0.conversationID == waiting }?.state == .pending,
                                 scenario + ": left to restore, not marked done")
                }
                let created = ghost.calls.filter { !$0.hasPrefix("select") }
                precondition(!controller.running && created == expected, scenario + ": \(ghost.calls)")
            }
            // After Save All, quit and reopen, each local tab is listed once, inside the
            // save; only what no save here would bring back is listed on its own.
            do {
                let (shells, operations) = savedWorkspaceFixture(plainTab: false)
                let snapshot = WorkspaceSnapshot.capture(shells, operations: operations, ghosttyLaunchedAt: 100, now: 1000)!
                let model = SessionPanelModel()
                model.update(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [GhosttyTab(id: "new", name: "~", terminals: [Terminal(id: "t-new", cwd: "/")])])]),
                             operations: operations, reset: true)
                precondition(model.savedConversations.count == 3)
                func alone(_ offers: [RestoreOffer]) -> [String] {
                    SessionPanel.savedOnTheirOwn(model.savedConversations, offers: offers, operations: operations).compactMap(\.operationID).sorted()
                }
                var offer = RestoreOffer(snapshot: snapshot, record: RestoreRecord(snapshot: 1000,
                    plan: RestorePlan.make(snapshot, openConversations: [], folderExists: { _ in true }), now: 0), source: .saved)
                precondition(alone([offer]).isEmpty, "Once, inside the save")
                precondition(alone([]) == ["s-billing", "s-intermission", "s-mobile"], "With no save to restore, each on its own")
                // Saved by itself and closed before that save was made.
                var smaller = snapshot; smaller.windows[0].tabs.removeLast()
                precondition(alone([RestoreOffer(snapshot: smaller, record: RestoreRecord(snapshot: 1000,
                    plan: RestorePlan.make(smaller, openConversations: [], folderExists: { _ in true }), now: 0), source: .saved)]) == ["s-intermission"])
                // One the restore passed over, or couldn't confirm, can still be reached.
                let index = offer.record.items.firstIndex { $0.conversationID == "s-billing" }!
                for state in [RestoreRecord.State.check, .skipped] {
                    offer.record.items[index].state = state
                    precondition(alone([offer]) == ["s-billing"], "\(state)")
                }
                offer.record.items[index].state = .pending
                offer.record.unreadable = true
                precondition(alone([offer]).count == 3, "A save that can't be restored hides nothing")
            }
            // What's saved changed while Ghostty was being read: asked again, not guessed.
            do {
                let (shells, operations) = savedWorkspaceFixture(plainTab: false)
                let ghost = FakeGhostty(); ghost.shells = shells
                let one = RestorePlan(windows: [.init(tabs: [.init(title: "intermission", folder: "/", command: "x",
                    conversation: .init(provider: .claude, id: "s-intermission", cwd: "/", paused: true))], selectedTab: nil)], skipped: [])
                var asked = 0
                let result = try RestoreRunner.run(record: RestoreRecord(snapshot: 1, plan: one, now: 0), ghostty: ghost, save: { _ in }, verifyFor: 0,
                    sleep: { _ in }, savedInPlace: { asked += 1; return asked == 2 ? SavedInPlace() : SavedInPlace(operations: Array(operations.values)) })
                precondition(asked == 4 && ghost.calls.isEmpty && result.items[0].state == .skipped, "\(asked) \(ghost.calls)")
            }
            // The save reopens from its row, and is kept: once Ghostty starts again it's
            // offered again, until the next Pause All replaces it.
            controller.refresh(empty)
            controller.restore(.saved)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.calls.filter { $0.hasPrefix("window") }.count == 1, "\(ghost.calls)")
            controller.refresh(allOpen)
            // Restored: still listed, nothing left to restore.
            precondition(controller.savedOffer?.nothingToRestore == true && slot.current?.name == "before update")
            launch = Date().timeIntervalSince1970 + 60
            controller.refresh(empty)
            precondition(controller.savedOffer != nil, "Offered again in a later Ghostty")
        }
        // Pause All, quit, Ghostty reopened, the tabs restored: with all six open again
        // the autosave of the same tabs isn't offered. Joined tabs count as open too, or
        // each would be joined a second time.
        do {
            let join = { (name: String) in RemoteJoin(command: "/Users/a/.local/bin/hop " + name, host: "devbox") }
            func six(launch: TimeInterval, at time: TimeInterval) -> WorkspaceSnapshot {
                WorkspaceSnapshot(ghosttyLaunchedAt: launch, capturedAt: time, windows: [.init(tabs: [
                    .init(title: "mobile on devbox", cwd: "/", rejoin: join("mobile"), detached: true),
                    .init(title: "editor on devbox", cwd: "/", rejoin: join("editor"), detached: true),
                    .init(title: "ops", cwd: "/", provider: .claude, conversation: .init(provider: .claude, id: c1, cwd: "/", paused: true)),
                    .init(title: "intermission", cwd: "/", provider: .claude, conversation: .init(provider: .claude, id: c2, cwd: "/", paused: true))])])
            }
            let (workspace, slot) = try restoreSetup("same-tabs-open-again")
            let userSave = SavedWorkspace(name: "Dec 2 at 10:22 PM", savedAt: 1000, snapshot: six(launch: 100, at: 999))
            try slot.replace(with: userSave, now: 1000)
            _ = try workspace.observe(six(launch: 100, at: 1001)); _ = try workspace.observe(nil, endedBecause: .processEnded)
            let ghost = FakeGhostty()
            var launch: TimeInterval = 200
            let controller = RestoreController(workspace: workspace, ghostty: ghost, launchDate: { launch }, verifyFor: 0)
            controller.refresh(empty)
            precondition(controller.offers.map(\.source) == [.saved])
            controller.restore(.saved)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            func open(_ names: [String], claude: [String]) -> Inventory {
                Inventory(running: true, windows: [.init(id: "w", tabs: names.map { name in
                    .init(id: name, name: name + " on devbox", terminals: [.init(id: "t-" + name, cwd: "/", remote: join(name))])
                } + claude.map { id in .init(id: id, name: "x", terminals: [.init(id: "t-" + id, cwd: "/", provider: .claude, sessionID: id)]) })])
            }
            let back = open(["mobile", "editor"], claude: [c1, c2])
            controller.refresh(back)
            // Everything is open: the set is still listed, nothing to restore; no second card
            // of the same tabs beside it.
            precondition(controller.offers.map(\.source) == [.saved] && controller.savedOffer?.nothingToRestore == true,
                         "\(controller.offers.map(\.source))")
            do {
                let listed = SessionPanelModel(); listed.restores = controller.offers
                listed.autosave = SessionPanel.autosaveNote(savedAt: 2000, error: nil,
                    current: WorkspaceSnapshot.capture(back, operations: [:], ghosttyLaunchedAt: 200, now: 2000), saved: nil)
                precondition(listed.shownRestores.map(\.source) == [.saved] && listed.liveAutosave == nil)
            }
            // Standing in for its set (saved in this Ghostty): the open tabs' card reads as
            // the save, greyed, not autosaved.
            let model = SessionPanelModel()
            model.autosave = SessionPanel.autosaveNote(savedAt: 2000, error: nil,
                current: WorkspaceSnapshot.capture(back, operations: [:], ghosttyLaunchedAt: 200, now: 2000), saved: slot.current)
            precondition(model.shownRestores.isEmpty && model.liveAutosave?.saved == true && model.liveAutosave?.live == true)
            // "6 tabs" for a whole save, though its sessions are running again.
            precondition(model.liveAutosave?.counts == "4 tabs" && model.liveAutosave?.missed == false, "\(String(describing: model.liveAutosave))")
            // One session didn't save: said once the save is over, not during it;
            // and no more once its own Save, in the same Ghostty, went through.
            do {
                let slot = SavedWorkspaceStore(directory: base.appendingPathComponent("missed-then-saved"))
                var part = six(launch: 100, at: 999); part.windows[0].tabs[2].conversation?.paused = false
                try slot.replace(with: SavedWorkspace(name: "x", savedAt: 1000, snapshot: part), now: 1000)
                func note(saving: Bool) -> AutosaveNote? { SessionPanel.autosaveNote(savedAt: 1, error: nil, current: part, saved: slot.current, saving: saving) }
                precondition(note(saving: false)?.counts == "4 tabs · 1 didn’t save" && note(saving: false)?.missed == true)
                precondition(note(saving: true)?.counts == "4 tabs" && note(saving: true)?.missed == false)
                let saver = WorkspaceSaver(store: slot)
                saver.record(part)
                precondition(RestoreOffer.missed(slot.current!.snapshot) == 1, "Still running")
                saver.record(six(launch: 500, at: 1200))
                precondition(RestoreOffer.missed(slot.current!.snapshot) == 1, "Another Ghostty's tabs say nothing about it")
                saver.record(six(launch: 100, at: 1200))
                precondition(RestoreOffer.missed(slot.current!.snapshot) == 0 && note(saving: false)?.counts == "4 tabs")
                // Restored in place afterwards: it was saved all the same.
                saver.record(part)
                precondition(RestoreOffer.missed(slot.current!.snapshot) == 0)
            }
            // A tab the user then closes isn't offered back by that autosave; the set, kept
            // until saved over or deleted, offers just that tab back.
            controller.refresh(open(["mobile"], claude: [c1, c2]))
            precondition(controller.offers.map(\.source) == [.saved], "\(controller.offers.map(\.source))")
            if let again = controller.offers.first {
                let reopenable = again.snapshot.windows.flatMap(\.tabs).filter(again.canRestore).map(\.title)
                precondition(reopenable.count == 1 && reopenable[0].contains("editor"), "\(reopenable)")
            }
            // Reopened by hand instead, with no finished restore: still nothing to offer.
            let byHand = RestoreOffer.candidate(previous: six(launch: 100, at: 1001), record: .missing, inventory: back, folderExists: { _ in true }, now: 2000)
            precondition(byHand == nil, "Its devbox tabs are open already")
            // Some open: only the rest come back.
            let rest = RestoreOffer.candidate(previous: six(launch: 100, at: 1001), record: .missing,
                                              inventory: open(["mobile"], claude: [c1]), folderExists: { _ in true }, now: 2000)!
            precondition(rest.record.toSend.map(\.title) == ["editor on devbox", "intermission"], "\(rest.plan)")
            // The next Ghostty offers the save again, once.
            launch = Date().timeIntervalSince1970 + 60
            controller.refresh(empty)
            precondition(controller.offers.map(\.source) == [.saved])

            // Joined by hand after the row was drawn: checked again at the click.
            let plan = RestorePlan.make(six(launch: 100, at: 1001), openConversations: [], folderExists: { _ in true }, rejoinCommands: ["hop"])
            let late = FakeGhostty(); late.joins = ["t-other": join("editor").command]
            let ran = try RestoreRunner.run(record: RestoreRecord(snapshot: 1001, plan: plan, now: 2000), ghostty: late, save: { _ in }, verifyFor: 0,
                                            sleep: { _ in }, rejoinCommands: ["hop"])
            precondition(ran.items[1].state == .skipped && ran.items[1].note == "Already open in another tab.")
            precondition(late.typed.compactMap { $0 }.filter { $0.contains("hop") } == [join("mobile").command], "\(late.typed)")
            // Not known what's open: nothing is sent.
            let blind = FakeGhostty(); blind.joinReadFails = true
            var stopped = false
            do { _ = try RestoreRunner.run(record: RestoreRecord(snapshot: 1001, plan: plan, now: 2000), ghostty: blind, save: { _ in }, verifyFor: 0,
                                           sleep: { _ in }, rejoinCommands: ["hop"]) } catch { stopped = true }
            precondition(stopped && blind.calls.isEmpty)
            // Ghostty not seen at the send, and the wait before asking again: joined by
            // hand meanwhile, or no longer readable.
            var joinOnly = plan; joinOnly.windows[0].tabs = [plan.windows[0].tabs[1]]
            let hand = FakeGhostty(); hand.notRunningOnceAt = 0
            let byThen = try RestoreRunner.run(record: RestoreRecord(snapshot: 1003, plan: joinOnly, now: 2000), ghostty: hand, save: { _ in }, verifyFor: 0,
                                               sleep: { _ in hand.joins = ["t-other": join("editor").command] }, rejoinCommands: ["hop"])
            precondition(byThen.items[0].state == .skipped && byThen.items[0].note == "Already open in another tab." && hand.typed.isEmpty, "\(byThen.items) \(hand.typed)")
            let dark = FakeGhostty(); dark.notRunningOnceAt = 0
            var kept: RestoreRecord?, threw = false
            do { _ = try RestoreRunner.run(record: RestoreRecord(snapshot: 1004, plan: joinOnly, now: 2000), ghostty: dark, save: { kept = $0 }, verifyFor: 0,
                                           sleep: { _ in dark.joinReadFails = true }, rejoinCommands: ["hop"]) } catch { threw = true }
            precondition(threw && dark.typed.isEmpty && kept?.items[0].state == .pending, "\(String(describing: kept?.items))")
            // A join that couldn't be read is unknown, not absent, all the way
            // from the process list to the send.
            let hop = RemoteJoin.ProcessArgs(executable: "/bin/zsh", argv: ["/bin/zsh", "/Users/a/.local/bin/hop", "editor"])
            let ps = "14811 1 ttys003\n14812 14811 ttys003\n"
            precondition(RemoteJoin.unresolved([14811: "ttys003"], psOutput: ps, args: [:], joins: [:], otherUsers: { _ in false }) == [14811])
            precondition(RemoteJoin.unresolved([14811: "ttys003"], psOutput: ps, args: [14811: hop], joins: [:], otherUsers: { _ in false }) == [14811], "Its child unread")
            precondition(RemoteJoin.unresolved([14811: "ttys003"], psOutput: ps, args: [14811: hop, 14812: hop], joins: [:], otherUsers: { _ in false }).isEmpty)
            precondition(RemoteJoin.unresolved([14811: "ttys003"], psOutput: ps, args: [:], joins: [14811: join("editor")], otherUsers: { _ in false }).isEmpty)
            precondition(RemoteJoin.unresolved([14811: "ttys003"], psOutput: ps, args: [:], joins: [:], otherUsers: { _ in true }).isEmpty, "sudo in a tab holds nothing up")
            precondition(RemoteJoin.otherUsers(1) && !RemoteJoin.otherUsers(getpid()))
            func front(_ pid: Int32?) -> Terminal { Terminal(id: "t-x", cwd: "/", pid: pid, tty: "/dev/ttys003") }
            let process = AgentProcess(tty: "ttys003", command: "vim", start: "x")
            precondition(GhosttyReader.unresolved([front(5)], processes: [:], jobs: []) == ["t-x"] && GhosttyReader.unresolved([front(5)], processes: [5: process], jobs: [5]) == ["t-x"])
            precondition(GhosttyReader.unresolved([front(5)], processes: [5: process], jobs: []).isEmpty)
            // Ghostty's answer for a tab whose process it failed to give: 0 and no device.
            let failedRow = NSAppleEventDescriptor.list()
            for (index, item) in [NSAppleEventDescriptor(string: "external"), NSAppleEventDescriptor(string: "/"), NSAppleEventDescriptor(int32: 0), NSAppleEventDescriptor(string: "")].enumerated() {
                failedRow.insert(item, at: index + 1) }
            func listed(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
                let list = NSAppleEventDescriptor.list(); for (index, item) in items.enumerated() { list.insert(item, at: index + 1) }; return list }
            let failedRead = try GhosttyReader.parse(listed([listed([.init(string: "w"), listed([listed([.init(string: "tab"), .init(string: "x"), listed([failedRow])])])])]))
            precondition(failedRead.windows[0].tabs[0].terminals[0].pid == nil)
            precondition(GhosttyReader.unresolved(failedRead.windows[0].tabs[0].terminals, processes: [:], jobs: []) == ["external"], "A failed read isn't an empty tab")
            var read = Inventory(running: true, windows: [.init(id: "w", tabs: [.init(id: "a", name: "x", terminals: [front(5)])])])
            func refused(_ ours: Set<String>) -> Bool { do { _ = try GhosttyScripting.joins(in: read, ours: ours); return false } catch { return true } }
            precondition(refused([]), "Nothing said about it")
            read.unresolvedTerminals = ["t-x"]
            precondition(refused([]) && !refused(["t-x"]), "One this restore just opened may still be starting")
            let carried = try JSONDecoder().decode(Inventory.self, from: JSONEncoder().encode(read))
            precondition(carried.unresolvedTerminals == ["t-x"], "Carried through --probe")
            // Two saved tabs on one join both come back when neither is open.
            var twice = plan; twice.windows[0].tabs = [plan.windows[0].tabs[0], plan.windows[0].tabs[0]]
            let pair = FakeGhostty()
            let both = try RestoreRunner.run(record: RestoreRecord(snapshot: 1002, plan: twice, now: 2000), ghostty: pair, save: { record in
                for item in record.items { if let id = item.terminalID { pair.joins[id] = join("mobile").command } } }, verifyFor: 0,
                sleep: { _ in }, rejoinCommands: ["hop"])
            precondition(both.items.allSatisfy { $0.state == .created } && pair.typed.count == 2)
        }
        // Ghostty opened with a blank tab: the saved ones join it in that window, not a
        // second one, and the blank tab stays, first.
        do {
            func plan(_ windows: [[String]], selected: Int? = 1) -> RestorePlan {
                RestorePlan(windows: windows.map { .init(tabs: $0.map { .init(title: $0, folder: "/") }, selectedTab: selected) }, skipped: [])
            }
            func run(_ plan: RestorePlan, _ ghost: FakeGhostty, _ change: (inout RestoreRecord) -> Void = { _ in }) throws -> RestoreRecord {
                var record = RestoreRecord(snapshot: 1, plan: plan, now: 1); change(&record)
                return try RestoreRunner.run(record: record, ghostty: ghost, save: { _ in }, verifyFor: 0, sleep: { _ in })
            }
            let blank = OpenWindow(id: "w-open", tabs: 1)
            let one = FakeGhostty(); one.open = blank
            let whole = try run(plan([["a", "b", "c"]]), one)
            precondition(whole.finished)
            precondition(one.calls == ["tab a in w-open", "tab b in w-open", "tab c in w-open", "select 2 in w-open"], "\(one.calls)")
            // The window's ID changes with its second tab: the rest still follow.
            let other = FakeGhostty(); other.open = blank; other.renamed = "w-group"
            _ = try run(plan([["a", "b"]]), other)
            precondition(other.calls == ["tab a in w-open", "tab b in w-group", "select 2 in w-group"], "\(other.calls)")
            // A window in use: after its tabs, and nothing closes.
            let busy = FakeGhostty(); busy.open = OpenWindow(id: "w-busy", tabs: 3)
            _ = try run(plan([["a", "b"]]), busy)
            precondition(busy.calls == ["tab a in w-busy", "tab b in w-busy", "select 4 in w-busy"], "\(busy.calls)")
            // Two saved windows: the second opens as its own.
            let two = FakeGhostty(); two.open = blank
            _ = try run(plan([["a"], ["b"]], selected: nil), two)
            precondition(two.calls == ["tab a in w-open", "window b @/"], "\(two.calls)")
            // That window closed before the first tab: a new one.
            let gone = FakeGhostty(); gone.open = blank; gone.goneWindows = ["w-open"]
            _ = try run(plan([["a", "b"]]), gone)
            precondition(gone.calls == ["window a @/", "tab b in w1", "select 1 in w1"], "\(gone.calls)")
            // Carried on in a later look at it: the same window, whatever is in front.
            let carried = FakeGhostty(); carried.open = OpenWindow(id: "w-other", tabs: 1)
            _ = try run(plan([["a", "b"]], selected: nil), carried) { $0.items[0].state = .created; $0.items[0].windowID = "w-open" }
            precondition(carried.calls == ["tab b in w-open"], "\(carried.calls)")
            // The saved tab is still the one selected, though the blank tab from before
            // the stop is there too.
            let resumed = FakeGhostty(); resumed.layout = ["t-blank", "t-a"]
            _ = try run(plan([["a", "b"]]), resumed) { $0.items[0].state = .created; $0.items[0].windowID = "w-open"; $0.items[0].terminalID = "t-a" }
            precondition(resumed.calls == ["tab b in w-open", "select 2 in w-open"], "\(resumed.calls)")
            // It can't be found there: none is selected, rather than a wrong one.
            let lost = FakeGhostty()
            _ = try run(plan([["a", "b"]]), lost) { $0.items[0].state = .created; $0.items[0].windowID = "w-open"; $0.items[0].terminalID = "t-a" }
            precondition(lost.calls == ["tab b in w-open"], "\(lost.calls)")
            // Nothing to bring back (all already open): nothing is sent.
            let none = FakeGhostty(); none.open = blank; none.live = ["x": c1]
            var planned = plan([["a"]], selected: nil)
            planned.windows[0].tabs[0].conversation = .init(provider: .claude, id: c1, cwd: "/", paused: true)
            _ = try run(planned, none)
            precondition(none.calls.isEmpty, "\(none.calls)")

        }
        // Delete waits while its restore is stopped with a tab unconfirmed.
        do {
            let (workspace, slot) = try restoreSetup("delete-stopped")
            try slot.replace(with: SavedWorkspace(name: "x", savedAt: 1000, snapshot: shot(launch: 100, at: 1000)), now: 1000)
            let records = RestoreRecords(directory: workspace.directory.appendingPathComponent("restores/saved"))
            var stopped = RestoreRecord(snapshot: 1000, plan: RestorePlan.make(shot(launch: 100, at: 1000), openConversations: [], folderExists: { _ in true }), now: 2000)
            stopped.items[0].state = .uncertain
            try records.save(stopped)
            let controller = RestoreController(workspace: workspace, ghostty: FakeGhostty(), launchDate: { 200 }, verifyFor: 0)
            controller.refresh(empty)
            precondition(controller.savedOffer?.stopped == true && !controller.deleteSaved() && slot.current != nil)
            // With a newer autosave too, the stopped restore comes first, with its
            // Continue/Dismiss, while it holds up Pause All. (A run of an earlier
            // Ghostty, ended before this one at 200 began.)
            _ = try workspace.observe(other(launch: 150, at: 3000)); _ = try workspace.observe(nil)
            controller.refresh(empty)
            let shownModel = SessionPanelModel()
            shownModel.restores = controller.offers
            precondition(shownModel.shownRestores.map(\.source) == [.saved, .autosaved] && shownModel.shownRestores[0].stopped)
            precondition(shownModel.shownRestores[0].headline.hasPrefix("Saved "), "Never labelled Autosaved")
        }
        // An unreadable Pause All restore record is unresolved, never absent: offered
        // (Dismiss only), its plan held, Pause All blocked, and the newer autosave can't
        // resume the same conversation.
        do {
            let (workspace, slot) = try restoreSetup("unreadable-saved")
            try slot.replace(with: SavedWorkspace(name: "x", savedAt: 1000, snapshot: shot(launch: 100, at: 1000)), now: 1000)
            let records = RestoreRecords(directory: workspace.directory.appendingPathComponent("restores/saved"))
            var started = RestoreRecord(snapshot: 1000, plan: RestorePlan.make(shot(launch: 100, at: 1000), openConversations: [], folderExists: { _ in true }), now: 2000)
            started.items[0].state = .uncertain
            try records.save(started)
            try Data("{broken".utf8).write(to: records.directory.appendingPathComponent("1000.json"))
            _ = try workspace.observe(other(launch: 200, at: 3000)); _ = try workspace.observe(nil)
            let coordinator = PauseCoordinator(directory: base.appendingPathComponent("unreadable-saved-pause"))
            let ghost = FakeGhostty()
            let controller = RestoreController(workspace: workspace, ghostty: ghost, reservations: coordinator, launchDate: { 300 }, verifyFor: 0)
            controller.refresh(empty)
            precondition(controller.savedOffer?.record.unreadable == true && controller.savedOffer?.canContinue == false)
            precondition(coordinator.reserved.contains(c1) && controller.savedRestoreUnresolved != nil)
            let shown = SessionPanelModel(); shown.restores = controller.offers
            precondition(shown.shownRestores.first?.source == .saved, "Its Dismiss is reachable")
            controller.restore(.autosaved)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(!ghost.calls.contains { $0.contains(c1) }, "No second resume of an unknown send: \(ghost.calls)")
        }
        // An opened item after an app restart is unresolved too, so its row is shown
        // while it holds up Pause All.
        do {
            let (workspace, slot) = try restoreSetup("opened-saved")
            try slot.replace(with: SavedWorkspace(name: "x", savedAt: 1000, snapshot: shot(launch: 100, at: 1000)), now: 1000)
            let records = RestoreRecords(directory: workspace.directory.appendingPathComponent("restores/saved"))
            var opened = RestoreRecord(snapshot: 1000, plan: RestorePlan.make(shot(launch: 100, at: 1000), openConversations: [], folderExists: { _ in true }), now: 2000)
            opened.items[0].state = .opened; opened.items[0].terminalID = "t-gone"; opened.items[0].windowID = "w-gone"
            try records.save(opened)
            _ = try workspace.observe(other(launch: 200, at: 3000)); _ = try workspace.observe(nil)
            let coordinator = PauseCoordinator(directory: base.appendingPathComponent("opened-saved-pause"))
            let controller = RestoreController(workspace: workspace, ghostty: FakeGhostty(), reservations: coordinator, launchDate: { 300 }, verifyFor: 0)
            controller.refresh(empty)
            precondition(controller.savedOffer?.needsRecovery == true && controller.savedRestoreUnresolved != nil)
            let shown = SessionPanelModel(); shown.restores = controller.offers
            precondition(shown.shownRestores.map(\.source) == [.saved, .autosaved], "\(shown.shownRestores.map(\.source))")
        }
        // Ghostty can't be read after a save: never "safe", and it says why.
        do {
            precondition(WorkspaceSaver.runningAgents(nil) == nil)
            precondition(WorkspaceSaver.runningAgents(Inventory(running: true, windows: []), readError: "Couldn’t read Ghostty") == nil)
            precondition(WorkspaceSaver.runningAgents(Inventory(running: false, windows: [])) == nil)
            let unknown = WorkspaceSaver.status(done, stillRunning: nil, remaining: 0, autosaveFailing: false)
            precondition(unknown == "Not safe to quit: can’t reach Ghostty", unknown)
            precondition(!WorkspaceSaver.isSafe(done, stillRunning: nil, autosaveFailing: false))
            // A conversation that was still running, then the reads failed.
            let (partialAfter, _) = savedWorkspaceFixture(stillRunning: ["billing"])
            precondition(WorkspaceSaver.runningAgents(partialAfter) == ["billing"])
            precondition(!WorkspaceSaver.isSafe(done, stillRunning: WorkspaceSaver.runningAgents(partialAfter, readError: "x"), autosaveFailing: false))
        }
        // One restore's unconfirmed sends block the other from sending the same
        // conversation, both ways and for every unresolved state; Continue or Dismiss of
        // one never releases the other's hold.
        for (holder, state) in [(RestoreSource.autosaved, RestoreRecord.State.uncertain), (.autosaved, .requested), (.autosaved, .opened),
                                (.saved, .uncertain), (.saved, .requested), (.saved, .opened), (.autosaved, .pending), (.saved, .pending)] {
            let label = "cross-\(holder.rawValue)-\(state.rawValue)"
            let (workspace, slot) = try restoreSetup(label)
            let one = WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1000, windows: [.init(tabs: [
                .init(title: "mobile", cwd: "/", provider: .claude, conversation: .init(provider: .claude, id: c1, cwd: "/", paused: true))])])
            // The autosave is the run that ended; the named save has the same
            // conversation in a different layout, so both are offered.
            _ = try workspace.observe(one); _ = try workspace.observe(nil)
            var two = one; two.capturedAt = 900; two.windows[0].tabs.append(.init(title: "code", cwd: "/"))
            try slot.replace(with: SavedWorkspace(name: "before update", savedAt: 900, snapshot: two), now: 900)
            let holderRecords = RestoreRecords(directory: workspace.directory.appendingPathComponent(holder == .saved ? "restores/saved" : "restores"))
            var held = RestoreRecord(snapshot: holder == .saved ? 900 : 1000,
                plan: RestorePlan.make(holder == .saved ? two : one, openConversations: [], folderExists: { _ in true }), now: 2000)
            held.items[0].state = state
            if state == .opened { held.items[0].terminalID = "t-elsewhere"; held.items[0].windowID = "w-elsewhere" }
            try holderRecords.save(held)
            let coordinator = PauseCoordinator(directory: base.appendingPathComponent(label + "-pause"))
            let ghost = FakeGhostty()
            let controller = RestoreController(workspace: workspace, ghostty: ghost, reservations: coordinator, launchDate: { 200 }, verifyFor: 0)
            controller.refresh(empty)
            let other: RestoreSource = holder == .saved ? .autosaved : .saved
            // Both rows again: the user's save is kept beside an autosave of different
            // tabs, so the two restores must never collide.
            precondition(controller.offers.count == 2, "\(label): \(controller.offers.map(\.source))")
            controller.restore(other)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            let sentC1 = ghost.calls.contains { $0.contains(c1) }
            if state == .pending {
                precondition(sentC1, "\(label): nothing was sent before, so nothing blocks")
            } else {
                precondition(!sentC1, "\(label): sent again: \(ghost.calls)")
                precondition(coordinator.reserved.contains(c1), "\(label): the holder’s reservation stays")
                // The holder's own Continue/Dismiss, or the other's Dismiss, leaves the
                // conversation reserved only while someone still holds it.
                if controller.offers.contains(where: { $0.source == other }) { controller.dismiss(other) }
                precondition(coordinator.reserved.contains(c1), "\(label): the other’s dismiss released the holder’s hold")
            }
        }
        // ...and an unreadable record holds its whole plan against the other.
        do {
            let (workspace, slot) = try restoreSetup("cross-unreadable")
            let one = WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1000, windows: [.init(tabs: [
                .init(title: "mobile", cwd: "/", provider: .claude, conversation: .init(provider: .claude, id: c1, cwd: "/", paused: true))])])
            _ = try workspace.observe(one); _ = try workspace.observe(nil)
            var two = one; two.capturedAt = 900; two.windows[0].tabs.append(.init(title: "code", cwd: "/"))
            try slot.replace(with: SavedWorkspace(name: "before update", savedAt: 900, snapshot: two), now: 900)
            let records = RestoreRecords(directory: workspace.directory.appendingPathComponent("restores"))
            try records.save(RestoreRecord(snapshot: 1000, plan: RestorePlan.make(one, openConversations: [], folderExists: { _ in true }), now: 2000))
            try Data("{broken".utf8).write(to: records.directory.appendingPathComponent("1000.json"))
            let ghost = FakeGhostty()
            let controller = RestoreController(workspace: workspace, ghostty: ghost, launchDate: { 200 }, verifyFor: 0)
            controller.refresh(empty)
            // The unreadable autosave stops with Dismiss only, and holds its whole plan:
            // the save beside it never sends that conversation.
            precondition(controller.savedOffer != nil && controller.offer?.stopped == true)
            controller.restore(.saved); controller.restore(.autosaved)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(!ghost.calls.contains { $0.contains(c1) }, "\(ghost.calls)")
        }
        // 3. The slot can't be saved over (or deleted) while its restore is
        // unresolved, checked at the click, after a restart too.
        do {
            let (workspace, slot) = try restoreSetup("replace-stopped")
            let named = shot(launch: 100, at: 1000)
            try slot.replace(with: SavedWorkspace(name: "before update", savedAt: 1000, snapshot: named), now: 1000)
            let records = RestoreRecords(directory: workspace.directory.appendingPathComponent("restores/saved"))
            var stopped = RestoreRecord(snapshot: 1000, plan: RestorePlan.make(named, openConversations: [], folderExists: { _ in true }), now: 2000)
            stopped.items[0].state = .uncertain
            try records.save(stopped)
            let coordinator = PauseCoordinator(directory: base.appendingPathComponent("replace-stopped-pause"))
            // A fresh controller, as after an Intermission restart; Ghostty has one plain tab.
            let controller = RestoreController(workspace: workspace, ghostty: FakeGhostty(), reservations: coordinator, launchDate: { 200 }, verifyFor: 0)
            let plainTab = Inventory(running: true, windows: [.init(id: "w", tabs: [.init(id: "p", name: "~", terminals: [.init(id: "tp", cwd: "/")])])])
            let guarded = WorkspaceSaver(store: slot)
            guarded.replaceBlocked = { id in controller.refresh(plainTab); return controller.unresolved(.set(id)) }
            var pausedOver = false
            guarded.save(snapshot: shot(launch: 200, at: 3000), now: noon, pauseAll: { _ in pausedOver = true; return 0 }, operations: { [:] })
            precondition(!pausedOver && slot.current?.savedAt == 1000 && coordinator.reserved.contains(c1))
            if case .failed(let reason) = guarded.phase { precondition(reason == "Restore All stopped partway", reason) }
            else { preconditionFailure("Saving over a stopped restore must be refused") }
            precondition(!controller.deleteSaved())
            // Once dismissed, saving over it is allowed again.
            controller.dismiss(.saved)
            precondition(controller.savedRestoreUnresolved == nil)
            guarded.save(snapshot: shot(launch: 200, at: 3000), now: noon, pauseAll: { done in done(); return 0 }, operations: { [:] })
            precondition(slot.current?.savedAt == noon.timeIntervalSince1970)
        }
        print("PASS: Pause All keeps one slot in one click, saves before pausing, says safe to quit only when it is, and Saved workspaces tells it from the autosave")
        // Named sets: Save All saves into the set its name gives; the same name,
        // any case, replaces that set and keeps the old one in history; a new name makes
        // a new set. The save made before sets had names is Workspace 1.
        do {
            let (workspace, sets) = try restoreSetup("named-sets")
            try sets.replace(with: SavedWorkspace(name: "Dec 3, 9:51 PM", savedAt: 1000, snapshot: shot(launch: 100, at: 1000)), now: 1000)
            precondition(sets.current?.displayName == "Workspace 1" && sets.suggestedName == "Workspace 1", "The old save is Workspace 1")
            let saver = WorkspaceSaver(store: sets)
            precondition(saver.target("workspace 1").id == SavedWorkspaceStore.firstSetID && saver.target("Workspace 1").replaces != nil)
            precondition(SaveNameBox.outcome(saver.target("Workspace 1")).hasPrefix("Replaces Workspace 1, saved "), SaveNameBox.outcome(saver.target("Workspace 1")))
            precondition(saver.target("before update").replaces == nil && SaveNameBox.outcome(saver.target("before update")) == "Saves a new set")
            precondition(SaveNameBox.outcome(saver.target("  ")) == "", "No name, nothing to say; Save All is off")
            saver.save(snapshot: other(launch: 100, at: 2000), named: "before update", now: Date(timeIntervalSince1970: 2000),
                       pauseAll: { done in done(); return 0 }, operations: { [:] })
            precondition(sets.sets.count == 2 && sets.current?.displayName == "before update" && sets.suggestedName == "before update")
            let updateID = sets.current!.setID
            precondition(updateID != SavedWorkspaceStore.firstSetID && sets.load() != .missing, "A new set beside the first")
            saver.save(snapshot: shot(launch: 100, at: 3000), named: "Before Update", now: Date(timeIntervalSince1970: 3000),
                       pauseAll: { done in done(); return 0 }, operations: { [:] })
            precondition(sets.sets.count == 2 && sets.current?.setID == updateID && sets.current?.savedAt == 3000, "Same name, any case: replaced")
            let history = (try? FileManager.default.contentsOfDirectory(atPath: sets.historyDirectory.path)) ?? []
            precondition(history.contains { $0.hasPrefix("replaced-" + updateID) }, "\(history)")
            // Both sets are offered, newest first, once their Ghostty has quit; the
            // autosave of the same tabs as either isn't.
            _ = try workspace.observe(shot(launch: 100, at: 3100)); _ = try workspace.observe(nil)
            let controller = RestoreController(workspace: workspace, ghostty: FakeGhostty(), launchDate: { 200 }, verifyFor: 0)
            controller.refresh(empty)
            precondition(controller.offers.map(\.source) == [.set(updateID), .saved], "\(controller.offers.map(\.source))")
            precondition(controller.offers.map(\.name) == ["Before Update", "Workspace 1"], "The name as last typed: \(controller.offers.map(\.name))")
            // A stopped restore blocks saving over, and deleting, only its own set.
            let records = RestoreRecords(directory: workspace.directory.appendingPathComponent("restores/saved"))
            var stopped = RestoreRecord(snapshot: 1000, plan: RestorePlan.make(shot(launch: 100, at: 1000), openConversations: [], folderExists: { _ in true }), now: 2500)
            stopped.items[0].state = .uncertain
            try records.save(stopped)
            controller.refresh(empty)
            saver.replaceBlocked = { id in controller.refresh(empty); return controller.unresolved(.set(id)) }
            precondition(controller.unresolved(.saved) != nil && controller.unresolved(.set(updateID)) == nil)
            precondition(!controller.delete(.saved), "Workspace 1 is mid-restore: kept")
            saver.save(snapshot: shot(launch: 300, at: 4000), named: "Workspace 1", now: Date(timeIntervalSince1970: 4000),
                       pauseAll: { done in done(); return 0 }, operations: { [:] })
            if case .failed(let reason) = saver.phase { precondition(reason == "Restore All stopped partway") } else { preconditionFailure("refused") }
            precondition(controller.delete(.set(updateID)) && sets.sets.count == 1, "Another set deletes")
            precondition(!FileManager.default.fileExists(atPath: sets.url(for: updateID).path))

            // Renaming a set from its card, in place. The set keeps its file, its restore and its
            // place; only its name changes, and Save All then offers the new name.
            let renamedID = SavedWorkspaceStore.newID()
            var evening = sets.sets[0]
            evening.id = renamedID; evening.name = "Evening"; evening.named = true; evening.savedAt += 10
            try sets.replace(with: evening, now: 5000)
            controller.refresh(empty)
            precondition(controller.rename(.set(renamedID), to: "  Late night ") == nil)
            if case .found(let late) = sets.load(id: renamedID) {
                precondition(late.displayName == "Late night" && late.snapshot == evening.snapshot && late.savedAt == evening.savedAt)
            } else { preconditionFailure("renamed set is still there") }
            precondition(controller.offers.first { $0.source == .set(renamedID) }?.name == "Late night", "The card shows it at once")
            precondition(sets.suggestedName == "Late night")
            precondition(saver.target("Late night").id == renamedID && saver.target("Evening").id != renamedID,
                         "Save All under the new name replaces it; the old name makes a new set")
            let renames = (try? FileManager.default.contentsOfDirectory(atPath: sets.historyDirectory.path)) ?? []
            precondition(renames.contains { $0.hasPrefix("renamed-" + renamedID) }, "The old file is kept")
            // Another set's name, in any case or spacing, is refused and changes nothing.
            precondition(controller.rename(.set(renamedID), to: " workspace 1") == "Name already used")
            if case .found(let same) = sets.load(id: renamedID) { precondition(same.displayName == "Late night") }
            // Blank or the same name is no change; a change of case only is a rename.
            precondition(controller.rename(.set(renamedID), to: "   ") == nil && controller.rename(.set(renamedID), to: "Late night") == nil)
            precondition(controller.rename(.set(renamedID), to: "late night") == nil)
            if case .found(let lower) = sets.load(id: renamedID) { precondition(lower.displayName == "late night") }
            // Not while its restore has stopped partway (Workspace 1's, above); nor the autosave.
            precondition(controller.rename(.saved, to: "Morning") == "Restore All stopped partway")
            if case .found(let first) = sets.load(id: SavedWorkspaceStore.firstSetID) { precondition(first.displayName == "Workspace 1") }
            precondition(controller.rename(.autosaved, to: "Morning") == nil && sets.set(named: "Morning") == nil)
            // A failed write says so and changes nothing.
            let historyPath = sets.historyDirectory
            let keptHistory = historyPath.deletingLastPathComponent().appendingPathComponent("history-aside")
            try FileManager.default.moveItem(at: historyPath, to: keptHistory)
            try Data().write(to: historyPath)
            precondition(controller.rename(.set(renamedID), to: "Blocked") == "Couldn't rename this set")
            if case .found(let kept) = sets.load(id: renamedID) { precondition(kept.displayName == "late night") }
            try FileManager.default.removeItem(at: historyPath)
            try FileManager.default.moveItem(at: keptHistory, to: historyPath)

            // On the card, Return and clicking away commit the same way: a refusal of any
            // kind stays shown with the draft as typed; Esc lets it go
            // (clicking away once dropped "Name already used").
            for refusal in ["Name already used", "Couldn't rename this set"] {
                var edit = NameEdit()
                edit.begin("Workspace 2")
                edit.draft = "Workspace 1"
                edit.commit { _ in refusal }   // focus lost, or Return: one path
                precondition(edit == NameEdit(editing: true, draft: "Workspace 1", problem: refusal), "\(edit)")
                edit.commit { _ in refusal }   // clicked in and away again: still shown
                precondition(edit.editing && edit.problem == refusal)
                edit.draft = "Workspace 3"; edit.typed()
                precondition(edit.problem == nil && edit.editing, "Typing clears the old reason")
                var asked: String?
                edit.commit { asked = $0; return nil }
                precondition(asked == "Workspace 3" && edit == NameEdit(), "A good name closes the field")
            }
            var escaped = NameEdit()
            escaped.begin("Workspace 2"); escaped.draft = "Workspace 1"
            escaped.commit { _ in "Name already used" }
            escaped.cancel()
            var called = false
            escaped.commit { _ in called = true; return nil }  // the focus loss Esc causes
            precondition(escaped == NameEdit() && !called, "Esc renames nothing")
            var idle = NameEdit()
            idle.commit { _ in called = true; return nil }
            precondition(!called, "No edit open, nothing renamed")

            // A set no longer on disk says so.
            try sets.delete(id: renamedID, now: 5100)
            precondition(controller.rename(.set(renamedID), to: "Gone") == "This set is no longer saved")
        }
        print("PASS: Save All names its set: the same name replaces it, a new name adds one, Workspace 1 is the old save, a stuck restore holds only its own set, and a set renames in place")
        // Each set owns its restore : two sets saved within the
        // same second, or at the very same moment, never share progress; dismissing one
        // leaves the other's recovery; a record from an older save of a set isn't its.
        for (alphaAt, betaAt) in [(1000.1, 1000.2), (1000.1, 1000.1)] {
            let (workspace, sets) = try restoreSetup("own-records-\(betaAt)")
            func one(_ id: String, at time: TimeInterval) -> WorkspaceSnapshot {
                WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: time, windows: [.init(tabs: [
                    .init(title: id, cwd: "/", provider: .claude, conversation: .init(provider: .claude, id: id, cwd: "/", paused: true))])])
            }
            let saver = WorkspaceSaver(store: sets)
            saver.save(snapshot: one("conv-A", at: alphaAt), named: "Alpha", now: Date(timeIntervalSince1970: 1001),
                       pauseAll: { done in done(); return 0 }, operations: { [:] })
            saver.save(snapshot: one("conv-B", at: betaAt), named: "Beta", now: Date(timeIntervalSince1970: 1002),
                       pauseAll: { done in done(); return 0 }, operations: { [:] })
            let alphaID = sets.set(named: "Alpha")!.setID, betaID = sets.set(named: "Beta")!.setID
            let alphaRecords = RestoreRecords(directory: workspace.directory.appendingPathComponent("restores/sets/" + alphaID))
            var stopped = RestoreRecord(snapshot: alphaAt, plan: RestorePlan.make(one("conv-A", at: alphaAt), openConversations: [], folderExists: { _ in true }), now: 2000)
            stopped.items[0].state = .uncertain
            try alphaRecords.save(stopped)
            let coordinator = PauseCoordinator(directory: base.appendingPathComponent("own-records-pause-\(betaAt)"))
            let controller = RestoreController(workspace: workspace, ghostty: FakeGhostty(), reservations: coordinator, launchDate: { 200 }, verifyFor: 0)
            controller.refresh(empty)
            let alpha = controller.offers.first { $0.source == .set(alphaID) }, beta = controller.offers.first { $0.source == .set(betaID) }
            precondition(alpha?.stopped == true && beta?.stopped == false, "Only Alpha's restore stopped")
            precondition(beta?.record.plan.windows.flatMap(\.tabs).compactMap { $0.conversation?.id } == ["conv-B"], "Beta's plan is Beta's")
            precondition(coordinator.reserved.contains("conv-A") && !coordinator.reserved.contains("conv-B"))
            controller.dismiss(.set(betaID))
            controller.refresh(empty)
            precondition(controller.offers.first { $0.source == .set(alphaID) }?.stopped == true, "Dismissing Beta leaves Alpha's recovery")
            precondition(controller.unresolved(.set(alphaID)) != nil && controller.unresolved(.set(betaID)) == nil)
        }
        // A record left by an earlier save of the same set, in the same second, isn't
        // this save's.
        do {
            let records = RestoreRecords(directory: base.appendingPathComponent("older-generation"))
            let snap = WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 5000.2, windows: [.init(tabs: [.init(title: "~", cwd: "/")])])
            try records.save(RestoreRecord(snapshot: 5000.2, plan: RestorePlan.make(snap, openConversations: [], folderExists: { _ in true }), now: 6000))
            precondition(records.load(5000.4) == .missing && records.load(5000.2) != .missing)
        }
        // Sets saved in this Ghostty run stay offered once their tabs are gone, even
        // with another window still open.
        do {
            let (workspace, sets) = try restoreSetup("same-launch-changed")
            let saver = WorkspaceSaver(store: sets)
            for (name, time) in [("Alpha", 1000.0), ("Beta", 1100.0)] {
                saver.save(snapshot: shot(launch: 100, at: time), named: name, now: Date(timeIntervalSince1970: time + 1),
                           pauseAll: { done in done(); return 0 }, operations: { [:] })
            }
            _ = try workspace.observe(WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1200, windows: [.init(tabs: [.init(title: "~", cwd: "/")])]))
            let shell = Inventory(running: true, windows: [.init(id: "w", tabs: [.init(id: "s", name: "~", terminals: [.init(id: "ts", cwd: "/")])])])
            let controller = RestoreController(workspace: workspace, ghostty: FakeGhostty(), launchDate: { 100 }, verifyFor: 0)
            controller.refresh(shell)
            precondition(controller.offers.filter(\.source.isSaved).count == 2, "\(controller.offers.map(\.source))")
        }
        // A reported bug: Workspace 2 saved over the same five open tabs as Workspace 1,
        // and Workspace 1 vanished; fixed by hiding only one, Workspace 2 then showed nowhere.
        // The rule now: every set is on screen exactly once, on its own card, and the open
        // tabs' card never shows tabs a listed set holds. Checked across the situations it
        // passes through: tabs open in this Ghostty or an earlier one, some closed, a set
        // restored, a Restore All dismissed, a set being saved.
        do {
            let tabs = Inventory(running: true, windows: [.init(id: "w", tabs: [
                .init(id: "a", name: "mobile", terminals: [.init(id: "ta", cwd: "/", provider: .claude, sessionID: c1)]),
                .init(id: "b", name: "billing", terminals: [.init(id: "tb", cwd: "/", provider: .claude, sessionID: c2)]),
                .init(id: "c", name: "~/code", terminals: [.init(id: "tc", cwd: "/")])])])
            let someClosed = Inventory(running: true, windows: [.init(id: "w", tabs: [
                .init(id: "a", name: "mobile", terminals: [.init(id: "ta", cwd: "/", provider: .claude, sessionID: c1)])])])
            for (label, launch, inventory, dismiss, saving) in [
                ("same-run", 100.0, tabs, false, false), ("earlier-run", 900.0, tabs, false, false),
                ("some-closed", 100.0, someClosed, false, false), ("dismissed", 100.0, someClosed, true, false),
                ("saving", 100.0, tabs, false, true)] {
                let (workspace, sets) = try restoreSetup("every-set-once-" + label)
                let saver = WorkspaceSaver(store: sets)
                for (name, time) in [("Workspace 1", 1000.0), ("Workspace 2", 1100.0)] {
                    saver.save(snapshot: shot(launch: 100, at: time), named: name, now: Date(timeIntervalSince1970: time + 1),
                               pauseAll: { done in done(); return 0 }, operations: { [:] })
                }
                if saving {
                    saver.save(snapshot: shot(launch: 100, at: 1150), named: "Workspace 3", now: Date(timeIntervalSince1970: 1151),
                               pauseAll: { _ in 3 }, operations: { [:] })
                }
                _ = try workspace.observe(WorkspaceSnapshot.capture(inventory, operations: [:], ghosttyLaunchedAt: launch, now: 1200))
                let controller = RestoreController(workspace: workspace, ghostty: FakeGhostty(), launchDate: { launch }, verifyFor: 0)
                controller.refresh(inventory)
                if dismiss, let one = sets.set(named: "Workspace 1") {
                    let records = RestoreRecords(directory: workspace.directory.appendingPathComponent(one.setID == SavedWorkspaceStore.firstSetID ? "restores/saved" : "restores/sets/" + one.setID))
                    var stopped = RestoreRecord(snapshot: one.snapshot.capturedAt, plan: RestorePlan.make(one.snapshot, openConversations: [], folderExists: { _ in true }), now: 1300)
                    stopped.items[1].state = .uncertain
                    try records.save(stopped)
                    controller.refresh(inventory)
                    controller.dismiss(.set(one.setID))
                    controller.refresh(inventory)
                }
                let model = SessionPanelModel()
                model.update(inventory, operations: [:], reset: true)
                model.restores = controller.offers
                model.autosave = SessionPanel.autosaveNote(savedAt: 1200, error: nil, current: workspace.current, saving: saving)
                let shown = model.shownRestores.map(\.source)
                for set in sets.sets {
                    precondition(shown.filter { $0 == .set(set.setID) }.count == 1, "\(label): \(set.displayName) shown once: \(shown)")
                }
                if let live = model.liveRow(restorable: false), let open = live.snapshot {
                    precondition(!sets.sets.contains { $0.snapshot.sameTabs(as: open) }, "\(label): no second card for a set's tabs")
                }
            }
        }
        // While the autosave can't write, its last record may be of tabs since closed:
        // no set is hidden on its word.
        do {
            let (workspace, sets) = try restoreSetup("stale-autosave")
            let saver = WorkspaceSaver(store: sets)
            saver.save(snapshot: shot(launch: 100, at: 1000), named: "Alpha", now: Date(timeIntervalSince1970: 1001),
                       pauseAll: { done in done(); return 0 }, operations: { [:] })
            _ = try workspace.observe(shot(launch: 100, at: 1002))
            let current = workspace.directory.appendingPathComponent("current.json")
            try FileManager.default.moveItem(at: current, to: workspace.directory.appendingPathComponent("current-aside.json"))
            try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: current.appendingPathComponent("blocker"), withIntermediateDirectories: true)
            let failed = (try? workspace.observe(WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1100, windows: [.init(tabs: [.init(title: "~", cwd: "/")])]))) == nil
            precondition(failed && workspace.savingFailed && workspace.current.map { $0.sameTabs(as: shot(launch: 100, at: 0)) } == true,
                         "The write failed and the record still holds Alpha's tabs")
            let shell = Inventory(running: true, windows: [.init(id: "w", tabs: [.init(id: "s", name: "~", terminals: [.init(id: "ts", cwd: "/")])])])
            let controller = RestoreController(workspace: workspace, ghostty: FakeGhostty(), launchDate: { 100 }, verifyFor: 0)
            controller.refresh(shell)
            precondition(controller.offers.contains { $0.name == "Alpha" }, "Alpha is offered: \(controller.offers.map(\.name))")
        }
        print("PASS: each set owns its restore, apart from any other saved in the same second, and stays offered once its tabs close in the same run, or while the autosave can't write")
        // One saved tab's own Restore: only a tab with a session that isn't open;
        // it goes through the set's own record, so the set can be deleted once nothing is
        // unconfirmed; a new Ghostty run starts the set's restore afresh. A set's time is
        // when Save All finished with it, and while it runs its card says so.
        do {
            let (workspace, sets) = try restoreSetup("one-tab")
            let saver = WorkspaceSaver(store: sets)
            var finishSave: (@MainActor () -> Void)?
            saver.save(snapshot: shot(launch: 100, at: 1000), named: "Alpha", now: Date(timeIntervalSince1970: 1000),
                       pauseAll: { done in finishSave = done; return 2 }, operations: { [:] })
            let alphaID = sets.set(named: "Alpha")!.setID
            let pause = PauseCoordinator(directory: base.appendingPathComponent("one-tab-pause"))
            precondition(SavingStatus<EmptyView>.text(saver: saver, pause: pause, source: .set(alphaID)) == "Saving 2 of 2…")
            precondition(SavingStatus<EmptyView>.text(saver: saver, pause: pause, source: nil) == "Saving 2 of 2…", "The open tabs' card")
            precondition(SavingStatus<EmptyView>.text(saver: saver, pause: pause, source: .set("other")) == nil)
            precondition(SavingStatus<EmptyView>.text(saver: saver, pause: pause, source: .autosaved) == nil)
            precondition(sets.set(named: "Alpha")!.finishedAt == nil, "Not finished yet: no finish time")
            let before = Date().timeIntervalSince1970
            finishSave?()
            let alpha = sets.set(named: "Alpha")!
            precondition((alpha.finishedAt ?? 0) >= before && alpha.shownAt == alpha.finishedAt, "Its time is when it finished")
            precondition(SavingStatus<EmptyView>.text(saver: saver, pause: pause, source: .set(alphaID)) == nil)
            let ghost = FakeGhostty()
            let controller = RestoreController(workspace: workspace, ghostty: ghost, launchDate: { 200 }, verifyFor: 0)
            // billing is open again already.
            let billingOpen = Inventory(running: true, windows: [.init(id: "w", tabs: [.init(id: "b", name: "billing", terminals: [
                .init(id: "tb", cwd: "/", provider: .claude, sessionID: c2)])])])
            controller.refresh(billingOpen)
            guard let offer = controller.offers.first(where: { $0.source == .set(alphaID) }) else { preconditionFailure("Alpha offered") }
            precondition(offer.finishedAt == alpha.finishedAt && offer.saidWhen == RestoreOffer.day(alpha.finishedAt!))
            let tabs = offer.snapshot.windows[0].tabs
            precondition(offer.isOpen(tabs[1]) && !offer.canRestore(tabs[1]), "billing is open: its Restore is off")
            precondition(offer.canRestore(tabs[0]) && offer.item(for: tabs[2]) == nil, "mobile can; a plain shell has no Restore of its own")
            controller.restore(offer.source, item: offer.item(for: tabs[0])!)
            precondition(controller.offers.first { $0.source == .set(alphaID) }?.restoringItem != nil)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.calls.count == 1 && ghost.calls[0].contains(c1), "\(ghost.calls)")
            controller.refresh(billingOpen)
            guard let after = controller.offers.first(where: { $0.source == .set(alphaID) }) else { preconditionFailure("still offered") }
            precondition(after.restoringItem == nil && after.settled && controller.unresolved(after.source) == nil, "Nothing unconfirmed")
            precondition(after.record.items.filter { $0.state == .pending }.count == 1, "The shell waits for Restore All")
            // Quit and opened again: the tab it opened went with that Ghostty.
            let relaunched = Date().timeIntervalSince1970 + 10
            let later = RestoreController(workspace: workspace, ghostty: FakeGhostty(), launchDate: { relaunched }, verifyFor: 0)
            later.refresh(empty)
            guard let fresh = later.offers.first(where: { $0.source == .set(alphaID) }) else { preconditionFailure("offered again") }
            precondition(fresh.record.items.allSatisfy { $0.state == .pending } && fresh.canRestore(tabs[0]), "\(fresh.record.items)")
            precondition(controller.delete(.set(alphaID)), "Deletes once nothing is unconfirmed")
        }
        print("PASS: one saved tab restores on its own, never one that's open; the set's time is when it finished, and its card says Saving meanwhile")
        // Review findings, kept as tests. (1) A saved tab whose session was open
        // when the set was first restored still comes back once that tab closes, on its
        // own or with Restore All, local or remote, after Intermission restarts too; and
        // after the whole set was restored. (2) A stop with an unconfirmed send, of any
        // kind of tab, keeps its recovery in a later Ghostty run.
        do {
            let hop = RemoteJoin(command: "/Users/a/.local/bin/hop editor", host: "devbox")
            let snap = WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1000, windows: [.init(tabs: [
                .init(title: "mobile", cwd: "/", provider: .claude, conversation: .init(provider: .claude, id: c1, cwd: "/", paused: true)),
                .init(title: "billing", cwd: "/", provider: .claude, conversation: .init(provider: .claude, id: c2, cwd: "/", paused: true)),
                .init(title: "editor on devbox", cwd: "/", rejoin: hop, detached: true),
                .init(title: "~/code", cwd: "/")])])
            let (workspace, sets) = try restoreSetup("closed-later")
            let saver = WorkspaceSaver(store: sets)
            saver.save(snapshot: snap, named: "Alpha", now: Date(timeIntervalSince1970: 1001), pauseAll: { done in done(); return 0 }, operations: { [:] })
            let source = RestoreSource.set(sets.set(named: "Alpha")!.setID)
            func inventory(claude: [String], joins: [RemoteJoin]) -> Inventory {
                Inventory(running: true, windows: [.init(id: "w", tabs:
                    claude.map { .init(id: $0, name: $0, terminals: [.init(id: "t-" + $0, cwd: "/", provider: .claude, sessionID: $0)]) } +
                    joins.map { .init(id: $0.command, name: "editor", terminals: [.init(id: "t-" + $0.command, cwd: "/", remote: $0)]) })])
            }
            let ghost = FakeGhostty()
            // billing and the editor join are open; mobile is restored on its own.
            ghost.live = ["t-b": c2]; ghost.joins = ["t-e": hop.command]
            let launch = Date().timeIntervalSince1970 - 100
            var controller = RestoreController(workspace: workspace, ghostty: ghost, launchDate: { launch }, verifyFor: 0)
            let bothOpen = inventory(claude: [c2], joins: [hop])
            controller.refresh(bothOpen)
            var offer = controller.offers.first { $0.source == source }!
            let tabs = offer.snapshot.windows[0].tabs
            precondition(!offer.canRestore(tabs[1]) && !offer.canRestore(tabs[2]), "Open: off")
            controller.restore(source, item: offer.item(for: tabs[0])!)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.calls.count == 1 && ghost.typed[0]?.contains(c1) == true)
            // billing and the editor are closed now; Intermission restarts meanwhile.
            ghost.live = ["t1": c1]; ghost.joins = [:]
            controller = RestoreController(workspace: workspace, ghostty: ghost, launchDate: { launch }, verifyFor: 0)
            controller.refresh(inventory(claude: [c1], joins: []))
            offer = controller.offers.first { $0.source == source }!
            precondition(offer.canRestore(tabs[1]) && offer.canRestore(tabs[2]) && !offer.canRestore(tabs[0]), "Closed since: they can come back")
            controller.restore(source, item: offer.item(for: tabs[2])!)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.calls.count == 2 && ghost.typed[1] == hop.command, "\(ghost.calls)")
            ghost.joins = ["t2": hop.command]
            // Restore All brings billing and the shell, never mobile or the editor again.
            controller.refresh(inventory(claude: [c1], joins: [hop]))
            controller.restore(source)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.calls.count == 4 && ghost.typed[2]?.contains(c2) == true && ghost.typed[3] == nil && ghost.calls[3].contains("~/code"), "\(ghost.calls)")
            precondition(ghost.typed.filter { $0?.contains(c1) == true }.count == 1 && ghost.typed.filter { $0 == hop.command }.count == 1)
            // All restored; then mobile closes: the set offers it back alone.
            ghost.live = ["t1": c1, "t3": c2]
            controller.refresh(inventory(claude: [c1, c2], joins: [hop]))
            precondition(controller.offers.first { $0.source == source }?.nothingToRestore == true, "All open: listed, nothing to restore")
            ghost.live = ["t3": c2]
            controller.refresh(inventory(claude: [c2], joins: [hop]))
            guard let back = controller.offers.first(where: { $0.source == source }) else { preconditionFailure("offered once mobile closed") }
            precondition(back.snapshot.windows[0].tabs.filter(back.canRestore).map(\.title) == ["mobile"])
            controller.restore(source)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.calls.count == 5 && ghost.typed[4]?.contains(c1) == true, "Only mobile, not the shell again: \(ghost.calls)")
        }
        for (kind, state) in [("remote", RestoreRecord.State.requested), ("remote", .uncertain), ("plain", .requested), ("plain", .uncertain),
                              ("local", .requested), ("local", .uncertain)] {
            let (workspace, sets) = try restoreSetup("stopped-\(kind)-\(state)")
            let tab: WorkspaceSnapshot.Tab = kind == "remote" ? .init(title: "editor on devbox", cwd: "/", rejoin: RemoteJoin(command: "/Users/a/.local/bin/hop editor", host: "devbox"), detached: true)
                : kind == "plain" ? .init(title: "~/code", cwd: "/")
                : .init(title: "mobile", cwd: "/", provider: .claude, conversation: .init(provider: .claude, id: c1, cwd: "/", paused: true))
            let snap = WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1000, windows: [.init(tabs: [tab])])
            let saver = WorkspaceSaver(store: sets)
            saver.save(snapshot: snap, named: "Alpha", now: Date(timeIntervalSince1970: 1001), pauseAll: { done in done(); return 0 }, operations: { [:] })
            let id = sets.set(named: "Alpha")!.setID
            let records = RestoreRecords(directory: workspace.directory.appendingPathComponent("restores/sets/" + id))
            var stuck = RestoreRecord(snapshot: 1000, plan: RestorePlan.make(snap, openConversations: [], folderExists: { _ in true }), now: 2000)
            stuck.items[0].state = state
            try records.save(stuck)
            let controller = RestoreController(workspace: workspace, ghostty: FakeGhostty(), launchDate: { Date().timeIntervalSince1970 + 10 }, verifyFor: 0)
            controller.refresh(empty)
            let offer = controller.offers.first { $0.source == .set(id) }
            precondition(offer?.stopped == true && offer?.canContinue == true && controller.unresolved(.set(id)) != nil, "\(kind) \(state): recovery kept")
            precondition(!controller.delete(.set(id)) && !(offer?.settled ?? true))
        }
        // Asked again, an item forgets the tab it opened before: a session running in that
        // very tab again, reconnected or restarted before the click, isn't opened twice
        // Remote and local, on its own and with Restore All.
        for (kind, all) in [("remote", false), ("remote", true), ("local", false), ("local", true)] {
            let hop = RemoteJoin(command: "/Users/a/.local/bin/hop editor", host: "devbox")
            let first: WorkspaceSnapshot.Tab = kind == "remote" ? .init(title: "editor on devbox", cwd: "/", rejoin: hop, detached: true)
                : .init(title: "mobile", cwd: "/", provider: .claude, conversation: .init(provider: .claude, id: c1, cwd: "/", paused: true))
            let snap = WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1000, windows: [.init(tabs: [first, .init(title: "~/code", cwd: "/")])])
            let (workspace, sets) = try restoreSetup("again-\(kind)-\(all)")
            let saver = WorkspaceSaver(store: sets)
            saver.save(snapshot: snap, named: "Alpha", now: Date(timeIntervalSince1970: 1001), pauseAll: { done in done(); return 0 }, operations: { [:] })
            let source = RestoreSource.set(sets.set(named: "Alpha")!.setID)
            let ghost = FakeGhostty()
            let launch = Date().timeIntervalSince1970 - 100
            let controller = RestoreController(workspace: workspace, ghostty: ghost, launchDate: { launch }, verifyFor: 0)
            controller.refresh(empty)
            var offer = controller.offers.first { $0.source == source }!
            let item = offer.item(for: snap.windows[0].tabs[0])!
            controller.restore(source, item: item)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.calls.count == 1, "\(ghost.calls)")
            // Running in t1 now, as Ghostty would show it.
            if kind == "remote" { ghost.joins = ["t1": hop.command] }
            let running = Inventory(running: true, windows: [.init(id: "w1", tabs: [.init(id: "t1", name: "x", terminals: [
                kind == "remote" ? .init(id: "t1", cwd: "/", remote: hop) : .init(id: "t1", cwd: "/", provider: .claude, sessionID: c1)])])])
            if all {
                // The shell too, so Restore All has only the first tab to ask again.
                controller.refresh(running)
                controller.restore(source)
                for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
                precondition(ghost.calls.count == 2, "\(ghost.calls)")
            }
            // Its session ends, so the tab is offered again...
            ghost.live = [:]; ghost.joins = [:]
            controller.refresh(empty)
            offer = controller.offers.first { $0.source == source }!
            precondition(offer.canRestore(snap.windows[0].tabs[0]), "\(kind): offered again")
            // ...then comes back in its own tab before the click.
            if kind == "remote" { ghost.joins = ["t1": hop.command] } else { ghost.live = ["t1": c1] }
            let before = ghost.calls.count
            if all { controller.restore(source) } else { controller.restore(source, item: item) }
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(ghost.calls.count == before, "\(kind) \(all ? "Restore All" : "own Restore"): not opened twice: \(ghost.calls)")
        }
        // A set's card lasts through the end of its own action, with no refresh in between:
        // after Restore All finishes, after Continue to the end, after Dismiss.
        // Dismissed, it says nothing of Continue, and no Restore of any kind
        // is offered on it, in place included.
        do {
            let (workspace, sets) = try restoreSetup("card-lasts")
            let saver = WorkspaceSaver(store: sets)
            saver.save(snapshot: shot(launch: 100, at: 1000), named: "Alpha", now: Date(timeIntervalSince1970: 1001), pauseAll: { done in done(); return 0 }, operations: { [:] })
            let source = RestoreSource.set(sets.set(named: "Alpha")!.setID)
            let ghost = FakeGhostty()
            let controller = RestoreController(workspace: workspace, ghostty: ghost, launchDate: { Date().timeIntervalSince1970 - 100 }, verifyFor: 0)
            var published: [[RestoreSource]] = []
            controller.onChange = { published.append(controller.offers.map(\.source)) }
            controller.refresh(empty)
            controller.restore(source)
            for _ in 0..<200 where controller.running { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(controller.offers.first { $0.source == source }?.nothingToRestore == true, "Listed right after Restore All")
            precondition(published.allSatisfy { $0.contains(source) }, "Never published without it: \(published)")
            // A stop, then Continue to the end.
            let records = RestoreRecords(directory: workspace.directory.appendingPathComponent("restores/sets/" + source.id))
            var stopped = RestoreRecord(snapshot: sets.set(named: "Alpha")!.snapshot.capturedAt,
                plan: RestorePlan.make(shot(launch: 100, at: 1000), openConversations: [], folderExists: { _ in true }), now: Date().timeIntervalSince1970)
            for index in stopped.items.indices { stopped.items[index].state = .created }
            stopped.items[1].state = .uncertain
            try records.save(stopped)
            controller.refresh(empty)
            precondition(controller.offers.first { $0.source == source }?.canContinue == true)
            controller.continueAfterStop(source)
            precondition(controller.offers.first { $0.source == source }?.nothingToRestore == true, "Listed right after Continue")
            // A stop, then Dismiss.
            try records.save(stopped)
            controller.refresh(empty)
            controller.dismiss(source)
            guard let cleared = controller.offers.first(where: { $0.source == source }) else { preconditionFailure("Listed right after Dismiss") }
            precondition(cleared.message == nil && !cleared.canContinue && !cleared.stopped && cleared.nothingToRestore)
            precondition(!cleared.snapshot.windows[0].tabs.contains(where: cleared.canRestore), "No per-tab Restore once dismissed")
            controller.refresh(empty)
            precondition(controller.offers.first { $0.source == source }?.message == nil
                && controller.offers.first { $0.source == source }?.record.dismissed == true, "Nor after a refresh: still the dismissed record")
            // The in-place Restore All: offered for a set of the open tabs saved in place,
            // never once its restore is dismissed.
            let (shells, operations) = savedWorkspaceFixture(plainTab: false)
            let pause = PauseCoordinator(directory: base.appendingPathComponent("card-lasts-pause"))
            for operation in operations.values { pause.receive(operation) }
            let open = WorkspaceSnapshot.capture(shells, operations: operations, ghosttyLaunchedAt: 100, now: 3000)!
            let model = SessionPanelModel(); model.update(shells, operations: operations, reset: true)
            model.autosave = SessionPanel.autosaveNote(savedAt: 3000, error: nil, current: open)
            let panel = SessionPanel(store: SessionStore(preview: shells), pause: pause,
                settings: SettingsStore(url: base.appendingPathComponent("card-lasts-settings.json")), model: model, open: { _ in })
            var inPlace = RestoreOffer(snapshot: open, record: RestoreRecord(snapshot: open.capturedAt,
                plan: RestorePlan.make(open, openConversations: Set(open.conversations.map(\.id)), folderExists: { _ in true }), now: 0), source: .set("x"))
            inPlace.nothingToRestore = true
            precondition(panel.inPlace(inPlace) != nil, "Saved in place: its card restores them there")
            inPlace.record.dismissed = true
            precondition(panel.inPlace(inPlace) == nil, "Dismissed: no Restore, in place or not")
        }
        print("PASS: a saved tab open when its set was first restored comes back once it closes, on its own or with Restore All, after a restart too; a stop of any kind of tab keeps its recovery")
    }

    static func main() async throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--quit-send" {
            print(QuitRequest.send(to: CommandLine.arguments[2], wait: 2)); return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--quit-listen" {
            var asked = 0
            let listening = QuitRequest.listen(app: CommandLine.arguments[2], work: { asked += 1; return asked == 1 ? "Restore All is under way" : nil }, quit: { exit(0) })
            print("listening"); fflush(stdout)
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { exit(3) }
            withExtendedLifetime(listening) { NSApplication.shared.run() }
        }
        _ = NSApplication.shared
        try workspaceTests()
        try await recapTests()
        try await restoreTests()
        try await saveWorkspaceTests()
        precondition(SessionStatus.resolve(liveProvider: .codex, phase: nil) == .running)
        precondition(SessionStatus.resolve(liveProvider: nil, phase: nil) == nil)
        precondition(SessionStatus.resolve(liveProvider: .claude, phase: "paused") == .attention)
        precondition(SessionStatus.resolve(liveProvider: .claude, phase: "paused", operationIsNewer: true) == .paused)
        precondition(SessionStatus.resolve(liveProvider: nil, phase: "running", operationIsNewer: true) == .running)
        precondition(SessionStatus.resolve(liveProvider: .claude, phase: "ready") == .pausing)
        // A Claude row drops one leading Claude title mark, once, at the row's
        // name boundary. Other rows, and symbols people type, are untouched.
        let nameModel = SessionPanelModel()
        let nameCases: [(String, AgentProvider?, String)] = [
            ("✳ mobile", .claude, "mobile"), ("◐ intermission", .claude, "intermission"), ("✶ billing", .claude, "billing"),
            ("· docs", .claude, "docs"), ("✳ ✅ release", .claude, "✅ release"), ("✅ release", .claude, "✅ release"),
            ("✓ reviewed", .claude, "✓ reviewed"), ("❤ family", .claude, "❤ family"), ("■ build", .claude, "■ build"),
            ("✳docs", .claude, "✳docs"), ("✳ ", .claude, "✳ "), ("✳ mobile", nil, "✳ mobile"),
            ("◐ notes", .codex, "◐ notes"), ("intermission | work", .codex, "intermission | work"), ("~/projects/docs", nil, "~/projects/docs")]
        nameModel.update(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: nameCases.enumerated().map { index, item in
            GhosttyTab(id: "n\(index)", name: item.0, terminals: [Terminal(id: "nt\(index)", cwd: "/w", provider: item.1, sessionID: item.1 == .claude ? "ns\(index)" : nil)])
        })]), reset: true)
        for (session, item) in zip(nameModel.sessions, nameCases) {
            precondition(SessionPanelRow.displayName(session, operation: nil) == item.2, "Displayed \(item.0)")
        }
        print("PASS: Claude’s title activity mark is not shown as part of a session name")
        // The menu-bar icon and the shortcut close the window only when it's in front of
        // you; open behind another app, or closed, they bring it forward.
        precondition(SessionPanelController.toggle(open: true, inFront: true) == .close)
        precondition(SessionPanelController.toggle(open: true, inFront: false) == .show)
        precondition(SessionPanelController.toggle(open: false, inFront: false) == .show)
        print("PASS: the icon closes the window in front of you and brings it forward otherwise")
        // The window ends where the list does, top edge kept, up to the screen's height.
        do {
            let visible = NSRect(x: 0, y: 0, width: 1512, height: 944)
            let frame = NSRect(x: 300, y: 100, width: 760, height: 700)
            let fitted = SessionPanelController.fittedFrame(frame, listHeight: 500, chrome: 52, visible: visible)
            precondition(fitted.height == 552 && fitted.maxY == frame.maxY && fitted.width == 760, "\(fitted)")
            let tall = SessionPanelController.fittedFrame(frame, listHeight: 1500, chrome: 52, visible: visible)
            precondition(tall.height == 944 && tall.minY == 0, "Capped at the screen, kept on it: \(tall)")
            let tiny = SessionPanelController.fittedFrame(frame, listHeight: 40, chrome: 52, visible: visible)
            precondition(tiny.height == 200, "Never smaller than 200")
        }
        print("PASS: the window's height follows the list, up to the screen's")
        // The menu bar's Restart All and Save All (⌘S) act only while the window is on
        // screen: with it closed, the list behind them isn't current.
        do {
            let controller = SessionPanelController(store: SessionStore(preview: Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: realisticTabs(NSHomeDirectory()))])),
                pause: PauseCoordinator(directory: FileManager.default.temporaryDirectory.appendingPathComponent("menu-" + UUID().uuidString)),
                settings: SettingsStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("menu-" + UUID().uuidString + ".json")))
            precondition(!controller.canSaveAll && !controller.canRestartAll, "Window closed: both off")
        }
        print("PASS: the menu bar's Restart All and Save All are off while the window is closed")
        // Recording a shortcut takes only keys typed in Settings: one typed in another
        // window (⌘1 or ⌘W in the Intermission window) goes to that window untouched.
        let commandW = NSEvent.ModifierFlags.command
        precondition(ShortcutRecorder.step(inRecorderWindow: false, keyCode: UInt16(kVK_ANSI_W), flags: commandW, characters: "w") == .passThrough)
        precondition(ShortcutRecorder.step(inRecorderWindow: false, keyCode: UInt16(kVK_DownArrow), flags: [], characters: nil) == .passThrough)
        precondition(ShortcutRecorder.step(inRecorderWindow: true, keyCode: UInt16(kVK_Escape), flags: [], characters: nil) == .cancel)
        precondition(ShortcutRecorder.step(inRecorderWindow: true, keyCode: UInt16(kVK_DownArrow), flags: [], characters: nil) == .beep)
        if case .record(let shortcut) = ShortcutRecorder.step(inRecorderWindow: true, keyCode: UInt16(kVK_ANSI_I), flags: [.command, .shift], characters: "i") {
            precondition(shortcut == .standard)
        } else { preconditionFailure("⇧⌘I in Settings is recorded") }
        print("PASS: recording a shortcut ignores keys typed in another window")
        // Disconnecting must leave no mouse-reporting characters behind. The host is
        // asked to detach the tab's own tmux client first (it turns the modes off
        // itself); only when that fails is the join ended here, and then the tab's modes
        // are turned off directly.
        do {
            final class Steps: @unchecked Sendable { var list: [String] = [] }
            func path(asked: Bool, exits: Bool, ends: Bool) async -> (Reconnect.EndPath, [String]) {
                let steps = Steps()
                let result = await Reconnect.endJoin(
                    askHost: { steps.list.append("ask"); return asked },
                    exitedByItself: { steps.list.append("wait"); return exits },
                    terminate: { steps.list.append("terminate"); return ends })
                return (result, steps.list)
            }
            let graceful = await path(asked: true, exits: true, ends: true)
            precondition(graceful.0 == .graceful && graceful.1 == ["ask", "wait"], "Graceful: nothing ended here: \(graceful.1)")
            let refused = await path(asked: false, exits: true, ends: true)
            precondition(refused.0 == .ended && refused.1 == ["ask", "terminate"], "\(refused.1)")
            let lingering = await path(asked: true, exits: false, ends: true)
            precondition(lingering.0 == .ended && lingering.1 == ["ask", "wait", "terminate"], "\(lingering.1)")
            let stuck = await path(asked: false, exits: false, ends: false)
            precondition(stuck.0 == .stuck, "A job still running is left alone")
            // The reset only once the tab's own shell is in front again; a program that
            // took the tab (vim) is never reset.
            let promptShell = ShellIdentity(pid: 500, start: "Sun Nov 22 08:00:00 2026", name: "zsh")
            let atShell = [Reconnect.Row(pid: 500, ppid: 1, pgid: 500, stat: "Ss+", start: "Sun Nov 22 08:00:00 2026", tty: "ttys009", args: "-zsh")]
            let vimInFront = [Reconnect.Row(pid: 500, ppid: 1, pgid: 500, stat: "Ss", start: "Sun Nov 22 08:00:00 2026", tty: "ttys009", args: "-zsh"),
                              Reconnect.Row(pid: 610, ppid: 500, pgid: 610, stat: "S+", start: "Sun Nov 22 09:00:00 2026", tty: "ttys009", args: "vim notes")]
            var resets = 0
            precondition(Reconnect.resetIfAtPrompt(atShell, shell: promptShell, tty: "/dev/ttys009") { resets += 1 } && resets == 1)
            precondition(!Reconnect.resetIfAtPrompt(vimInFront, shell: promptShell, tty: "/dev/ttys009") { resets += 1 } && resets == 1,
                         "Another program in front: no reset")
            precondition(!Reconnect.resetIfAtPrompt([], shell: promptShell, tty: "/dev/ttys009") { resets += 1 } && resets == 1, "Shell gone: no reset")
            // The reset reaches the terminal as output, mouse reporting first.
            var master: Int32 = 0, slave: Int32 = 0
            var name = [CChar](repeating: 0, count: 128)
            precondition(openpty(&master, &slave, &name, nil, nil) == 0)
            defer { close(master); close(slave) }
            let ttyPath = String(cString: name)
            var raw = termios(); tcgetattr(slave, &raw); cfmakeraw(&raw); tcsetattr(slave, TCSANOW, &raw)
            Reconnect.resetTerminalModes(tty: ttyPath)
            var buffer = [UInt8](repeating: 0, count: 512)
            let count = read(master, &buffer, buffer.count)
            let written = String(decoding: buffer.prefix(max(0, count)), as: UTF8.self)
            for code in ["[?1000l", "[?1002l", "[?1003l", "[?1006l", "[?2004l", "[?1049l", "[?25h"] {
                precondition(written.contains("\u{1B}" + code), "Missing \(code) in \(written.debugDescription)")
            }
            precondition(written.unicodeScalars.filter { $0 == "\u{1B}" }.count >= 10 && !written.contains("\n"), "Escape codes only")
            Reconnect.resetTerminalModes(tty: "/etc/passwd")  // Only a terminal is ever written to.
            // The connection as the host sees it, both ends, link-local
            // interface dropped (it differs between machines).
            precondition(Reconnect.hostView(lsof: "p14811\nf3\nn192.168.1.20:54321->192.168.1.5:22\n") == "192.168.1.5:22->192.168.1.20:54321")
            precondition(Reconnect.hostView(lsof: "p1\nf3\nn*:22\n") == nil)
            precondition(Reconnect.hostView(lsof: "p1\nf3\nn1.1.1.1:5->2.2.2.2:22\nf4\nn1.1.1.1:6->2.2.2.2:22\n") == nil, "Two connections: refused")
            precondition(Reconnect.hostView(lsof: "p1\nf3\nnevil$(x):5->2.2.2.2:22\n") == nil, "Only address characters reach the host's shell")
            // A connection over IPv6 link-local.
            precondition(Reconnect.hostView(lsof: "p24471\nf5\nn[fe80:f::ccf:393b:9d73:9302]:60921->[fe80:f::1021:9954:1b1e:a688]:22\n")
                         == "[fe80::1021:9954:1b1e:a688]:22->[fe80::ccf:393b:9d73:9302]:60921")
            // The host script, with fixture lsof, ps and tmux: it detaches only when
            // exactly one sshd serves exactly this connection and exactly one tmux
            // client descends from it.
            hostScript: do {
            let fixture = URL(fileURLWithPath: "/tmp/ih-" + String(UUID().uuidString.prefix(8)))
            defer { try? FileManager.default.removeItem(at: fixture) }
            let bin = fixture.appendingPathComponent("bin"), sockets = fixture.appendingPathComponent("s/tmux-\(getuid())")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: sockets, withIntermediateDirectories: true)
            let socketPath = sockets.appendingPathComponent("default").path
            let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { raw in
                let bytes = Array(socketPath.utf8.prefix(raw.count - 1)); raw.copyBytes(from: bytes + [0])
            }
            defer { close(socketFD) }
            // A sandbox that denies binding a socket skips this part, not the run.
            guard socketFD >= 0, withUnsafePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }) == 0 else {
                print("SKIP: the host-script fixture (binding its socket was denied: errno \(errno))")
                break hostScript
            }
            func tool(_ name: String, _ body: String) throws {
                let url = bin.appendingPathComponent(name)
                try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
                chmod(url.path, 0o755)
            }
            let f = fixture.path
            try tool("lsof", "cat \(f)/lsof.txt\n")
            try tool("ps", "awk -v p=\"$4\" '$1 == p { print $2 }' \(f)/ppid.txt\n")
            try tool("tmux", """
            case "$2" in */\(fixture.lastPathComponent)/*) ;; *) exit 0;; esac
            case "$3" in list-clients) cat \(f)/clients.txt;; detach-client) echo "$5" >> \(f)/detached.txt;; esac

            """)
            let want = "[fe80::1]:22->[fe80::9]:54321"
            func host(lsof: String, ppids: String, clients: String) throws -> (String, String) {
                try lsof.write(toFile: f + "/lsof.txt", atomically: true, encoding: .utf8)
                try ppids.write(toFile: f + "/ppid.txt", atomically: true, encoding: .utf8)
                try clients.write(toFile: f + "/clients.txt", atomically: true, encoding: .utf8)
                try? FileManager.default.removeItem(atPath: f + "/detached.txt")
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = ["-s", "--", want]
                process.environment = ["PATH": bin.path + ":/usr/bin:/bin", "INTERMISSION_TMUX": bin.path + "/tmux",
                                       "TMUX_TMPDIR": fixture.appendingPathComponent("s").path, "HOME": f]
                let input = Pipe(), output = Pipe()
                process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
                try process.run()
                input.fileHandleForWriting.write(Data(Reconnect.hostDetachScript.utf8)); try input.fileHandleForWriting.close()
                let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                return (said, (try? String(contentsOfFile: f + "/detached.txt", encoding: .utf8)) ?? "")
            }
            let ours = "p100\ncsshd-session\nf7\nn[fe80:b::1]:22->[fe80:b::9]:54321\n"
            let chain = "300 200\n200 100\n100 1\n400 250\n250 101\n101 1\n"
            // One connection, one client: detached, alone.
            var (said, detached) = try host(lsof: ours, ppids: chain, clients: "300 /dev/ttys003\n")
            precondition(said.contains("client /dev/ttys003") && detached == "/dev/ttys003\n", "\(said) \(detached)")
            // Same port from another machine: only this connection's client.
            (said, detached) = try host(lsof: ours + "p101\ncsshd-session\nf8\nn[fe80:b::1]:22->[fe80:b::7]:54321\n", ppids: chain,
                                        clients: "300 /dev/ttys003\n400 /dev/ttys004\n")
            precondition(detached == "/dev/ttys003\n", "Another machine's client untouched: \(detached)")
            // Two clients under one connection: refused, nothing detached.
            (said, detached) = try host(lsof: ours, ppids: chain + "310 100\n", clients: "300 /dev/ttys003\n310 /dev/ttys005\n")
            precondition(said.contains("refused") && detached.isEmpty, "\(said) \(detached)")
            // No sshd for this connection, or not an sshd: refused, nothing detached.
            (said, detached) = try host(lsof: "p100\ncsshd-session\nf7\nn[fe80:b::1]:22->[fe80:b::9]:54322\n", ppids: chain, clients: "300 /dev/ttys003\n")
            precondition(said.contains("refused") && detached.isEmpty)
            (said, detached) = try host(lsof: "p100\ncnc\nf7\nn[fe80:b::1]:22->[fe80:b::9]:54321\n", ppids: chain, clients: "300 /dev/ttys003\n")
            precondition(said.contains("refused") && detached.isEmpty)
            }
        }
        print("PASS: a disconnect asks the host to detach its client first, and otherwise turns the tab's terminal modes off")
        // A disconnected-tab record saved before changedAt (or the other later fields)
        // existed must still read back, or the whole saved list would be dropped.
        do {
            let old = #"{"t-devbox":{"terminalID":"t-devbox","tty":"/dev/ttys002","join":{"command":"/x/hop mobile","host":"devbox"}}}"#
            let decoded = try? JSONDecoder().decode([String: DetachedJoin].self, from: Data(old.utf8))
            let record = decoded?["t-devbox"]
            precondition(record?.changedAt == 0 && record?.shell == nil && record?.agent == nil
                         && record?.joinPID == nil && record?.joinStart == nil && record?.join.host == "devbox", "\(String(describing: decoded))")
            let full = DetachedJoin(terminalID: "t", tty: "/dev/ttys000", shell: ShellIdentity(pid: 1, start: "Sun Nov 22 08:00:00 2026", name: "zsh"),
                                    join: RemoteJoin(command: "/x/hop api", host: "devbox"), agent: .codex, joinPID: 9, joinStart: "s", changedAt: 42)
            let roundTrip = try? JSONDecoder().decode(DetachedJoin.self, from: JSONEncoder().encode(full))
            precondition(roundTrip == full, "Every field still round-trips")
            // Loaded by the coordinator as it starts.
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("old-detached-" + UUID().uuidString)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? Data(old.utf8).write(to: directory.appendingPathComponent("detached.joins"))
            precondition(PauseCoordinator(directory: directory).detached["t-devbox"]?.join.command == "/x/hop mobile", "Old records survive a restart")
            // The other fields added since: a tab and a workspace tab saved before them.
            let terminal = try? JSONDecoder().decode(Terminal.self, from: Data(#"{"id":"t","cwd":"/"}"#.utf8))
            precondition(terminal != nil && terminal?.remote == nil && terminal?.detached == nil && terminal?.agentActivity == nil)
            let tab = try? JSONDecoder().decode(WorkspaceSnapshot.Tab.self, from: Data(#"{"title":"t","cwd":"/"}"#.utf8))
            precondition(tab != nil && tab?.rejoin == nil && tab?.detached == nil)
        }
        print("PASS: disconnected-tab records, tabs and saved tabs written before newer fields still read back")
        // The marks left of each icon: the halftone disc, and the two other styles.
        // Every number finite and inside the 28-point
        // square; ready never moves; thinking and needs-you do.
        do {
            func inside(_ marks: [MarkPrimitive]) -> Bool {
                !marks.isEmpty && marks.allSatisfy { mark in
                    mark.numbers.allSatisfy(\.isFinite) && {
                        switch mark {
                        case .disc(let x, let y, let r, let a): return x - r >= 0 && x + r <= 28 && y - r >= 0 && y + r <= 28 && r > 0 && a >= 0 && a <= 1
                        case .fill(let points, let a):
                            return a >= 0 && a <= 1 && points.allSatisfy { $0.x >= 0 && $0.x <= 28 && $0.y >= 0 && $0.y <= 28 }
                        case .stroke(let points, let w, let a):
                            // The whole line, its rounded width included.
                            let h = w / 2
                            return a >= 0 && a <= 1 && points.allSatisfy { $0.x >= h && $0.x <= 28 - h && $0.y >= h && $0.y <= 28 - h }
                        }
                    }()
                }
            }
            precondition(Halftone.points.count > 40 && AgentSpinner.side == 28, "\(Halftone.points.count) dots in 28 pt")
            do {  // The default, read from an empty store, not this Mac's own choice.
                let suite = "intermission-default-" + UUID().uuidString
                let empty = UserDefaults(suiteName: suite)!
                defer { empty.removePersistentDomain(forName: suite) }
                precondition(MarkStyle.stored(in: empty) == .halftone, "The dots by default")
            }
            // The Shape style's lobes, 1.5× the base shape's depth in every state.
            func radialSwing(_ marks: [MarkPrimitive]) -> Double {
                guard case .fill(let points, _)? = marks.last else { return 0 }
                let r = points.map { (Double($0.x) - 14) * (Double($0.x) - 14) + (Double($0.y) - 14) * (Double($0.y) - 14) }.map { $0.squareRoot() }
                return (r.max() ?? 0) - (r.min() ?? 0)
            }
            precondition(MorphMark.thinkingDepth == 1.5)
            let baseFirst = 8.2 - 8.2 * (1 - 0.09) / (1 + 0.09), deeperFirst = 8.2 - 8.2 * (1 - 0.135) / (1 + 0.135)
            precondition(abs(radialSwing(MorphMark.marks(.thinking, t: 0)) - deeperFirst) < 0.05 && deeperFirst > 1.4 * baseFirst,
                         "Thinking swings \(radialSwing(MorphMark.marks(.thinking, t: 0)))")
            // Then ready and needs-you too.
            precondition(abs(radialSwing(MorphMark.marks(.ready, t: 0)) - (8 - 8 * (1 - 0.135) / (1 + 0.135))) < 0.05,
                         "Ready \(radialSwing(MorphMark.marks(.ready, t: 0)))")
            let needsRadius = 7.2 + 1.3 * Halftone.breathe(0.5, 1.6)
            precondition(abs(radialSwing(MorphMark.marks(.needsYou, t: 0.5)) - (needsRadius - needsRadius * (1 - 0.105) / (1 + 0.105))) < 0.05,
                         "Needs you \(radialSwing(MorphMark.marks(.needsYou, t: 0.5)))")
            // The wave's heights, one 2.2 pt line for every state.
            let wave = (0..<60).flatMap { WaveMark.marks(.thinking, t: Double($0) / 10) }
            let blip = (0..<16).flatMap { WaveMark.marks(.needsYou, t: Double($0) / 10) }
            func span(_ marks: [MarkPrimitive]) -> Double {
                let ys = marks.flatMap { mark -> [Double] in if case .stroke(let p, _, _) = mark { return p.map { Double($0.y) } }; return [] }
                return (ys.max() ?? 0) - (ys.min() ?? 0)
            }
            precondition(span(wave) > 6 && span(wave) < 9 && span(blip) > 5 && span(blip) < 7, "wave \(span(wave)), blip \(span(blip))")
            precondition([.thinking, .ready, .needsYou].allSatisfy { kind in
                WaveMark.marks(kind, t: 0.3).allSatisfy { if case .stroke(_, let w, _) = $0 { return w == 2.2 }; return false } })
            for style in MarkStyle.allCases {
                for kind in [AgentSpinner.Kind.thinking, .ready, .needsYou] {
                    for t in stride(from: 0.0, through: 6.0, by: 0.37) {
                        precondition(inside(AgentSpinner.marks(kind, t: t, style: style)), "\(style) \(kind) at \(t)")
                    }
                }
                precondition(AgentSpinner.marks(.ready, t: 0, style: style) == AgentSpinner.marks(.ready, t: 3.7, style: style), "\(style): ready is still")
                precondition(AgentSpinner.marks(.thinking, t: 0.3, style: style) != AgentSpinner.marks(.thinking, t: 0.9, style: style), "\(style): thinking moves")
                precondition(AgentSpinner.marks(.needsYou, t: 0.2, style: style) != AgentSpinner.marks(.needsYou, t: 0.4, style: style), "\(style): needs-you moves")
                precondition(AgentSpinner.stillSeconds(.ready, style: style) == 0)
            }
            // The chosen style: a choice switches the marks at once and is kept; a
            // stored value it doesn't know means the dots.
            do {
                let suite = "intermission-marks-" + UUID().uuidString
                let defaults = UserDefaults(suiteName: suite)!
                defer { defaults.removePersistentDomain(forName: suite) }
                defaults.set("sparkles", forKey: MarkStyleStore.key)
                precondition(MarkStyleStore(defaults: defaults).style == .halftone, "Unknown stored value: the dots, the default")
                let store = MarkStyleStore(defaults: defaults)
                store.style = .waveform
                precondition(defaults.string(forKey: MarkStyleStore.key) == "waveform" && MarkStyleStore(defaults: defaults).style == .waveform, "Kept")
                let before = MarkStyle.current
                defer { MarkStyle.current = before }
                MarkStyle.current = .waveform
                let wave = AgentSpinner.marks(.thinking, t: 0.5)
                MarkStyle.current = .m3
                precondition(AgentSpinner.marks(.thinking, t: 0.5) != wave && AgentSpinner.marks(.thinking, t: 0.5) == MorphMark.marks(.thinking, t: 0.5),
                              "Switching changes the marks drawn")
            }
            // Halftone ready is the same at every instant; the view also pins it to 0.
            precondition(AgentSpinner.marks(.ready, t: 0) == AgentSpinner.marks(.ready, t: 5))
            // Needs you: the outer ring only, centre empty, one blink then steady.
            let ring = Halftone.needsYou(1.0)
            precondition(!ring.isEmpty && ring.allSatisfy { (($0.x - 14) * ($0.x - 14) + ($0.y - 14) * ($0.y - 14)).squareRoot() > 0.72 * 10.6 - 1e-9 })
            precondition(Halftone.needsYou(1.0) == Halftone.needsYou(1.7), "Holds steady between blinks")
            precondition(Halftone.needsYou(0.4)[0].alpha < 0.3, "The blink dims it")
            // Thinking: each dot on its own breath, so the disc twinkles.
            precondition(Set(Halftone.thinking(1.3).map(\.alpha)).count > 10)
            // The colours, light and dark.
            func hex(_ k: AgentSpinner.Kind, _ dark: Bool) -> String {
                let c = AgentSpinner.colour(k, dark: dark)
                return String(format: "%02X%02X%02X", Int((c.red * 255).rounded()), Int((c.green * 255).rounded()), Int((c.blue * 255).rounded()))
            }
            precondition([hex(.thinking, false), hex(.thinking, true), hex(.ready, false), hex(.ready, true), hex(.needsYou, false), hex(.needsYou, true)]
                         == ["2F6DA0", "7AB0E0", "4A4A50", "A3A3AB", "C25A0A", "EE8A3E"])
        }
        print("PASS: the halftone marks (and the two other styles) stay inside their 28 pt square, ready holds still, thinking and needs-you move, in their colours")
        // A tab closed during a read gives "Can’t get item 6 of every tab… Invalid
        // index." That read is retried, and a passing failure keeps the sessions already
        // on screen.
        precondition(GhosttyReader.isTransient(-1719) && GhosttyReader.isTransient(-1728))
        precondition(!GhosttyReader.isTransient(-1743) && !GhosttyReader.isTransient(-1712) && !GhosttyReader.isTransient(nil))
        precondition(SessionStore.keepsLastInventory(hasInventory: true, consecutiveFailures: 1))
        precondition(SessionStore.keepsLastInventory(hasInventory: true, consecutiveFailures: 2))
        precondition(!SessionStore.keepsLastInventory(hasInventory: true, consecutiveFailures: 3))
        precondition(!SessionStore.keepsLastInventory(hasInventory: false, consecutiveFailures: 1))
        print("PASS: a tab closing mid-read is retried and never blanks the session list")
        // A pause cut short by the conversation continuing is Running again, with Pause
        // and a note, not a dead-end Try Again.
        var continued = PauseSnapshot(surfaceID: "s-docs", phase: "running", activities: [], summary: "", detail: "Running",
            name: "docs", identity: PauseIdentity(provider: .claude, sessionID: "s-docs", cwd: "/w"))
        continued.notice = "Not saved: the session continued after the save request."
        let continuedRow = PanelSession(window: GhosttyWindow(id: "w", tabs: []), tab: GhosttyTab(id: "h", name: "docs",
            terminals: [Terminal(id: "t-h", cwd: "/w", provider: .claude, sessionID: "s-docs")]), operationID: "s-docs")
        let shownContinued = SessionRowPresentation(session: continuedRow, operation: continued, capturedAt: 0)
        precondition(shownContinued.status == .running && shownContinued.action == .pause)
        precondition(shownContinued.activity == continued.notice)
        print("PASS: an interrupted pause returns to Running with Pause and says why")
        // A launcher (Python) that runs Codex as a child on the same terminal still gets
        // its icon; ps rows mirror a real tab.
        let wrappedRows = """
          94308 40911 ttys001 /Users/me/work/lib/.venv/bin/python3
          94310 94308 ttys001 /Users/me/work/lib/.venv/bin/python3
          94313 94308 ttys001 /opt/homebrew/bin/codex
          99999 94308 ttys009 /opt/homebrew/bin/claude
          50000 1 ttys001 /opt/homebrew/bin/claude
        """
        precondition(AgentProcess.wrappedProviders([94308: "ttys001"], psOutput: wrappedRows) == [94308: .codex])
        let mixed = wrappedRows + "\n  94314 94308 ttys001 /opt/homebrew/bin/claude"
        precondition(AgentProcess.wrappedProviders([94308: "ttys001"], psOutput: mixed).isEmpty, "Two kinds stay unlabelled")
        print("PASS: an agent run by a launcher on the same terminal is identified; ambiguous ones are not")
        // Right after a pause the row must not flash into Saved sessions for one
        // refresh. A passing foreground process mismatches the shell fingerprint.
        do {
            let (fixtureInventory, fixtureOperations) = retainedDocsFixture("paused")
            var justPaused = fixtureOperations.values.first { $0.phase == "paused" }!
            let now = Date().timeIntervalSince1970
            justPaused.pausedAt = now - 1
            let original = fixtureInventory.windows[0].tabs[0].terminals[0]
            let passing = Terminal(id: original.id, cwd: original.cwd, pid: 777, tty: original.tty,
                                   processStart: "Tue Nov 17 06:30:00 2026", processCommand: "git")
            precondition(justPaused.matchesRetainedShell(passing, now: now), "Same tab within seconds of the pause")
            precondition(!justPaused.matchesRetainedShell(passing, now: now + 20), "Later, the exact shell is required")
            var occupied = passing; occupied.provider = .claude; occupied.sessionID = "someone-else"
            precondition(!justPaused.matchesRetainedShell(occupied, now: now), "Never over another agent")
            let flashModel = SessionPanelModel()
            let flashTab = GhosttyTab(id: "docs", name: "~/projects/docs", terminals: [passing])
            flashModel.update(Inventory(running: true, windows: [GhosttyWindow(id: "window", tabs: [flashTab])]),
                              operations: [justPaused.surfaceID: justPaused], reset: true)
            precondition(flashModel.savedConversations.isEmpty && flashModel.openSessions.count == 1)
        }
        print("PASS: a just-paused session stays in its tab’s row through the exit’s passing refresh")
        let panel = SessionPanelModel()
        // Sessions, not plain tabs: only listed rows take the keyboard.
        let tabA = GhosttyTab(id: "a", name: "one", terminals: [Terminal(id: "w/a", cwd: "/w", provider: .claude)])
        let tabB = GhosttyTab(id: "b", name: "two", terminals: [Terminal(id: "w/b", cwd: "/w", provider: .claude)])
        let tabC = GhosttyTab(id: "c", name: "three", terminals: [Terminal(id: "w/c", cwd: "/w", provider: .claude)])
        func inventory(_ tabs: [GhosttyTab]) -> Inventory {
            Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: tabs)])
        }
        // Every listed tab takes the keyboard, plain ones too.
        let plainModel = SessionPanelModel()
        plainModel.update(inventory([GhosttyTab(id: "p", name: "~", terminals: [Terminal(id: "t-p", cwd: "/w")]), tabB]), reset: true)
        plainModel.moveSelection(1)
        precondition(plainModel.selectedID == "t-p")
        panel.update(inventory([tabA, tabB]), reset: true)
        panel.moveSelection(1)
        precondition(panel.selectedID == "w/a")
        panel.update(inventory([tabB, tabC]))
        // A closed tab leaves Open Tabs at once.
        precondition(panel.sessions.map(\.id) == ["w/b", "w/c"] && panel.sessions.allSatisfy(\.present))
        precondition(panel.selectedID == nil, "A closed tab takes its selection with it")
        panel.moveSelection(1)
        precondition(panel.selectedID == "w/b")
        panel.update(inventory([tabB, tabC]), reset: true)
        precondition(panel.sessions.count == 2 && panel.selectedID == nil)
        // Return resolves only through rows on screen; a selected tab that closes clears
        // the selection.
        do {
            let hiding = SessionPanelModel()
            hiding.update(inventory([GhosttyTab(id: "h", name: "work", terminals: [Terminal(id: "t-h", cwd: "/w", provider: .claude)])]), reset: true)
            hiding.moveSelection(1)
            precondition(hiding.selectedID == "t-h")
            hiding.update(inventory([GhosttyTab(id: "k", name: "other", terminals: [Terminal(id: "t-k", cwd: "/w")])]))
            precondition(hiding.selectedID == nil && !hiding.selectableSessions.contains { $0.id == "t-h" })
        }
        print("PASS: status freshness, stable panel ordering, stale rows and keyboard selection")
        // Every tab is listed, not only sessions; Ghostty's own state is a banner
        // instead.
        do {
            let home = NSHomeDirectory()
            let plain = GhosttyTab(id: "plain", name: "~", terminals: [Terminal(id: "t-plain", cwd: home)])
            let codex = GhosttyTab(id: "codex", name: "notes", terminals: [Terminal(id: "t-codex", cwd: home, provider: .codex)])
            let listed = SessionPanelModel()
            listed.update(inventory(realisticTabs(home) + [plain, codex]), reset: true)
            precondition(listed.openSessions.map { SessionPanelRow.displayName($0, operation: nil) } == ["mobile", "billing", "api", "ops", "intermission", "~", "notes"])
            precondition(SessionPanel.banner(nil) == "Reading Ghostty…")
            precondition(SessionPanel.banner(Inventory(running: false, windows: [])) == "Ghostty isn’t running")
            precondition(SessionPanel.banner(Inventory(running: true, windows: [])) == "Ghostty has no windows open")
            precondition(SessionPanel.banner(inventory([plain])) == nil, "One plain tab is listed under Tabs, no banner")
            // Paused and Autosaved rows read the same way, last save first.
            let at = Date().timeIntervalSince1970 - 60
            let snap = WorkspaceSnapshot(capturedAt: at - 30, windows: [.init(tabs: [.init(title: "~", cwd: home)])])
            var ended = snap; ended.endedAt = at
            let rec = RestoreRecord(snapshot: snap.capturedAt, plan: RestorePlan.make(snap, openConversations: [], folderExists: { _ in true }), now: 0)
            let pausedRow = RestoreOffer(snapshot: snap, record: rec, source: .saved)
            let autoRow = RestoreOffer(snapshot: ended, record: rec)
            precondition(pausedRow.saidWhen == RestoreOffer.day(snap.capturedAt) && autoRow.saidWhen == RestoreOffer.day(at))
            precondition(autoRow.saidWhen.hasPrefix("Today at ") && !autoRow.summary.contains("Ghostty closed"))
            precondition(SessionPanel.autosaveNote(savedAt: at, error: nil)?.text == autoRow.saidWhen, "The live row uses the same line")
        }
        print("PASS: every Ghostty tab is listed under Tabs; Ghostty’s own state is a banner; Paused and Autosaved show the same time line")

        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settingsURL = temporary.appendingPathComponent("settings.json")
        let preferences = SettingsStore(url: settingsURL)
        precondition(!preferences.preparation(.claude).enabled)
        precondition(preferences.preparation(.codex).instruction.isEmpty)
        preferences.update(.claude, PreparationSettings(enabled: true, instruction: "custom preparation"))
        preferences.update(.codex, PreparationSettings(enabled: false, instruction: "keep my text"))
        let reloaded = SettingsStore(url: settingsURL)
        precondition(reloaded.preparation(.claude).instruction == "custom preparation")
        precondition(reloaded.preparation(.codex).instruction == "keep my text")
        precondition(!reloaded.preparation(.codex).enabled)
        let malformed = temporary.appendingPathComponent("invalid.json")
        try Data("invalid settings".utf8).write(to: malformed)
        let invalid = SettingsStore(url: malformed)
        precondition(invalid.error != nil)
        invalid.update(.claude, PreparationSettings(enabled: true, instruction: "must not overwrite"))
        let unchanged = try String(contentsOf: malformed, encoding: .utf8)
        precondition(unchanged == "invalid settings")
        var externallyEdited = try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: settingsURL))
        externallyEdited.enabledSessions = ["external-allowlist"]
        try JSONEncoder().encode(externallyEdited).write(to: settingsURL)
        reloaded.update(.codex, PreparationSettings(enabled: false, instruction: "keep my text"))
        let afterExternalEdit = try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: settingsURL))
        precondition(afterExternalEdit.enabledSessions == ["external-allowlist"])
        print("PASS: generic defaults, persistence, external allowlist merge and invalid-settings preservation")
        // Settings → Before Pausing: the Claude Code card and the Codex card each write
        // only their own agent, through the same save.
        do {
            let file = temporary.appendingPathComponent("cards-settings.json")
            let store = SettingsStore(url: file)
            store.update(.codex, PreparationSettings(enabled: false, instruction: "codex text", timeoutMinutes: 45))
            BeforePausingPane.binding(store, .claude, \.enabled).wrappedValue = true
            BeforePausingPane.binding(store, .claude, \.instruction).wrappedValue = "write your notes"
            BeforePausingPane.binding(store, .claude, \.timeoutMinutes).wrappedValue = 20
            precondition(store.preparation(.claude) == PreparationSettings(enabled: true, instruction: "write your notes", timeoutMinutes: 20))
            precondition(store.preparation(.codex) == PreparationSettings(enabled: false, instruction: "codex text", timeoutMinutes: 45),
                         "The Claude Code card leaves Codex alone")
            BeforePausingPane.binding(store, .codex, \.instruction).wrappedValue = "wrap up"
            BeforePausingPane.binding(store, .codex, \.enabled).wrappedValue = true
            let onDisk = SettingsStore(url: file)
            precondition(onDisk.preparation(.codex) == PreparationSettings(enabled: true, instruction: "wrap up", timeoutMinutes: 45))
            precondition(onDisk.preparation(.claude) == PreparationSettings(enabled: true, instruction: "write your notes", timeoutMinutes: 20),
                         "The Codex card leaves Claude Code alone, on disk too")
            // An edit made elsewhere survives a card's save (merge with the latest file).
            var edited = try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: file))
            edited.rejoinCommands = ["hop"]
            try JSONEncoder().encode(edited).write(to: file)
            BeforePausingPane.binding(store, .claude, \.timeoutMinutes).wrappedValue = 25
            precondition(AppSettings.rejoinCommands(at: file) == ["hop"])
            precondition(SettingsSection.allCases == [.general, .status, .beforePausing] && SettingsRedesignView(store: store).section == .general,
                         "Opens on the first page in the sidebar, General")
            // The shortcut: ⇧⌘I until changed; changed, or turned off, it's kept in the file
            // beside the other settings, and an edit elsewhere in the file survives.
            precondition(store.value.effectiveMenuShortcut == .standard && MenuShortcut.standard.symbols == ["⇧", "⌘", "I"])
            let recorded = MenuShortcut.from(keyCode: UInt16(kVK_ANSI_K), flags: [.option, .shift], characters: "k")
            precondition(recorded?.symbols == ["⌥", "⇧", "K"], "\(String(describing: recorded))")
            store.setMenuShortcut(recorded)
            let reread = SettingsStore(url: file)
            precondition(reread.value.effectiveMenuShortcut == recorded, "kept in the file")
            precondition(AppSettings.rejoinCommands(at: file) == ["hop"], "the rest of the file is kept")
            store.setMenuShortcut(nil)
            precondition(store.value.effectiveMenuShortcut == nil && SettingsStore(url: file).value.effectiveMenuShortcut == nil, "turned off stays off")
            precondition(BeforePausingPane.binding(store, .claude, \.timeoutMinutes).wrappedValue == 25)
            // Only keys that can't be ordinary typing: ⌘, ⌃ or ⌥ with a real key.
            precondition(MenuShortcut.from(keyCode: UInt16(kVK_ANSI_I), flags: [.shift], characters: "I") == nil)
            precondition(MenuShortcut.from(keyCode: UInt16(kVK_ANSI_I), flags: [], characters: "i") == nil)
            precondition(MenuShortcut.from(keyCode: UInt16(kVK_Escape), flags: [.command], characters: "\u{1b}") == nil)
            precondition(MenuShortcut.from(keyCode: UInt16(kVK_Shift), flags: [.command, .shift], characters: "") == nil)
            precondition(MenuShortcut.from(keyCode: UInt16(kVK_F5), flags: [.control], characters: "\u{F708}")?.symbols == ["⌃", "F5"])
            precondition(MenuShortcut.from(keyCode: UInt16(kVK_Space), flags: [.command, .option], characters: " ")?.symbols == ["⌥", "⌘", "Space"])
            // Registered with macOS and let go again.
            let hotKey = GlobalHotKey()
            if hotKey.register(.standard) { hotKey.unregister() }
            precondition(hotKey.register(nil), "off registers nothing")
        }
        // Setup asks the app to quit, from another process; only the app knows whether it
        // can. One stand-in for the app, busy the first time, and one for setup.
        do {
            let app = FileManager.default.temporaryDirectory.appendingPathComponent("Intermission-\(UUID().uuidString).app")
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            func start(_ arguments: [String]) throws -> (Process, Pipe) {
                let child = Process(), output = Pipe()
                child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                child.arguments = arguments; child.standardOutput = output
                try child.run()
                return (child, output)
            }
            func ask(_ path: String) throws -> String {
                let (child, output) = try start(["--quit-send", path])
                child.waitUntilExit()
                return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .newlines)
            }
            let (standIn, output) = try start(["--quit-listen", app.path])
            precondition(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self) == "listening\n")
            let other = try ask(app.path + ".other"), first = try ask(app.path)
            if first == "none" {
                standIn.terminate()
                print("SKIP: this environment has no notifications between processes, so the quit request wasn't tried")
            } else {
                precondition(other == "none", "Another copy isn't asked")
                precondition(first == "busy(\"Restore All is under way\")" && standIn.isRunning, first)
                let second = try ask(app.path)
                precondition(second == "quitting", second)
                standIn.waitUntilExit()
                precondition(standIn.terminationStatus == 0)
            }
        }
        // A settings file written by hand needs only what it changes.
        do {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("by-hand-\(UUID().uuidString).json")
            for (text, commands, on) in [("{\"rejoinCommands\": [\"hop\"]}", ["hop"], false), ("{}", [], false),
                                         ("{\"providers\": {\"claude\": {\"enabled\": true, \"instruction\": \"wrap up\"}}}", [], true)] {
                try Data(text.utf8).write(to: file)
                let store = SettingsStore(url: file)
                precondition(store.error == nil && store.preparation(.claude).enabled == on && store.preparation(.claude).timeoutMinutes == 30, text)
                precondition(AppSettings.rejoinCommands(at: file) == commands, text)
            }
        }
        // Wrap-up on with no instruction is called out in its card, as Pause refuses it;
        // and a field changed here never overwrites another field edited elsewhere.
        do {
            func warns(_ enabled: Bool, _ text: String) -> Bool {
                BeforePausingPane.instructionWarning(PreparationSettings(enabled: enabled, instruction: text)) != nil
            }
            precondition(warns(true, "") && warns(true, "  \n\t "), "Empty or blank: warned")
            precondition(!warns(true, "write your notes\nthen stop") && !warns(false, ""), "Multi-line text, or wrap-up off: no warning")
            precondition(BeforePausingPane.instructionWarning(PreparationSettings(enabled: true, instruction: "")) == "Enter an instruction, or turn wrap-up off.")
            let file = temporary.appendingPathComponent("field-merge-settings.json")
            let store = SettingsStore(url: file)
            store.update(.claude, PreparationSettings(enabled: true, instruction: "write your notes", timeoutMinutes: 30))
            var outside = try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: file))
            outside.providers["claude"]?.instruction = "edited elsewhere"
            try JSONEncoder().encode(outside).write(to: file)
            BeforePausingPane.binding(store, .claude, \.timeoutMinutes).wrappedValue = 45
            let after = SettingsStore(url: file).preparation(.claude)
            precondition(after.instruction == "edited elsewhere" && after.timeoutMinutes == 45 && after.enabled, "\(after)")
        }
        print("PASS: Settings warns when wrap-up is on with no instruction, and a change keeps fields edited elsewhere")
        // A single wrong "not running" read can file a run that never ended; its row
        // must not stick. One row, the newest workspace.
        do {
            func run(launched: TimeInterval?, captured: TimeInterval, reason: WorkspaceSnapshot.EndReason? = nil) -> WorkspaceSnapshot {
                var snapshot = WorkspaceSnapshot(ghosttyLaunchedAt: launched, capturedAt: captured, windows: [])
                snapshot.endedAt = captured
                snapshot.endReason = reason
                return snapshot
            }
            let thisLaunch: TimeInterval = 1_795_301_605
            let sameRun = run(launched: thisLaunch + 0.4, captured: 1_795_420_707)  // filed later by the same Ghostty, no reason
            let earlier = run(launched: 1_795_200_000, captured: 1_795_301_000)          // another Ghostty's
            precondition(RestoreController.offeredRun([sameRun], runningSince: thisLaunch) == nil, "Same Ghostty still running: the live autosave is the row")
            precondition(RestoreController.offeredRun([sameRun, earlier], runningSince: thisLaunch) == earlier,
                         "A legacy run of this Ghostty is passed over for another Ghostty's")
            let unknownLaunch = run(launched: nil, captured: 1_795_420_707)
            precondition(RestoreController.offeredRun([unknownLaunch], runningSince: thisLaunch) == nil, "Filed after this Ghostty started: not offered")
            precondition(RestoreController.offeredRun([sameRun, earlier], runningSince: nil) == sameRun, "Ghostty closed: the newest")
            // This Ghostty's last window closed is a real end.
            let closed = run(launched: thisLaunch, captured: 1_795_430_000, reason: .lastWindowClosed)
            precondition(RestoreController.offeredRun([closed, sameRun, earlier], runningSince: thisLaunch) == closed,
                         "Last window closed, Ghostty still up: offered, the newest")
            let quit = run(launched: thisLaunch, captured: 1_795_430_000, reason: .processEnded)
            precondition(RestoreController.offeredRun([quit, earlier], runningSince: thisLaunch) == quit)
            // Quit Ghostty with 6 tabs, open it, close it again: the autosave of the one
            // tab never overwrites the six.
            var six = run(launched: thisLaunch, captured: 1_795_817_607, reason: .processEnded)
            six.windows = [.init(tabs: [
                .init(title: "~", cwd: "/Users/a", rejoin: RemoteJoin(command: "hop mobile", host: "devbox"), detached: true),
                .init(title: "intermission", cwd: "/Users/a/projects/intermission", provider: .claude,
                      conversation: .init(provider: .claude, id: "i", cwd: "/Users/a/projects/intermission", paused: true))])]
            var oneShell = run(launched: 1_795_817_630, captured: 1_795_817_634, reason: .processEnded)
            oneShell.windows = [.init(tabs: [.init(title: "~", cwd: "/Users/a")])]
            precondition(RestoreController.offeredRun([oneShell, six], runningSince: nil) == six, "Ghostty closed: the 6 tabs stay the row")
            precondition(RestoreController.offeredRun([oneShell, six], runningSince: 1_795_817_700) == six, "Ghostty reopened: the 6 tabs stay the row")
            precondition(RestoreController.offeredRun([oneShell, six], runningSince: nil) { $0 == six } == oneShell,
                         "Once the 6 tabs were reopened, the newest wins again")
            var twoSessions = oneShell
            twoSessions.windows = six.windows
            precondition(RestoreController.offeredRun([twoSessions, six], runningSince: nil) == twoSessions, "A newer run with sessions: the newest")
            precondition(RestoreController.offeredRun([oneShell], runningSince: nil) == oneShell, "Only plain shells ever: still offered")
            // Filing a run: only when it really ended, and why.
            let notRunning = Inventory(running: false, windows: [])
            precondition(WorkspaceSnapshotStore.ends(notRunning, recentLaunch: thisLaunch) { _ in false } == nil,
                         "One \"not running\" read while that Ghostty runs: not an end")
            precondition(WorkspaceSnapshotStore.ends(notRunning, recentLaunch: thisLaunch) { _ in true } == .processEnded, "Its process gone: ended")
            precondition(WorkspaceSnapshotStore.ends(Inventory(running: true, windows: []), recentLaunch: thisLaunch) { _ in false } == .lastWindowClosed,
                         "Ghostty up with no windows: ended")
            precondition(!GhosttyRunning.runEnded(launchedAt: thisLaunch, runningStart: thisLaunch + 0.85), "Same process start: still running")
            precondition(GhosttyRunning.runEnded(launchedAt: thisLaunch, runningStart: thisLaunch + 3600), "Another start: ended")
            precondition(GhosttyRunning.runEnded(launchedAt: thisLaunch, runningStart: nil), "No Ghostty: ended")
            precondition(!GhosttyRunning.runEnded(launchedAt: nil, runningStart: nil) && !GhosttyRunning.runEnded(launchedAt: nil, runningStart: thisLaunch),
                         "Not knowing which Ghostty ran it: a \"not running\" read ends nothing")
            precondition(WorkspaceSnapshotStore.ends(notRunning, recentLaunch: nil) == nil)

            // Integrated, store → controller → menu, each also after Intermission reloads.
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("offer-by-end-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: base) }
            func tabs(_ cwd: String, at time: TimeInterval, launch: TimeInterval) -> WorkspaceSnapshot {
                WorkspaceSnapshot(ghosttyLaunchedAt: launch, capturedAt: time, windows: [.init(tabs: [
                    .init(title: "ops", cwd: cwd, provider: .claude,
                          conversation: .init(provider: .claude, id: "33333333-0000-4000-8000-00000000000" + String(cwd.count % 10), cwd: cwd, paused: false)),
                    .init(title: "~", cwd: "/")])])
            }
            func shown(_ store: WorkspaceSnapshotStore, launch: TimeInterval, _ inventory: Inventory) -> [RestoreOffer] {
                let controller = RestoreController(workspace: store, ghostty: FakeGhostty(), launchDate: { launch }, verifyFor: 0)
                controller.refresh(inventory)
                let model = SessionPanelModel()
                model.restores = controller.offers
                return model.shownRestores
            }
            let up = Inventory(running: true, windows: [])
            // (a) Last window closed with older history: that workspace is the row.
            do {
                let dir = base.appendingPathComponent("last-window")
                let store = WorkspaceSnapshotStore(directory: dir)
                _ = try store.observe(tabs("/usr", at: 1000, launch: 100))
                _ = try store.observe(nil, endedBecause: .processEnded)
                _ = try store.observe(tabs("/tmp", at: 3000, launch: 300))
                let reason = WorkspaceSnapshotStore.ends(up, recentLaunch: store.recentLaunch) { _ in false }
                precondition(reason == .lastWindowClosed)
                _ = try store.observe(nil, endedBecause: reason)
                for (label, s) in [("live", store), ("reloaded", WorkspaceSnapshotStore(directory: dir))] {
                    let rows = shown(s, launch: 300, up)
                    precondition(rows.count == 1 && rows[0].source == .autosaved, "\(label): \(rows.map(\.source))")
                    precondition(rows[0].snapshot.windows.first?.tabs.first?.cwd == "/tmp", "\(label): the window just closed, not the older run")
                }
            }
            // (b) A run filed on one wrong "not running" read (no reason, this
            // Ghostty's) is passed over for the live autosave.
            do {
                let dir = base.appendingPathComponent("stale")
                let store = WorkspaceSnapshotStore(directory: dir)
                _ = try store.observe(tabs("/usr", at: 1000, launch: 100))
                _ = try store.observe(nil, endedBecause: .processEnded)
                _ = try store.observe(tabs("/tmp", at: 3000, launch: 300))
                _ = try store.observe(nil)   // a legacy filing: no reason
                _ = try store.observe(tabs("/private", at: 4000, launch: 300))
                let live = Inventory(running: true, windows: [.init(id: "w", tabs: [])])
                for (label, s) in [("live", store), ("reloaded", WorkspaceSnapshotStore(directory: dir))] {
                    let rows = shown(s, launch: 300, live)
                    let cwds = rows.compactMap { $0.snapshot.windows.first?.tabs.first?.cwd }
                    precondition(cwds == ["/usr"], "\(label): never the stale run; the newest that really ended: \(cwds)")
                }
            }
        }
        print("PASS: Saved Tabs offers a run by how it ended: its last window closed or its Ghostty quit, else only another Ghostty's")
        print("PASS: Settings' Claude Code and Codex cards each save only their own agent, merged with the latest file")

        // A tab running `hop mobile`, a zsh script whose ssh child joins a window on
        // devbox, shows as "on devbox", is kept in the workspace, and Resume All types
        // `hop mobile` again.
        do {
            // The process tree as ps gives it (pid, ppid, tty); each process's real
            // arguments as the kernel holds them.
            let hopPS = """
              77600 77598 ttys000
              14811 77600 ttys000
              24701 14811 ttys000
              30000 77600 ttys005
              30001 1 ttys006
              30002 1 ttys007
              30003 1 ttys008
              30004 1 ttys009
              30005 1 ttys010
              30006 1 ttys011
              30007 1 ttys012
            """
            typealias Args = RemoteJoin.ProcessArgs
            let hopScript = "/Users/me/.local/bin/hop"
            let hopArgs: [Int32: Args] = [
                77600: Args(executable: "/bin/zsh", argv: ["-zsh"]),
                14811: Args(executable: "/bin/zsh", argv: ["/bin/zsh", hopScript, "mobile"]),
                24701: Args(executable: "/usr/bin/ssh", argv: ["ssh", "-t", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
                                                              "-o", "ServerAliveCountMax=3", "devbox", "~/.local/bin/hop mobile"]),
                30000: Args(executable: "/usr/bin/vim", argv: ["vim", "notes.md"]),
                30001: Args(executable: "/opt/homebrew/bin/node", argv: ["npm", "run", "dev"]),
                30002: Args(executable: "/usr/bin/ssh", argv: ["ssh", "-p", "2222", "me@build.example.com"]),
                30003: Args(executable: "/usr/bin/ssh", argv: ["ssh", "build.example.com", "rm", "-rf", "/tmp/x"]),
                30004: Args(executable: "/usr/bin/ssh", argv: ["ssh", "-t", "box", "tmux", "attach", "-t", "main"]),
                30005: Args(executable: "/opt/homebrew/bin/tmux", argv: ["tmux", "attach", "-t", "work"]),
                30006: Args(executable: "/opt/homebrew/bin/mosh", argv: ["mosh", "-p", "60001", "me@far", "--", "tmux", "a"]),
                30007: Args(executable: "/bin/zsh", argv: ["/bin/zsh", hopScript, "mobile"])]
            let candidates: [Int32: String] = [14811: "ttys000", 30000: "ttys005", 30001: "ttys006", 30002: "ttys007",
                                               30003: "ttys008", 30004: "ttys009", 30005: "ttys010", 30006: "ttys011", 30007: "ttys012"]
            let found = RemoteJoin.parse(candidates, psOutput: hopPS, args: hopArgs, rejoinCommands: ["hop"])
            // The exact script, by its full path, not whichever `hop` a new shell finds.
            precondition(found[14811] == RemoteJoin(command: hopScript + " mobile", host: "devbox"), "\(String(describing: found[14811]))")
            precondition(found[14811]?.label == "on devbox")
            precondition(found[30000] == nil && found[30001] == nil, "vim and a dev server are never re-run")
            precondition(found[30002] == RemoteJoin(command: "/usr/bin/ssh -p 2222 me@build.example.com", host: "build.example.com"))
            precondition(found[30003] == nil, "an ssh that runs a command over there is not a session to rejoin")
            precondition(found[30004]?.host == "box" && found[30004]?.command == "/usr/bin/ssh -t box tmux attach -t main")
            precondition(found[30005] == RemoteJoin(command: "/opt/homebrew/bin/tmux attach -t work", host: nil) && found[30005]?.label == "in tmux")
            precondition(found[30006]?.host == "far")
            // A named command with no ssh under it yet still rejoins, just unplaced.
            precondition(found[30007] == RemoteJoin(command: hopScript + " mobile", host: nil) && found[30007]?.label == "attached elsewhere")
            // Without `hop` named in settings, the product knows nothing of it.
            precondition(RemoteJoin.parse(candidates, psOutput: hopPS, args: hopArgs, rejoinCommands: [])[14811] == nil)
            // A plain login shell, `zsh -c`, and a script by a relative path join nothing.
            precondition(RemoteJoin.detect(Args(executable: "/bin/zsh", argv: ["-zsh"])) == nil)
            precondition(RemoteJoin.detect(Args(executable: "/bin/zsh", argv: ["zsh", "-c", "ssh devbox"])) == nil)
            precondition(RemoteJoin.detect(Args(executable: "/bin/zsh", argv: ["zsh", "./hop", "mobile"]), rejoinCommands: ["hop"]) == nil)

            // Only the whole attach is accepted; anything chained, substituted or quoted
            // and the tab comes back a plain shell.
            func ssh(_ words: String...) -> Args { Args(executable: "/usr/bin/ssh", argv: ["ssh"] + words) }
            func tmux(_ words: String...) -> Args { Args(executable: "/opt/homebrew/bin/tmux", argv: ["tmux"] + words) }
            let refused: [Args] = [
                ssh("host", "tmux", "attach", "-t", "main", ";", "printf", "REVIEW_EXTRA"),
                ssh("host", "tmux", "attach", "-t", "main;", "printf", "REVIEW_EXTRA"),
                ssh("host", "tmux", "attach", "-t", "main", "&&", "printf", "REVIEW_EXTRA"),
                ssh("host", "tmux", "attach", "-t", "$(printf main)"),
                ssh("host", "tmux", "attach", "-t", "`printf main`"),
                ssh("host", "tmux attach -t main; printf REVIEW_EXTRA"),
                ssh("host", "tmux", "attach", "-t", "main", "extra"),
                ssh("host", "screen", "-r", "main", "printf"),
                ssh("host", "hop", "mobile;", "rm", "-rf", "/tmp/x"),
                ssh("host", "hop", "my croft"),
                ssh("host", "~/.local/bin/hop mobile"),
                tmux("attach", "-t", "main", ";", "new-window", "-d", "printf"),
                tmux("attach", "-t", "main", "\\;", "new-window"),
                tmux("attach", "-t", "team work"),
                tmux("attach", "-t", "'main'"),
                tmux("new-session", "-A", "-s", "main"),
                Args(executable: "/bin/zsh", argv: ["/bin/zsh", hopScript, "my croft"]),
                Args(executable: "/bin/zsh", argv: ["/bin/zsh", hopScript, "mobile", "|", "tee", "x"]),
                Args(executable: "/bin/zsh", argv: ["/bin/zsh", "/Users/me/My Scripts/hop", "mobile"]),
                Args(executable: "/bin/zsh", argv: ["/bin/zsh", hopScript, "=ls"])]
            for args in refused {
                precondition(RemoteJoin.detect(args, rejoinCommands: ["hop"]) == nil, "Refused: \(args.argv)")
            }
            let accepted: [(Args, String)] = [
                (ssh("host"), "/usr/bin/ssh host"),
                (ssh("-t", "host", "tmux", "attach", "-t", "main"), "/usr/bin/ssh -t host tmux attach -t main"),
                (ssh("host", "tmux", "a", "-d", "-t", "main:2"), "/usr/bin/ssh host tmux a -d -t main:2"),
                (ssh("host", "screen", "-r", "main"), "/usr/bin/ssh host screen -r main"),
                (ssh("host", "hop", "mobile"), "/usr/bin/ssh host hop mobile"),
                (tmux("-L", "hop", "attach", "-t", "mobile"), "/opt/homebrew/bin/tmux -L hop attach -t mobile"),
                (tmux("attach-session"), "/opt/homebrew/bin/tmux attach-session")]
            for (args, command) in accepted {
                let join = RemoteJoin.detect(args, rejoinCommands: ["hop"])
                precondition(join?.command == command, "Accepted: \(args.argv) → \(String(describing: join))")
                precondition(RemoteJoin.isSafeToType(command, rejoinCommands: ["hop"]))
            }
            // Checked again before typing: an older or hand-edited save can't slip a
            // chained command through; an autosave's `hop mobile` (saved before the full
            // path was kept) still rejoins by name.
            precondition(RemoteJoin.isSafeToType("hop mobile", rejoinCommands: ["hop"]))
            precondition(!RemoteJoin.isSafeToType("hop mobile", rejoinCommands: []), "No longer named in settings: not typed")
            for bad in ["ssh host tmux attach -t main ; printf REVIEW_EXTRA", "ssh host tmux attach -t main && x", "hop $(x)",
                        "ssh -t devbox '~/.local/bin/hop' mobile", "tmux attach -t main \\; new-window", "ssh host rm -rf /tmp/x",
                        "hop  mobile", "", "hop mobile\nrm x", "tmux kill-server"] {
                precondition(!RemoteJoin.isSafeToType(bad, rejoinCommands: ["hop"]), "Not typed: \(bad)")
            }

            // Plain words alone aren't a join. ssh options that run or control something
            // are refused; only options that just connect are allowed, mosh and et near
            // none.
            for bad in ["/usr/bin/ssh -o RemoteCommand=/usr/bin/true host", "/usr/bin/ssh -oRemoteCommand=/usr/bin/true host",
                        "/usr/bin/ssh -o PermitLocalCommand=yes -o LocalCommand=/usr/bin/true host", "/usr/bin/ssh -O exit host",
                        "ssh -o RemoteCommand /usr/bin/true host", "ssh -o ProxyCommand=x host", "ssh -o ProxyJump=a host",
                        "ssh -J jump host", "ssh -L 8080:x:80 host", "ssh -R 1:x:2 host", "ssh -D 1080 host", "ssh -W x:22 host",
                        "ssh -F /tmp/config host", "ssh -S /tmp/sock host", "ssh -M host", "ssh -N host", "ssh -f host",
                        "ssh -G host", "ssh -s host sftp", "ssh -tO exit host", "ssh -o Include=/tmp/x host", "ssh -o Match=all host",
                        "ssh -p 22x host", "ssh -Z host", "mosh --ssh=x host", "mosh --predict=always host", "et -t 22:22 host",
                        "et --jumphost=x host", "ssh -o LogLevel=ERROR", "ssh -l -O host"] {
                precondition(!RemoteJoin.isSafeToType(bad, rejoinCommands: ["hop"]), "Not typed: \(bad)")
                precondition(RemoteJoin.detect(Args(executable: String(bad.split(separator: " ")[0]).hasPrefix("/") ? String(bad.split(separator: " ")[0]) : "/usr/bin/" + bad.split(separator: " ")[0],
                    argv: bad.split(separator: " ").map(String.init)), rejoinCommands: ["hop"]) == nil, "Not a rejoin: \(bad)")
            }
            for good in ["ssh -t -q host", "ssh -tq host tmux attach -t main", "ssh -p 2222 -l me host", "ssh -i /Users/me/.ssh/key host",
                         "ssh -o ConnectTimeout=10 -o ServerAliveInterval=15 host hop mobile", "ssh -oBatchMode=yes host",
                         "ssh -o LogLevel ERROR host", "ssh -o serveralivecountmax=3 host", "mosh --port=60001 host", "mosh -p 60001 host",
                         "et -p 2022 host"] {
                precondition(RemoteJoin.isSafeToType(good, rejoinCommands: ["hop"]), "Typed: \(good)")
            }
            // A live tab still rejoins: hop's own ssh carries options that are read only
            // for the host and never typed again.
            precondition(RemoteJoin.detect(Args(executable: "/bin/zsh", argv: ["/bin/zsh", "/Users/me/.local/bin/hop", "mobile"]),
                children: [Args(executable: "/usr/bin/ssh", argv: ["ssh", "-t", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=10", "-o",
                    "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "devbox", "~/.local/bin/hop", "mobile"])],
                rejoinCommands: ["hop"]) == RemoteJoin(command: "/Users/me/.local/bin/hop mobile", host: "devbox"))

            // A restore journal saved before the check (or a setting changed since): the
            // command is checked at the send, with the settings of that moment; the
            // journal's states are kept and the tab opens as a plain shell.
            do {
                let unsafe = RestorePlan(windows: [.init(tabs: [
                    RestorePlan.Tab(title: "work", folder: "/w", command: "ssh host tmux attach -t main ';' printf REVIEW_EXTRA"),
                    RestorePlan.Tab(title: "mobile", folder: "/m", command: "'claude' --resume 'c9'; printf EXTRA",
                                    conversation: .init(provider: .claude, id: "c9", cwd: "/m", paused: true))], selectedTab: nil)], skipped: [])
                let old = try JSONDecoder().decode(RestoreRecord.self, from: JSONEncoder().encode(RestoreRecord(snapshot: 1000, plan: unsafe, now: 2000)))
                let previous = WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1000, windows: [.init(tabs: [.init(title: "work", cwd: "/w")])])
                let offer = RestoreOffer.candidate(previous: previous, record: .found(old), inventory: Inventory(running: true, windows: []),
                                                   folderExists: { _ in true }, now: 3000)!
                precondition(offer.record.plan == unsafe, "The found journal is used as it was saved")
                let ghost = FakeGhostty()
                let result = try RestoreRunner.run(record: offer.record, ghostty: ghost, save: { _ in }, verifyFor: 0, now: { 5000 }, sleep: { _ in },
                                                   rejoinCommands: ["hop"])
                precondition(ghost.typed == [nil, "'claude' --resume 'c9'"], "\(ghost.typed)")
                precondition(result.items[0].state == .created && result.items[0].note == RestoreRunner.refusedNote)
                if let terminal = result.items[0].terminalID {
                    precondition(result.notes[terminal] == RestoreRunner.refusedNote, "The plain shell’s row says why")
                } else { preconditionFailure("The refused tab was created with a terminal") }
                precondition(!ghost.typed.contains { $0?.contains("REVIEW_EXTRA") == true || $0?.contains("EXTRA") == true })

                // `hop` dropped from settings between planning and sending.
                let planned = RestorePlan.make(WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1000, windows: [.init(tabs: [
                    .init(title: "mobile on devbox", cwd: "/", rejoin: RemoteJoin(command: "/Users/me/.local/bin/hop mobile", host: "devbox"))])]),
                    openConversations: [], folderExists: { _ in true }, rejoinCommands: ["hop"])
                precondition(planned.windows[0].tabs[0].command == "/Users/me/.local/bin/hop mobile")
                let removed = FakeGhostty()
                _ = try RestoreRunner.run(record: RestoreRecord(snapshot: 1000, plan: planned, now: 2000), ghostty: removed, save: { _ in },
                                          verifyFor: 0, now: { 5000 }, sleep: { _ in }, rejoinCommands: [])
                precondition(removed.typed == [nil], "No longer in settings: opened as a plain shell")
                let kept = FakeGhostty()
                _ = try RestoreRunner.run(record: RestoreRecord(snapshot: 1000, plan: planned, now: 2000), ghostty: kept, save: { _ in },
                                          verifyFor: 0, now: { 5000 }, sleep: { _ in }, rejoinCommands: ["hop"])
                precondition(kept.typed == ["/Users/me/.local/bin/hop mobile"])

                // Requested or uncertain items are still never sent again.
                var stopped = RestoreRecord(snapshot: 1000, plan: unsafe, now: 2000)
                stopped.items[0].state = .uncertain
                let never = FakeGhostty()
                let after = try RestoreRunner.run(record: stopped, ghostty: never, save: { _ in }, verifyFor: 0, now: { 5000 }, sleep: { _ in },
                                                  rejoinCommands: ["hop"])
                precondition(never.calls.isEmpty && after.items[0].state == .uncertain)
            }
            print("PASS: ssh options that run or control anything are refused, and a saved restore’s commands are checked again at the send")

            // The kernel's own arguments, read for a real process: a spaced
            // argument and a quote stay one word each, the script keeps its
            // path, and such a tab is declined rather than mangled.
            do {
                let folder = temporary.appendingPathComponent("argv fidelity")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let script = folder.appendingPathComponent("hop")
                try Data("sleep 5\n".utf8).write(to: script)
                let child = Process()
                child.executableURL = URL(fileURLWithPath: "/bin/sh")
                child.arguments = [script.path, "team work", "q'uote"]
                try child.run()
                defer { child.terminate() }
                var read: RemoteJoin.ProcessArgs?
                for _ in 0..<50 { read = RemoteJoin.readArgs(child.processIdentifier); if read?.argv.count == 4 { break }; usleep(20_000) }
                // macOS's /bin/sh hands itself over to bash or dash, so the
                // running program may read as either; the arguments are the test.
                precondition(read?.argv == ["/bin/sh", script.path, "team work", "q'uote"]
                             && ["/bin/sh", "/bin/bash", "/bin/dash", "/bin/zsh"].contains(read?.executable ?? ""), "\(String(describing: read))")
                precondition(RemoteJoin.detect(read!, rejoinCommands: ["hop"]) == nil, "A spaced path, spaces or quotes: declined")
                precondition(RemoteJoin.parseProcArgs([]) == nil && RemoteJoin.parseProcArgs([0, 0, 0, 0, 47, 0]) == nil)
            }
            // Settings: only plain command names count.
            let rejoinURL = temporary.appendingPathComponent("rejoin-settings.json")
            try Data(#"{"version":1,"providers":{},"enabledSessions":[],"rejoinCommands":["hop","/bin/rm","a b",""]}"#.utf8).write(to: rejoinURL)
            precondition(AppSettings.rejoinCommands(at: rejoinURL) == ["hop"])
            precondition(AppSettings.rejoinCommands(at: temporary.appendingPathComponent("none.json")) == [])

            // The workspace keeps it, and Resume All rejoins it; vim's tab comes back a plain shell.
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let remoteInventory = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [
                GhosttyTab(id: "devbox", name: "◑ mobile on devbox", terminals: [Terminal(id: "t-devbox", cwd: home, pid: 14811, tty: "/dev/ttys000",
                    processCommand: "/bin/zsh", remote: found[14811])]),
                GhosttyTab(id: "ops", name: "✳ ops", terminals: [Terminal(id: "t-ops", cwd: home + "/projects/ops", provider: .claude,
                    sessionID: "11111111-0000-4000-8000-000000000000", sessionCwd: home + "/projects/ops", executable: home + "/.local/bin/claude")]),
                GhosttyTab(id: "notes", name: "vim notes.md", terminals: [Terminal(id: "t-notes", cwd: home + "/code", pid: 30000, tty: "/dev/ttys005",
                    processCommand: "vim")])])])
            let remoteSnapshot = WorkspaceSnapshot.capture(remoteInventory, operations: [:], ghosttyLaunchedAt: 1, now: 1794890000)!
            let savedTabs = remoteSnapshot.windows[0].tabs
            precondition(savedTabs[0].rejoin == RemoteJoin(command: hopScript + " mobile", host: "devbox") && savedTabs[0].provider == nil
                && savedTabs[0].conversation == nil && savedTabs[0].title == "mobile on devbox")
            precondition(savedTabs[2].rejoin == nil)
            // Kept through a round trip to disk.
            let encoded = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(remoteSnapshot))
            precondition(encoded == remoteSnapshot)
            // An older snapshot, written before remote tabs, still reads.
            precondition((try? JSONDecoder().decode(WorkspaceSnapshot.Tab.self, from: Data(#"{"title":"x","cwd":"/"}"#.utf8))) != nil)
            let remotePlan = RestorePlan.make(remoteSnapshot, openConversations: [], home: home, folderExists: { _ in true }, rejoinCommands: ["hop"])
            let rejoinTab = remotePlan.windows[0].tabs[0]
            precondition(rejoinTab.command == hopScript + " mobile" && rejoinTab.conversation == nil && rejoinTab.note == nil
                && rejoinTab.folder == home && rejoinTab.title == "mobile on devbox")
            precondition(GhosttyScripting.input(rejoinTab) == hopScript + " mobile\r")
            // A save holding a chained command is restored as a plain shell.
            var tampered = remoteSnapshot
            tampered.windows[0].tabs[0].rejoin = RemoteJoin(command: "ssh host tmux attach -t main ; printf REVIEW_EXTRA", host: "host")
            precondition(RestorePlan.make(tampered, openConversations: [], home: home, folderExists: { _ in true }, rejoinCommands: ["hop"]).windows[0].tabs[0].command == nil)
            precondition(remotePlan.windows[0].tabs[2].command == nil, "vim is not re-run")
            precondition(remotePlan.resumes == 1 && remotePlan.rejoins == 1)
            // A workspace of only a remote tab is still worth offering.
            let onlyRemote = WorkspaceSnapshot(capturedAt: 1, windows: [.init(tabs: [savedTabs[0]])])
            precondition(RestorePlan.make(onlyRemote, openConversations: [], home: home, folderExists: { _ in true }, rejoinCommands: ["hop"]).rejoins == 1)

            // The row: "on server", the far side's Claude mark dropped; no Pause, and
            // Pause All passes it by without it blocking "safe to quit".
            let remoteModel = SessionPanelModel()
            remoteModel.update(remoteInventory, reset: true)
            let remoteRow = remoteModel.openSessions[0]
            precondition(SessionPanelRow.displayName(remoteRow, operation: nil) == "mobile", "The place is on its second line, not twice")
            precondition(remoteRow.tab.provider == nil, "No provider guessed from the title")
            let remotePause = PauseCoordinator(directory: temporary.appendingPathComponent("remote-pause"))
            precondition(!remotePause.canPrepare(remoteRow, settings: reloaded) && !remotePause.canRestart(remoteRow))
            precondition(WorkspaceSaver.runningAgents(remoteInventory) == ["ops"])
            // A remote tab alone never turns Pause All on.
            precondition(!SessionPanel.canPauseAll([remoteRow], pause: remotePause, settings: reloaded))

            // A remote Claude tab keeps Claude's icon, with a mark that it's remote. The
            // host is asked what runs in that session; the title is never used.
            precondition(RemoteJoin(command: "hop mobile", host: "devbox").sessionName == "mobile")
            precondition(RemoteJoin(command: "tmux attach -t work").sessionName == "work")
            precondition(RemoteJoin(command: "ssh -t box tmux attach -t main:2", host: "box").sessionName == "main")
            precondition(RemoteJoin(command: "ssh devbox", host: "devbox").sessionName == nil)
            precondition(RemoteJoin(command: "ssh -t devbox '~/.local/bin/hop' mobile", host: "devbox").sessionName == "mobile")
            // A host's answer, as the probe prints it.
            let hostAnswer = """
            P\t/private/tmp/tmux-501/hop\tapi\t/dev/ttys002
            P\t/private/tmp/tmux-501/hop\tbilling\t/dev/ttys001
            P\t/private/tmp/tmux-501/hop\tmobile\t/dev/ttys000
            ttys000  S+   caffeinate
            ttys000  Ss+  claude
            ttys000  S+   npm exec @playwright/mcp@0.0.83 --headless --isolated --executable-path /Applications/Google Chrome.app/Contents/MacOS/Google Chrome
            ttys000  S+   node
            ttys001  Ss+  claude
            ttys002  Ss+  /Users/me/work/lib/.venv/bin/python3
            ttys002  S+   /opt/homebrew/bin/codex
            ttys003  Ss+  /opt/homebrew/bin/tmux
            ??       Ss   /usr/sbin/sshd
            """
            precondition(RemoteAgents.agent(in: hostAnswer, session: "mobile") == .claude)
            precondition(RemoteAgents.agent(in: hostAnswer, session: "billing") == .claude)
            // A python3 launcher with codex in front → Codex.
            precondition(RemoteAgents.agent(in: hostAnswer, session: "api") == .codex, "Codex in front, under its launcher")
            precondition(RemoteAgents.agent(in: hostAnswer, session: "docs") == nil, "No such session")
            let twoServers = hostAnswer + "\nP\t/private/tmp/tmux-501/default\tmobile\t/dev/ttys004\nttys004  Ss+  claude"
            precondition(RemoteAgents.agent(in: twoServers, session: "mobile") == nil, "Two sessions of that name: ambiguous")
            // The tab joins hop's "mobile"; other tmux servers on that host can have a
            // "mobile" of their own with nobody attached. The attached one is the tab's.
            let liveTests = hostAnswer.replacingOccurrences(of: "hop\tmobile\t/dev/ttys000", with: "hop\tmobile\t/dev/ttys000\t1")
                + "\nP\t/private/tmp/tmux-501/hoptest-1-2\tmobile\t/dev/ttys003\t0\nttys003  Ss+  claude"
                + "\nP\t/private/tmp/tmux-501/hoptest-3-4\tmobile\t/dev/ttys006\t0\nttys006  Ss+  claude"
            precondition(RemoteAgents.agent(in: liveTests, session: "mobile") == .claude, "the attached session wins")
            precondition(RemoteAgents.paneTTY(in: liveTests, session: "mobile") == "ttys000")
            let twoAttached = liveTests.replacingOccurrences(of: "ttys003\t0", with: "ttys003\t1")
            precondition(RemoteAgents.agent(in: twoAttached, session: "mobile") == nil, "two attached: still ambiguous")
            let twoPanes = hostAnswer + "\nP\t/private/tmp/tmux-501/hop\tmobile\t/dev/ttys004"
            precondition(RemoteAgents.agent(in: twoPanes, session: "mobile") == nil, "Two panes: ambiguous")
            let backgrounded = "P\t/s\tmobile\t/dev/ttys000\nttys000  Ss+  zsh\nttys000  S    claude"
            precondition(RemoteAgents.agent(in: backgrounded, session: "mobile") == nil, "Claude not in front")
            precondition(RemoteAgents.agent(in: "", session: "mobile") == nil)

            // The host's own Claude list says what that pane's Claude is doing, matched
            // by the pane's tty.
            let withStates = hostAnswer + """

            A	[
            A	  {"pid": 12015, "sessionId": "a1a1a1a1-0000-4000-8000-000000000008", "status": "busy"},
            A	  {"pid": 56481, "sessionId": "b2b2b2b2-0000-4000-8000-000000000009", "status": "waiting"},
            A	  {"pid": 70000, "sessionId": "00000000-0000-4000-8000-000000000003", "status": "idle"}
            A	]
            Q	12015	ttys000
            Q	56481	ttys001
            Q	70000	??
            """
            precondition(RemoteAgents.agent(in: withStates, session: "mobile") == .claude, "The new lines don't disturb the agent read")
            precondition(RemoteAgents.activity(in: withStates, session: "mobile") == .busy)
            precondition(RemoteAgents.activity(in: withStates, session: "billing") == .waiting)
            precondition(RemoteAgents.activity(in: withStates, session: "api") == nil, "Codex reports nothing: plain green")
            precondition(RemoteAgents.activity(in: hostAnswer, session: "mobile") == nil, "A host without the list: plain green")
            // Two Claudes on one pane, one waiting and one with no status Intermission
            // knows, is unknown, not "waiting".
            let unknownBeside = hostAnswer + "\nA\t[{\"pid\": 12015, \"status\": \"waiting\"}, {\"pid\": 70001, \"status\": \"compacting\"}]"
                + "\nQ\t12015\tttys000\nQ\t70001\tttys000"
            precondition(RemoteAgents.activity(in: unknownBeside, session: "mobile") == nil, "Waiting beside an unknown status: unknown")
            let missingBeside = hostAnswer + "\nA\t[{\"pid\": 12015, \"status\": \"waiting\"}, {\"pid\": 70001}]"
                + "\nQ\t12015\tttys000\nQ\t70001\tttys000"
            precondition(RemoteAgents.activity(in: missingBeside, session: "mobile") == nil, "Waiting beside a missing status: unknown")
            let busyBeside = hostAnswer + "\nA\t[{\"pid\": 12015, \"status\": \"waiting\"}, {\"pid\": 70001, \"status\": \"busy\"}]"
                + "\nQ\t12015\tttys000\nQ\t70001\tttys000"
            precondition(RemoteAgents.activity(in: busyBeside, session: "mobile") == nil, "Waiting beside busy: unknown")
            let shellOnPane = hostAnswer + "\nA\t[{\"pid\": 12015, \"status\": \"shell\"}]\nQ\t12015\tttys000"
            precondition(RemoteAgents.activity(in: shellOnPane, session: "mobile") == .busy, "Background shell work on the host: working")
            let unknownAlone = hostAnswer + "\nA\t[{\"pid\": 12015, \"status\": \"compacting\"}]\nQ\t12015\tttys000"
            precondition(RemoteAgents.activity(in: unknownAlone, session: "mobile") == nil, "Its one Claude says something unknown: unknown")
            let twoOnPane = withStates + "\nQ\t70000\tttys000"
            precondition(RemoteAgents.activity(in: twoOnPane, session: "mobile") == nil, "Two Claudes on that pane: unknown")
            precondition(RemoteAgents.activity(in: withStates.replacingOccurrences(of: "A\t]", with: "A\t"), session: "mobile") == nil,
                         "A cut-off list: unknown")
            // The two marks: the agent's own state left of the icon, Intermission's
            // status after the name.
            precondition(AgentMark.resolve(status: nil, activity: .busy) == nil, "A plain tab has no agent mark")
            precondition(AgentMark.resolve(status: .running, activity: nil) == nil, "Codex, or a host that can't say: none")
            precondition(AgentMark.resolve(status: .running, activity: .busy) == .working)
            precondition(AgentMark.resolve(status: .running, activity: .idle) == .ready)
            precondition(AgentMark.resolve(status: .running, activity: .waiting) == .input)
            precondition(AgentMark.resolve(status: .paused, activity: .idle) == nil, "Paused: none")
            precondition(AgentMark.resolve(status: .pausing, activity: .busy) == .working, "Still shown while Intermission acts")
            precondition([AgentMark.working, .ready, .input].map(\.label) == ["Thinking", "Ready", "Needs you"])
            precondition([AgentMark.working, .ready, .input].map(\.kind) == [.thinking, .ready, .needsYou])
            precondition(StatusMark.resolve(status: nil) == nil && StatusMark.resolve(status: .attention) == nil)
            precondition(StatusMark.resolve(status: .running) == .running && StatusMark.resolve(status: .paused) == .paused)
            for status in [SessionStatus.pausing, .resuming, .restarting, .reconnecting] {
                precondition(StatusMark.resolve(status: status) == .working, "Intermission at work spins")
                precondition(StatusMark.resolve(status: status, queued: true) == .running, "Waiting its turn stays green")
            }

            // Asked at most once a minute per host, never on the read itself.
            let cache = RemoteAgentCache(interval: 60)
            var clock = Date(timeIntervalSince1970: 1_000_000)
            cache.now = { clock }
            var asked = 0
            let gate = DispatchSemaphore(value: 0)
            cache.ask = { _ in gate.wait(); asked += 1; return hostAnswer }
            precondition(cache.output(for: "devbox") == nil, "The first read doesn’t wait for the host")
            precondition(cache.output(for: "devbox") == nil, "Still asking")
            gate.signal(); cache.queue.sync {}
            precondition(asked == 1, "One ask while one is under way")
            precondition(cache.output(for: "devbox") == hostAnswer)
            clock += 30
            precondition(cache.output(for: "devbox") == hostAnswer); cache.queue.sync {}
            precondition(asked == 1, "Within the minute: no new ask")
            clock += 31
            gate.signal()
            precondition(cache.output(for: "devbox") == hostAnswer, "A stale answer is used while the next ask runs")
            cache.queue.sync {}
            precondition(asked == 2)

            // The app decorates what each helper sends: two helpers' inventories
            // (decoded afresh, as from two processes) → no badge on the first, the badge
            // on a later one, one ask per host per minute.
            do {
                let appCache = RemoteAgentCache(interval: 60)
                var appClock = Date(timeIntervalSince1970: 2_000_000)
                appCache.now = { appClock }
                var appAsks: [String] = []
                appCache.ask = { host in appAsks.append(host); return hostAnswer }
                let helperOutput = try JSONEncoder().encode(remoteInventory)
                func helperRead() throws -> Inventory { try JSONDecoder().decode(Inventory.self, from: helperOutput) }
                let first = appCache.decorate(try helperRead())
                precondition(first.windows[0].tabs[0].terminals[0].remoteAgent == nil, "The first read doesn’t wait for devbox")
                appCache.queue.sync {}
                let second = appCache.decorate(try helperRead())
                precondition(second.windows[0].tabs[0].terminals[0].remoteAgent == .claude, "A later read shows Claude")
                precondition(second.windows[0].tabs[1].terminals[0].provider == .claude && second.windows[0].tabs[2].terminals[0].remoteAgent == nil)
                for _ in 0..<5 { appClock += 5; _ = appCache.decorate(try helperRead()); appCache.queue.sync {} }
                precondition(appAsks == ["devbox"], "One ask a minute per host, not one per 5 s read: \(appAsks)")
                appClock += 60; _ = appCache.decorate(try helperRead()); appCache.queue.sync {}
                precondition(appAsks == ["devbox", "devbox"])
            }
            // A stalled ask is ended by its deadline, in the app.
            do {
                let started = Date()
                precondition(RemoteAgentCache.run("/bin/sleep", ["30"], input: Data(), timeout: 0.5) == nil)
                precondition(Date().timeIntervalSince(started) < 5, "A stalled child is terminated at its deadline")
                precondition(RemoteAgentCache.run("/bin/cat", [], input: Data("P\tx".utf8), timeout: 5) == "P\tx")
                precondition(RemoteAgentCache.askOverSSH("-oProxyCommand=x") == nil && RemoteAgentCache.askOverSSH("a b") == nil)
            }

            // The row: Claude, running, no button; still nothing for Pause All.
            var verifiedTerminal = remoteInventory.windows[0].tabs[0].terminals[0]
            verifiedTerminal.remoteAgent = RemoteAgents.agent(in: hostAnswer, session: "mobile")
            let verifiedTab = GhosttyTab(id: "devbox", name: "◑ mobile on devbox", terminals: [verifiedTerminal])
            let verifiedModel = SessionPanelModel()
            verifiedModel.update(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [verifiedTab])]), reset: true)
            let verifiedRow = verifiedModel.openSessions[0]
            precondition(verifiedRow.tab.provider == nil, "Not a local Claude: never paused or restarted from here")
            let verifiedShown = SessionRowPresentation(session: verifiedRow, operation: nil)
            precondition(verifiedShown.status == .running && verifiedShown.action == nil, "\(String(describing: verifiedShown.status))")
            precondition(SessionRowPresentation(session: remoteRow, operation: nil).status == nil, "Unverified: no dot")
            precondition(!remotePause.canPrepare(verifiedRow, settings: reloaded) && !remotePause.canRestart(verifiedRow))
            precondition(!SessionPanel.canPauseAll([verifiedRow], pause: remotePause, settings: reloaded))
            print("PASS: a remote tab is shown as Claude only when its host says Claude runs in that session, asked at most once a minute and never on the read")

            // Restart on a joined tab reconnects it: end the join in that tab, wait for
            // the prompt, type the same recorded join. Any joined tab, never Pause.
            do {
                // Which process group is ended: only the tab's foreground job, and
                // only while it is still the very join read with the tab.
                let started = "Sun Nov 22 08:47:11 2026"
                let target = Reconnect(terminalID: "t", tty: "/dev/ttys000", foreground: 14811,
                                       command: "/Users/me/.local/bin/hop mobile", processStart: started)
                let rows = Reconnect.parse("""
                  77600     1 77600 Ss   Sun Nov 22 08:00:00 2026 ttys000  -zsh
                  14811 77600 14811 S+   Sun Nov 22 08:47:11 2026 ttys000  /bin/zsh /Users/me/.local/bin/hop mobile
                  24701 14811 14811 S+   Sun Nov 22 08:47:12 2026 ttys000  ssh -t -o LogLevel=ERROR devbox ~/.local/bin/hop mobile
                  31072 31000 31072 S+   Sun Nov 22 08:30:00 2026 ttys003  claude
                """)
                precondition(rows.count == 4 && rows[1].args == "/bin/zsh /Users/me/.local/bin/hop mobile" && rows[1].start == started, "\(rows)")
                let plan = Reconnect.plan(rows, target: target)
                precondition(plan?.group == 14811 && plan?.shell == 77600, "The wrapper’s whole job, wrapper and ssh together")
                func with(_ change: (inout Reconnect) -> Void) -> Reconnect { var t = target; change(&t); return t }
                precondition(Reconnect.plan(rows, target: with { $0 = Reconnect(terminalID: "t", tty: "/dev/ttys000", foreground: 24701, command: $0.command, processStart: "Sun Nov 22 08:47:12 2026") }) == nil, "Not a job leader: nothing")
                precondition(Reconnect.plan(rows, target: with { $0 = Reconnect(terminalID: "t", tty: "/dev/ttys003", foreground: 31072, command: $0.command, processStart: "Sun Nov 22 08:30:00 2026") }) == nil, "Not the join: nothing")
                precondition(Reconnect.plan(rows, target: with { $0 = Reconnect(terminalID: "t", tty: "/dev/ttys003", foreground: 14811, command: $0.command, processStart: started) }) == nil, "Wrong tab: nothing")
                precondition(Reconnect.plan(rows, target: with { $0.processStart = nil }) == nil, "No start read: nothing")
                let strayRows = rows + Reconnect.parse("  40000 14811 14811 S    Sun Nov 22 08:47:13 2026 ttys009  ssh-helper")
                precondition(Reconnect.plan(strayRows, target: target) == nil, "A member on another terminal: nothing")
                let noShell = Reconnect.parse("""
                  500     1   500 Ss   Sun Nov 22 08:00:00 2026 ttys000  launchd-helper
                  14811 500 14811 S+   Sun Nov 22 08:47:11 2026 ttys000  /bin/zsh /Users/me/.local/bin/hop mobile
                """)
                precondition(Reconnect.plan(noShell, target: target) == nil, "Its parent isn’t the tab’s shell: nothing")
                // The pid read with the tab now belongs to a local Claude job under the
                // same shell — a reused pid. Nothing.
                let reused = Reconnect.parse("""
                  77600     1 77600 Ss   Sun Nov 22 08:00:00 2026 ttys000  -zsh
                  14811 77600 14811 S+   Sun Nov 22 09:10:00 2026 ttys000  claude --resume abc
                """)
                precondition(Reconnect.plan(reused, target: target) == nil, "A reused pid running something else is never signalled")
                let sameStartOtherProgram = Reconnect.parse("""
                  77600     1 77600 Ss   Sun Nov 22 08:00:00 2026 ttys000  -zsh
                  14811 77600 14811 S+   Sun Nov 22 08:47:11 2026 ttys000  claude
                """)
                precondition(Reconnect.plan(sameStartOtherProgram, target: target) == nil, "Not the recorded join: nothing")
                // Before escalating to KILL, the group must still be that join's.
                precondition(Reconnect.stillOurs(rows, group: 14811, target: target))
                precondition(!Reconnect.stillOurs(reused, group: 14811, target: target), "Changed hands: no KILL")
                precondition(Reconnect.runs("/bin/zsh /Users/me/.local/bin/hop mobile", "/Users/me/.local/bin/hop mobile"))
                precondition(Reconnect.runs("ssh devbox", "/usr/bin/ssh devbox") && !Reconnect.runs("ssh other", "/usr/bin/ssh devbox"))
                // Both reads must give one start time for the same process: the tab read
                // uses UTC, so this one does too; a local-time read never matches, and every
                // reconnect is refused.
                let mine = Reconnect.processes().first { $0.pid == getpid() }
                let asReadWithTab = AgentProcess.read(pids: [getpid()])[getpid()]
                if mine == nil && asReadWithTab == nil {
                    print("SKIP: this environment can't read its own process, so the two start times weren't compared")
                } else {
                    precondition(mine != nil && Reconnect.sameStart(mine?.start, asReadWithTab?.start),
                                 "\(String(describing: mine?.start)) vs \(String(describing: asReadWithTab?.start))")
                }
                // A real tab: login → -/bin/zsh → hop's zsh → ssh.
                let live = Reconnect.parse("""
                14811 77600 14811 S+   Sun Nov 22 08:47:11 2026 ttys000  /bin/zsh /Users/me/.local/bin/hop mobile
                29512 14811 14811 S+   Sun Nov 22 08:47:11 2026 ttys000  ssh -t -o LogLevel=ERROR -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 devbox ~/.local/bin/hop mobile
                77598 77597 77598 Ss   Sun Nov 22 08:00:00 2026 ttys000  /usr/bin/login -flp me /bin/bash --noprofile --norc -c exec -l /bin/zsh
                77600 77598 77600 S    Sun Nov 22 08:00:00 2026 ttys000  -/bin/zsh
                17521 63867 17521 S+   Sun Nov 22 08:47:20 2026 ttys001  /bin/zsh /Users/me/.local/bin/hop api
                """)
                let livePlan = Reconnect.plan(live, target: target)
                precondition(livePlan?.group == 14811 && livePlan?.shell == 77600, "\(String(describing: livePlan))")

                let hopJoin = RemoteJoin(command: "/Users/me/.local/bin/hop mobile", host: "devbox")
                func joinedTab(_ id: String, _ agent: AgentProvider?, _ join: RemoteJoin = hopJoin, pid: Int32 = 14811) -> Terminal {
                    Terminal(id: id, cwd: "/Users/me", pid: pid, tty: "/dev/ttys000", processStart: started, remote: join, remoteAgent: agent)
                }
                func row(_ terminal: Terminal, _ name: String) -> PanelSession {
                    let model = SessionPanelModel()
                    model.update(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [GhosttyTab(id: "tab-" + terminal.id, name: name, terminals: [terminal])])]), reset: true)
                    return model.openSessions[0]
                }
                let claudeRow = row(joinedTab("t-claude", .claude), "◑ mobile on devbox")
                let codexRow = row(joinedTab("t-codex", .codex), "api on devbox")
                let unknownRow = row(joinedTab("t-unknown", nil), "notes on devbox")
                let coordinator = PauseCoordinator(directory: temporary.appendingPathComponent("remote-reconnect"))
                coordinator.rejoinCommands = { ["hop"] }
                final class Calls: @unchecked Sendable {
                    private let lock = NSLock()
                    private var recorded: [Reconnect] = []
                    var answer: ReconnectOutcome = .done
                    var hold: UInt64 = 0
                    func add(_ call: Reconnect) { lock.lock(); recorded.append(call); lock.unlock() }
                    var list: [Reconnect] { lock.lock(); defer { lock.unlock() }; return recorded }
                }
                let calls = Calls()
                coordinator.reconnector = { target in
                    calls.add(target)
                    if calls.hold > 0 { try? await Task.sleep(nanoseconds: calls.hold) }
                    return calls.answer
                }
                for joined in [claudeRow, codexRow, unknownRow] {
                    precondition(coordinator.canRestartRemote(joined), "Claude, Codex or not known: all reconnect")
                    let offered = SessionRowPresentation(session: joined, operation: nil, remoteRestart: true)
                    precondition(offered.action == .restart, "Restart, never Pause")
                    let going = SessionRowPresentation(session: joined, operation: nil, remoteRestart: true, remoteRestarting: true)
                    precondition(going.status == .reconnecting && going.action == nil && going.activity == nil)
                    // Pause All disconnects it, so it counts for Pause All; still no
                    // Pause of its own and no local restart.
                    precondition(SessionPanel.canPauseAll([joined], pause: coordinator, settings: reloaded) && coordinator.canDetach(joined))
                    precondition(!coordinator.canPrepare(joined, settings: reloaded) && !coordinator.canRestart(joined))
                }
                precondition(SessionRowPresentation(session: claudeRow, operation: nil, remoteRestart: true).status == .running)
                precondition(SessionRowPresentation(session: unknownRow, operation: nil, remoteRestart: true).status == nil, "Not known: no dot")
                // A recorded command that isn't one Resume All would type: no Restart.
                let unsafeRow = row(joinedTab("t-unsafe", .claude, RemoteJoin(command: "/usr/bin/ssh devbox rm -rf x", host: "devbox")), "x on devbox")
                precondition(!coordinator.canRestartRemote(unsafeRow) && SessionRowPresentation(session: unsafeRow, operation: nil,
                    remoteRestart: coordinator.canRestartRemote(unsafeRow)).action == nil)
                coordinator.rejoinCommands = { [] }
                precondition(!coordinator.canRestartRemote(claudeRow), "hop no longer allowed in settings: no Restart")
                coordinator.rejoinCommands = { ["hop"] }

                // Restart All includes every joined tab, straight away (no idle
                // wait), each typing back exactly its validated recorded join.
                precondition(coordinator.restartAll([claudeRow, codexRow, unknownRow]) == 3)
                var waited = 0
                while (!coordinator.remoteRestarts.isEmpty || coordinator.batchInProgress) && waited < 200 {
                    try await Task.sleep(nanoseconds: 10_000_000); waited += 1
                }
                precondition(Set(calls.list.map(\.terminalID)) == ["t-claude", "t-codex", "t-unknown"], "\(calls.list)")
                precondition(calls.list.allSatisfy { $0.command == hopJoin.command && $0.foreground == 14811 && $0.tty == "/dev/ttys000" && $0.processStart == started
                    && RemoteJoin.isSafeToType($0.command, rejoinCommands: ["hop"]) })
                precondition(coordinator.remoteNotes.isEmpty && !coordinator.hasWork)
                // Clicked twice while reconnecting: one reconnect, so one join.
                calls.hold = 300_000_000
                let before = calls.list.count
                coordinator.restartRemote(claudeRow); coordinator.restartRemote(claudeRow)
                precondition(!coordinator.canRestartRemote(claudeRow) && coordinator.isRestartingRemote(claudeRow))
                waited = 0
                while !coordinator.remoteRestarts.isEmpty && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                precondition(calls.list.count == before + 1, "Never two joins in one tab")
                calls.hold = 0

                // A failure shows its one line, which fades; an older fade never clears
                // a newer identical note.
                calls.answer = .failed(Reconnect.unconfirmed)
                let keptFor = PauseCoordinator.remoteNoteSeconds
                PauseCoordinator.remoteNoteSeconds = 0.2
                coordinator.restartRemote(claudeRow)
                waited = 0
                while !coordinator.remoteRestarts.isEmpty && waited < 200 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                precondition(coordinator.remoteNote(claudeRow) == Reconnect.unconfirmed)
                precondition(SessionRowPresentation(session: claudeRow, operation: nil, remoteRestart: true, remoteNote: Reconnect.unconfirmed).activity == Reconnect.unconfirmed)
                try await Task.sleep(nanoseconds: 500_000_000)
                precondition(coordinator.remoteNote(claudeRow) == nil, "The note fades")
                PauseCoordinator.remoteNoteSeconds = 0.4
                coordinator.restartRemote(claudeRow)
                waited = 0
                while !coordinator.remoteRestarts.isEmpty && waited < 200 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                try await Task.sleep(nanoseconds: 100_000_000)
                PauseCoordinator.remoteNoteSeconds = 2
                coordinator.restartRemote(claudeRow)
                waited = 0
                while !coordinator.remoteRestarts.isEmpty && waited < 200 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                try await Task.sleep(nanoseconds: 500_000_000)
                precondition(coordinator.remoteNote(claudeRow) == Reconnect.unconfirmed, "A’s fade left B’s identical note alone")
                PauseCoordinator.remoteNoteSeconds = keptFor
                precondition(!coordinator.hasWork && !coordinator.restartInProgress)

                // A reconnect's progress and its failure stay on the same row while the
                // tab is briefly a plain shell.
                do {
                    let co = PauseCoordinator(directory: temporary.appendingPathComponent("reconnect-shell"))
                    co.rejoinCommands = { ["hop"] }
                    final class Gate: @unchecked Sendable { var open = false }
                    let gate = Gate()
                    co.reconnector = { _ in
                        while !gate.open { try? await Task.sleep(nanoseconds: 10_000_000) }
                        return .failed(Reconnect.notTyped)
                    }
                    co.restartRemote(claudeRow)
                    let shellRow = row(Terminal(id: "t-claude", cwd: "/Users/me", pid: 77600, tty: "/dev/ttys000"), "~")
                    precondition(co.isRestartingRemote(shellRow), "Still found by its own terminal")
                    precondition(SessionRowPresentation(session: shellRow, operation: nil, remoteRestarting: co.isRestartingRemote(shellRow)).status == .reconnecting)
                    gate.open = true
                    var waited = 0
                    while !co.remoteRestarts.isEmpty && waited < 200 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                    precondition(co.remoteNote(shellRow) == Reconnect.notTyped)
                    precondition(SessionRowPresentation(session: shellRow, operation: nil, remoteNote: co.remoteNote(shellRow)).activity == Reconnect.notTyped)
                    precondition(!co.canRestartRemote(shellRow) && !co.canDetach(shellRow), "A plain shell is never made reconnectable")
                }

                // A joined tab's own Pause: Pause All's disconnect for that one tab,
                // Claude or Codex; Paused with Resume; refused while it restarts; Pause
                // All and it never disconnect the same tab twice.
                do {
                    let directory = temporary.appendingPathComponent("remote-pause")
                    let co = PauseCoordinator(directory: directory)
                    co.rejoinCommands = { ["hop"] }
                    final class Count: @unchecked Sendable {
                        private let lock = NSLock(); private var d: [String] = [], r: [String] = []
                        var open = false
                        func detached(_ id: String) { lock.lock(); d.append(id); lock.unlock() }
                        func rejoined(_ id: String) { lock.lock(); r.append(id); lock.unlock() }
                        var detachList: [String] { lock.lock(); defer { lock.unlock() }; return d.sorted() }
                        var rejoinList: [String] { lock.lock(); defer { lock.unlock() }; return r.sorted() }
                    }
                    let count = Count()
                    let prompt = ShellIdentity(pid: 77600, start: "Sun Nov 22 08:00:00 2026", name: "zsh")
                    co.detacher = { target in
                        while !count.open { try? await Task.sleep(nanoseconds: 10_000_000) }
                        count.detached(target.terminalID); return .done(prompt)
                    }
                    co.rejoiner = { record in count.rejoined(record.terminalID); return .done }
                    // Offered beside Restart on a running joined tab, Claude and Codex alike.
                    precondition(co.canPauseRemote(claudeRow) && co.canPauseRemote(codexRow))
                    let offered = SessionRowPresentation(session: claudeRow, operation: nil, remoteRestart: co.canRestartRemote(claudeRow),
                                                         remotePause: co.canPauseRemote(claudeRow))
                    precondition(offered.action == .pause && co.canRestartRemote(claudeRow), "Pause, with Restart beside it")
                    let restartOnly = SessionRowPresentation(session: claudeRow, operation: nil, remoteRestart: true, remotePause: false)
                    precondition(restartOnly.action == .restart)
                    // Pausing: Pause All doesn't disconnect it a second time.
                    co.pauseRemote(claudeRow)
                    precondition(co.isDetaching(claudeRow) && !co.canPauseRemote(claudeRow) && !co.canRestartRemote(claudeRow))
                    let pausing = SessionRowPresentation(session: claudeRow, operation: nil, remoteDetaching: co.isDetaching(claudeRow),
                                                         remotePause: co.canPauseRemote(claudeRow))
                    precondition(pausing.status == .pausing && pausing.action == nil, "Pausing…, no button")
                    // A retained Pause (button, right-click menu or VoiceOver, all
                    // through the row's dispatch) while it disconnects never starts a
                    // local pause; nor Restart or Resume.
                    for action in [SessionRowAction.pause, .restart, .resume] {
                        SessionPanelRow.perform(action, session: claudeRow, pause: co, name: "mobile", terminal: claudeRow.tab.terminals.first)
                        precondition(!co.busy.contains(claudeRow.controlID) && co.operations[claudeRow.controlID] == nil,
                                     "\(action): no local operation for a remote row")
                    }
                    precondition(co.isDetaching(claudeRow) && co.remoteRestarts.isEmpty, "Nothing else started")
                    precondition(co.pauseAll([claudeRow, codexRow], settings: reloaded) == 1, "Pause All takes only the other tab")
                    count.open = true
                    var waited = 0
                    while !co.detaching.isEmpty && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                    precondition(count.detachList == ["t-claude", "t-codex"], "Each disconnected once: \(count.detachList)")
                    precondition(co.detached["t-claude"]?.shell == prompt && co.detached["t-claude"]?.join == hopJoin, "Pause All's own record")
                    precondition(PauseCoordinator(directory: directory).detached["t-claude"] != nil, "Kept on disk, like Pause All's")
                    // Paused, with Resume; Resume types the join back.
                    let after = co.decorateDetached(freshInventory(windows: [GhosttyWindow(id: "w", tabs: [
                        GhosttyTab(id: "tab-t-claude", name: "◑ mobile on devbox", terminals: [Terminal(id: "t-claude", cwd: "/Users/me", pid: 77600,
                            tty: "/dev/ttys000", processStart: "Sun Nov 22 08:00:00 2026", processCommand: "-zsh")])])]))
                    let model = SessionPanelModel(); model.update(after, reset: true)
                    let paused = model.openSessions[0]
                    let shown = SessionRowPresentation(session: paused, operation: nil, remoteRestart: co.canRestartRemote(paused),
                                                       remoteRejoin: co.canRejoin(paused), remotePause: co.canPauseRemote(paused))
                    precondition(shown.status == .paused && shown.action == .resume && !co.canPauseRemote(paused))
                    co.rejoin(paused)
                    waited = 0
                    while !co.remoteRestarts.isEmpty && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                    precondition(count.rejoinList == ["t-claude"] && co.detached["t-claude"] == nil)
                    // Refused while that tab restarts (reconnects).
                    let held = PauseCoordinator(directory: temporary.appendingPathComponent("remote-pause-restart"))
                    held.rejoinCommands = { ["hop"] }
                    final class Gate: @unchecked Sendable { var open = false }
                    let gate = Gate()
                    held.reconnector = { _ in
                        while !gate.open { try? await Task.sleep(nanoseconds: 10_000_000) }
                        return .done
                    }
                    held.detacher = { target in count.detached("restart-" + target.terminalID); return .done(prompt) }
                    held.restartRemote(claudeRow)
                    precondition(!held.canPauseRemote(claudeRow), "Not while it restarts")
                    held.pauseRemote(claudeRow)
                    precondition(!held.isDetaching(claudeRow) && held.detached.isEmpty, "Refused")
                    gate.open = true
                    waited = 0
                    while !held.remoteRestarts.isEmpty && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                    precondition(!count.detachList.contains("restart-t-claude"))
                }

                // Pause All disconnects joined tabs; they show paused with Resume, the
                // autosave keeps their join as a tab, and Resume All types it back.
                do {
                    let directory = temporary.appendingPathComponent("detach")
                    let co = PauseCoordinator(directory: directory)
                    co.rejoinCommands = { ["hop"] }
                    final class Rec: @unchecked Sendable {
                        private let lock = NSLock(); private var d: [String] = [], r: [String] = []
                        func detached(_ id: String) { lock.lock(); d.append(id); lock.unlock() }
                        func rejoined(_ id: String) { lock.lock(); r.append(id); lock.unlock() }
                        var detachList: [String] { lock.lock(); defer { lock.unlock() }; return d.sorted() }
                        var rejoinList: [String] { lock.lock(); defer { lock.unlock() }; return r.sorted() }
                    }
                    let rec = Rec()
                    let prompt = ShellIdentity(pid: 77600, start: "Sun Nov 22 08:00:00 2026", name: "zsh")
                    co.detacher = { target in rec.detached(target.terminalID); return .done(prompt) }
                    co.rejoiner = { record in rec.rejoined(record.terminalID); return .done }
                    var finished = false
                    precondition(co.pauseAll([claudeRow, codexRow], settings: reloaded, completion: { finished = true }) == 2)
                    var waited = 0
                    while !finished && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                    precondition(finished && rec.detachList == ["t-claude", "t-codex"] && co.detached.count == 2, "Done only once both detached")
                    // Every field, the joined name included: an Intermission restart
                    // meanwhile must not leave the joined tabs as "~" in the save.
                    let reread = PauseCoordinator(directory: directory)
                    precondition(reread.detached.count == 2 && reread.detached == co.detached, "Kept on disk, whole")
                    func shell(_ id: String, _ name: String, pid: Int32 = 77600, start: String = "Sun Nov 22 08:00:00 2026",
                               command: String = "-zsh") -> GhosttyTab {
                        GhosttyTab(id: "tab-" + id, name: name, terminals: [Terminal(id: id, cwd: "/Users/me", pid: pid, tty: "/dev/ttys000",
                                                                                     processStart: start, processCommand: command)])
                    }
                    // Ghostty titles a disconnected tab by its local shell, "~", and so
                    // does the row; the joined name goes on the second line.
                    let after = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [shell("t-claude", "~"), shell("t-codex", "api on devbox")])])
                    let shown = co.decorateDetached(after)
                    let restartedSave = WorkspaceSnapshot.capture(reread.decorateDetached(after), operations: [:], ghosttyLaunchedAt: 1, now: 10)!
                    precondition(restartedSave.windows[0].tabs[0].title == "mobile on devbox",
                                 "Saved under its joined name after a restart too: \(restartedSave.windows[0].tabs[0].title)")
                    let model = SessionPanelModel(); model.update(shown, reset: true)
                    let paused = model.openSessions[0]
                    precondition(paused.tab.name == "~" && SessionPanelRow.displayName(paused, operation: nil) == "~",
                                 "\(paused.tab.name) \(SessionPanelRow.displayName(paused, operation: nil))")
                    precondition(SessionPanelRow.secondLine(paused, operation: nil, name: "~", paused: true) == "mobile · disconnected from devbox",
                                 SessionPanelRow.secondLine(paused, operation: nil, name: "~", paused: true))
                    precondition(hopJoin.disconnectedLabel == "disconnected from devbox", hopJoin.disconnectedLabel)
                    precondition(paused.tab.terminals[0].remote?.command == hopJoin.command && paused.tab.terminals[0].detached == true)
                    precondition(paused.tab.terminals[0].remoteAgent == .claude && model.openSessions[1].tab.terminals[0].remoteAgent == .codex)
                    let presented = SessionRowPresentation(session: paused, operation: nil, remoteRestart: co.canRestartRemote(paused), remoteRejoin: co.canRejoin(paused))
                    precondition(presented.status == .paused && presented.action == .resume, "Paused, with Resume")
                    precondition(!co.canRestartRemote(paused) && !co.canDetach(paused))
                    let detachingShown = SessionRowPresentation(session: claudeRow, operation: nil, remoteRestart: true, remoteDetaching: true)
                    precondition(detachingShown.status == .pausing && detachingShown.action == nil)
                    // Counted as paused sessions; the join is kept for after a reopen.
                    let snap = WorkspaceSnapshot.capture(shown, operations: [:], ghosttyLaunchedAt: 1, now: 10)!
                    precondition(snap.windows[0].tabs.allSatisfy { $0.rejoin?.command == hopJoin.command && $0.detached == true } && snap.conversations.isEmpty)
                    precondition(snap.windows[0].tabs[0].title == "mobile on devbox", "Saved under its joined name, not ~: \(snap.windows[0].tabs[0].title)")
                    precondition(RestoreOffer.counts(snap) == "2 tabs", RestoreOffer.counts(snap))
                    // Restore Tabs on their card types each join back.
                    precondition(SessionPanel.canRestoreInPlace(model.sessions, pause: co, saving: false, restoring: false))
                    precondition(co.resumeAll(model.sessions) == 2)
                    precondition(!SessionPanel.canRestoreInPlace(model.sessions, pause: co, saving: false, restoring: false), "Once, not twice")
                    waited = 0
                    while (!co.remoteRestarts.isEmpty || co.batchInProgress) && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                    precondition(rec.rejoinList == ["t-claude", "t-codex"] && co.detached.isEmpty, "\(rec.rejoinList)")
                    // A detached tab whose shell then ran something else is no longer
                    // shown as paused: its record is dropped.
                    precondition(co.pauseAll([claudeRow], settings: reloaded) == 1)
                    waited = 0
                    while !co.detaching.isEmpty && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                    let moved = co.decorateDetached(freshInventory(windows: [GhosttyWindow(id: "w", tabs: [shell("t-claude", "vim", pid: 90000)])]))
                    precondition(moved.windows[0].tabs[0].terminals[0].detached == nil && co.detached.isEmpty)
                    // A failed detach shows its line and leaves the tab joined.
                    co.detacher = { _ in .failed(Reconnect.unclear) }
                    _ = co.pauseAll([claudeRow], settings: reloaded)
                    waited = 0
                    while !co.detaching.isEmpty && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                    precondition(co.detached.isEmpty && co.remoteNote(claudeRow) == Reconnect.unclear)

                    // A stale record meets the same pid, now vim with a later start,
                    // after a reload from disk: not shown as paused, never typed into.
                    co.detacher = { target in rec.detached(target.terminalID); return .done(prompt) }
                    _ = co.pauseAll([claudeRow], settings: reloaded)
                    waited = 0
                    while !co.detaching.isEmpty && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                    let reloadedCo = PauseCoordinator(directory: directory)
                    reloadedCo.rejoinCommands = { ["hop"] }
                    precondition(reloadedCo.detached["t-claude"]?.shell == prompt)
                    let vim = reloadedCo.decorateDetached(freshInventory(windows: [GhosttyWindow(id: "w", tabs: [
                        shell("t-claude", "vim", pid: 77600, start: "Sun Nov 22 09:30:00 2026", command: "/usr/bin/vim")])]))
                    precondition(vim.windows[0].tabs[0].terminals[0].detached == nil && reloadedCo.detached.isEmpty, "Same pid, not the shell: dropped")
                    let execd = DetachedJoin(terminalID: "t-claude", tty: "/dev/ttys000", shell: prompt, join: hopJoin)
                    precondition(!execd.matches(Terminal(id: "t-claude", cwd: "/", pid: 77600, tty: "/dev/ttys000",
                        processStart: "Sun Nov 22 08:00:00 2026", processCommand: "/usr/bin/vim")), "Same pid and start, another program")
                    precondition(execd.matches(Terminal(id: "t-claude", cwd: "/", pid: 77600, tty: "/dev/ttys000",
                        processStart: "Sun Nov 22 08:00:00 2026", processCommand: "-zsh")))
                    let noPromptRows = Reconnect.parse("  77600     1 77600 Ss   Sun Nov 22 09:30:00 2026 ttys000  /usr/bin/vim notes")
                    precondition(!Reconnect.atPrompt(noPromptRows, shell: prompt, tty: "/dev/ttys000"), "Checked again right before typing")
                    precondition(Reconnect.atPrompt(Reconnect.parse("  77600     1 77600 Ss+  Sun Nov 22 08:00:00 2026 ttys000  -/bin/zsh"),
                                                    shell: prompt, tty: "/dev/ttys000"))

                    // The tab reads as its shell while the disconnect is still
                    // finishing; the autosave keeps its join, the finished disconnect
                    // writes it again before "safe to quit", and an Intermission restart
                    // in the gap keeps it too.
                    do {
                        let gapDirectory = temporary.appendingPathComponent("detach-gap")
                        let gap = PauseCoordinator(directory: gapDirectory)
                        gap.rejoinCommands = { ["hop"] }
                        final class Gate: @unchecked Sendable { var open = false; var wrote = 0 }
                        let gate = Gate()
                        gap.detacher = { _ in
                            while !gate.open { try? await Task.sleep(nanoseconds: 10_000_000) }
                            return .done(prompt)
                        }
                        gap.afterDetach = { gate.wrote += 1 }
                        var done = false
                        _ = gap.pauseAll([claudeRow], settings: reloaded, completion: { done = true })
                        let midway = gap.decorateDetached(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [shell("t-claude", "◑ mobile on devbox")])]))
                        let midSnap = WorkspaceSnapshot.capture(midway, operations: [:], ghosttyLaunchedAt: 1, now: 10)!
                        precondition(midSnap.windows[0].tabs[0].rejoin?.command == hopJoin.command, "The join survives the shell in between")
                        precondition(midway.windows[0].tabs[0].terminals[0].detached == nil, "Not offered for Resume yet")
                        // Intermission restarts in the gap: the record on disk still keeps the join.
                        let restarted = PauseCoordinator(directory: gapDirectory)
                        let afterRestart = restarted.decorateDetached(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [shell("t-claude", "◑ mobile on devbox")])]))
                        precondition(WorkspaceSnapshot.capture(afterRestart, operations: [:], ghosttyLaunchedAt: 1, now: 11)!.windows[0].tabs[0].rejoin != nil)
                        let restartedRow = SessionPanelModel(); restartedRow.update(afterRestart, reset: true)
                        precondition(!restarted.canRejoin(restartedRow.openSessions[0]), "No shell identity: nothing typed")
                        gate.open = true
                        waited = 0
                        while !done && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                        precondition(done && gate.wrote == 1, "The autosave was written again before Pause All finished")

                        // Intermission restarts after the signal but before the old join
                        // exits. Its first read still shows that same join; the intent
                        // is kept, the next read is the shell, and the archived run
                        // still rejoins. A different join drops it.
                        let pending = try JSONDecoder().decode([String: DetachedJoin].self,
                            from: Data(contentsOf: gapDirectory.appendingPathComponent("detached.joins")))
                        let crashDirectory = temporary.appendingPathComponent("detach-crash")
                        try FileManager.default.createDirectory(at: crashDirectory, withIntermediateDirectories: true)
                        var intent = pending["t-claude"]!; intent.shell = nil
                        try JSONEncoder().encode(["t-claude": intent]).write(to: crashDirectory.appendingPathComponent("detached.joins"))
                        let afterCrash = PauseCoordinator(directory: crashDirectory)
                        let stillJoined = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [
                            GhosttyTab(id: "tab-t-claude", name: "◑ mobile on devbox", terminals: [joinedTab("t-claude", .claude)])])])
                        let seen1 = afterCrash.decorateDetached(stillJoined)
                        precondition(afterCrash.detached["t-claude"] != nil, "The same join still exiting keeps the intent")
                        let seen2 = afterCrash.decorateDetached(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [shell("t-claude", "◑ mobile on devbox")])]))
                        let archive = WorkspaceSnapshotStore(directory: temporary.appendingPathComponent("detach-crash-workspace"))
                        _ = try archive.observe(WorkspaceSnapshot.capture(seen1, operations: [:], ghosttyLaunchedAt: 1, now: 20))
                        _ = try archive.observe(WorkspaceSnapshot.capture(seen2, operations: [:], ghosttyLaunchedAt: 1, now: 21))
                        _ = try archive.observe(nil)
                        let archived = archive.previousRuns().first!
                        precondition(RestorePlan.make(archived, openConversations: [], folderExists: { _ in true }, rejoinCommands: ["hop"]).rejoins == 1,
                                     "The archived run still rejoins the tab")
                        // Control: a different join in that tab (another pid) drops the intent.
                        let other = PauseCoordinator(directory: crashDirectory)
                        _ = other.decorateDetached(freshInventory(windows: [GhosttyWindow(id: "w", tabs: [
                            GhosttyTab(id: "tab-t-claude", name: "◑ mobile on devbox", terminals: [joinedTab("t-claude", .claude, pid: 15999)])])]))
                        precondition(other.detached.isEmpty, "A different join isn't the one being ended")

                        // A read taken before the disconnect finished arrives after it,
                        // still showing that same join. The verified record stands; the
                        // next shell read keeps the join.
                        let late = PauseCoordinator(directory: temporary.appendingPathComponent("detach-late"))
                        late.rejoinCommands = { ["hop"] }
                        late.detacher = { _ in .done(prompt) }
                        _ = late.pauseAll([claudeRow], settings: reloaded)
                        waited = 0
                        while !late.detaching.isEmpty && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                        precondition(late.detached["t-claude"]?.shell == prompt)
                        var oldRead = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [
                            GhosttyTab(id: "tab-t-claude", name: "◑ mobile on devbox", terminals: [joinedTab("t-claude", .claude)])])])
                        oldRead.capturedAt = 1
                        let lateSeen = late.decorateDetached(oldRead)
                        precondition(late.detached["t-claude"]?.shell == prompt, "The stale read didn't delete the verified record")
                        let nowShell = late.decorateDetached(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [shell("t-claude", "◑ mobile on devbox")])]))
                        precondition(nowShell.windows[0].tabs[0].terminals[0].detached == true)
                        let lateArchive = WorkspaceSnapshotStore(directory: temporary.appendingPathComponent("detach-late-workspace"))
                        _ = try lateArchive.observe(WorkspaceSnapshot.capture(lateSeen, operations: [:], ghosttyLaunchedAt: 1, now: 30))
                        _ = try lateArchive.observe(WorkspaceSnapshot.capture(nowShell, operations: [:], ghosttyLaunchedAt: 1, now: 31))
                        _ = try lateArchive.observe(nil)
                        precondition(RestorePlan.make(lateArchive.previousRuns().first!, openConversations: [], folderExists: { _ in true },
                                                      rejoinCommands: ["hop"]).rejoins == 1, "The archived run still rejoins")
                        // A different job joined in that tab still drops it.
                        _ = late.decorateDetached(freshInventory(windows: [GhosttyWindow(id: "w", tabs: [
                            GhosttyTab(id: "tab-t-claude", name: "◑ mobile on devbox", terminals: [joinedTab("t-claude", .claude, pid: 15999)])])]))
                        precondition(late.detached.isEmpty)

                        // A late *partial* read — the old pid from Ghostty, its process
                        // gone so no start, program or join — must not erase the record
                        // either. The rule: only a read captured after the record's
                        // last change may drop it, and only on a complete, different
                        // identity.
                        let partial = PauseCoordinator(directory: temporary.appendingPathComponent("detach-partial"))
                        partial.rejoinCommands = { ["hop"] }
                        partial.detacher = { _ in .done(prompt) }
                        _ = partial.pauseAll([claudeRow], settings: reloaded)
                        waited = 0
                        while !partial.detaching.isEmpty && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                        var partialRead = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [GhosttyTab(id: "tab-t-claude", name: "◑ mobile on devbox",
                            terminals: [Terminal(id: "t-claude", cwd: "/Users/me", pid: 14811, tty: "/dev/ttys000")])])])
                        partialRead.capturedAt = 1
                        let partialSeen = partial.decorateDetached(partialRead)
                        precondition(partial.detached["t-claude"]?.shell == prompt, "A stale partial read didn't erase it")
                        let partialShell = partial.decorateDetached(freshInventory(windows: [GhosttyWindow(id: "w", tabs: [shell("t-claude", "◑ mobile on devbox")])]))
                        let partialArchive = WorkspaceSnapshotStore(directory: temporary.appendingPathComponent("detach-partial-workspace"))
                        _ = try partialArchive.observe(WorkspaceSnapshot.capture(partialSeen, operations: [:], ghosttyLaunchedAt: 1, now: 40))
                        _ = try partialArchive.observe(WorkspaceSnapshot.capture(partialShell, operations: [:], ghosttyLaunchedAt: 1, now: 41))
                        _ = try partialArchive.observe(nil)
                        precondition(RestorePlan.make(partialArchive.previousRuns().first!, openConversations: [], folderExists: { _ in true },
                                                      rejoinCommands: ["hop"]).rejoins == 1)
                        // Even a fresh partial read only keeps Resume off; it never drops.
                        let freshPartial = partial.decorateDetached(freshInventory(windows: [GhosttyWindow(id: "w", tabs: [GhosttyTab(id: "tab-t-claude", name: "~",
                            terminals: [Terminal(id: "t-claude", cwd: "/Users/me", pid: 77600, tty: "/dev/ttys000")])])]))
                        let freshPartialRow = SessionPanelModel(); freshPartialRow.update(freshPartial, reset: true)
                        precondition(partial.detached["t-claude"] != nil && !partial.canRejoin(freshPartialRow.openSessions[0]), "Kept, but nothing typed")

                        // Every read shape against both record states, stale and fresh:
                        // stale reads never drop; fresh ones drop only on a complete,
                        // different identity, a closed tab or an agent in front.
                        do {
                            let changed: TimeInterval = 1000
                            let pendingRecord = DetachedJoin(terminalID: "t", tty: "/dev/ttys000", join: hopJoin, joinPID: 14811, joinStart: started, changedAt: changed)
                            var verifiedRecord = pendingRecord; verifiedRecord.shell = prompt
                            func term(pid: Int32?, start: String?, command: String?, remote: RemoteJoin? = nil, provider: AgentProvider? = nil) -> Terminal {
                                Terminal(id: "t", cwd: "/", pid: pid, tty: "/dev/ttys000", provider: provider, processStart: start, processCommand: command, remote: remote)
                            }
                            let shapes: [(String, Terminal?, Set<String>)] = [
                                // name, read, which record states a FRESH read drops
                                ("original join, complete", term(pid: 14811, start: started, command: "zsh", remote: hopJoin), []),
                                ("original join, partial", term(pid: 14811, start: nil, command: nil), []),
                                ("that shell, complete", term(pid: 77600, start: prompt.start, command: "-zsh"), []),
                                ("that shell, partial", term(pid: 77600, start: nil, command: nil), []),
                                ("tab missing", nil, ["pending", "verified"]),
                                ("different join, complete", term(pid: 15999, start: "Sun Nov 22 09:40:00 2026", command: "zsh", remote: hopJoin), ["pending", "verified"]),
                                ("different join, partial", term(pid: 15999, start: nil, command: nil, remote: hopJoin), []),
                                ("different shell, complete", term(pid: 88888, start: "Sun Nov 22 09:40:00 2026", command: "-zsh"), ["verified"]),
                                ("another program, complete", term(pid: 90000, start: "Sun Nov 22 09:40:00 2026", command: "/usr/bin/vim"), ["pending", "verified"]),
                                ("an agent in front", term(pid: 91000, start: "Sun Nov 22 09:40:00 2026", command: "claude", provider: .claude), ["pending", "verified"]),
                            ]
                            for (name, read, freshDrops) in shapes {
                                for (state, record) in [("pending", pendingRecord), ("verified", verifiedRecord)] {
                                    for readAt in [nil, changed - 5, changed] as [TimeInterval?] {
                                        precondition(!PauseCoordinator.dropsDetached(record, read, running: true, readAt: readAt),
                                                     "A stale read dropped it: \(name), \(state), \(String(describing: readAt))")
                                    }
                                    let drops = PauseCoordinator.dropsDetached(record, read, running: true, readAt: changed + 1)
                                    precondition(drops == freshDrops.contains(state), "Fresh \(name), \(state): \(drops)")
                                }
                            }
                            // Any order of stale and fresh reads: the record survives every
                            // stale one and is dropped only by a fresh complete conflict.
                            for order in [[0, 1, 2], [1, 0, 2], [2, 1, 0], [1, 2, 0]] {
                                var record: DetachedJoin? = verifiedRecord
                                let reads: [(Terminal?, TimeInterval)] = [
                                    (term(pid: 14811, start: nil, command: nil), changed - 1),
                                    (term(pid: 77600, start: prompt.start, command: "-zsh"), changed + 1),
                                    (term(pid: 90000, start: "Sun Nov 22 09:40:00 2026", command: "/usr/bin/vim"), changed - 2)]
                                for index in order where record != nil {
                                    if PauseCoordinator.dropsDetached(record!, reads[index].0, running: true, readAt: reads[index].1) { record = nil }
                                }
                                precondition(record != nil, "Order \(order): only stale conflicts here, so it stands")
                            }
                        }
                    }

                    // The row's Resume ends the last Pause All's line, as every other
                    // Resume does.
                    do {
                        let line = WorkspaceSaver(store: SavedWorkspaceStore(directory: temporary.appendingPathComponent("detach-line")))
                        line.save(snapshot: WorkspaceSnapshot(ghosttyLaunchedAt: 100, capturedAt: 1000, windows: [.init(tabs: [.init(title: "x", cwd: "/")])]),
                                  now: Date(), pauseAll: { done in done(); return 0 }, operations: { [:] })
                        co.onUserAction = { [weak line] _ in line?.endResult() }
                        co.detacher = { _ in .done(prompt) }
                        _ = co.pauseAll([claudeRow], settings: reloaded)
                        waited = 0
                        while !co.detaching.isEmpty && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                        let pausedModel = SessionPanelModel()
                        pausedModel.update(co.decorateDetached(Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: [shell("t-claude", "◑ mobile on devbox")])])), reset: true)
                        precondition(line.phase != nil && co.canRejoin(pausedModel.openSessions[0]))
                        co.rejoin(pausedModel.openSessions[0])
                        precondition(line.phase == nil, "The row’s Resume ended it")
                        co.onUserAction = nil
                    }
                }

                // An older settings file with restartVerbs still loads; the key is ignored.
                let settingsFile = temporary.appendingPathComponent("restart-verbs.json")
                try Data(#"{"version":1,"providers":{},"enabledSessions":[],"rejoinCommands":["hop"],"restartVerbs":{"hop":"restart"}}"#.utf8).write(to: settingsFile)
                precondition(AppSettings.rejoinCommands(at: settingsFile) == ["hop"])
                precondition(SettingsStore(url: settingsFile).error == nil)
            }
            print("PASS: Restart on any joined tab reconnects it: only that tab’s job is ended, the same validated join is typed once, Restart All includes them with no wait, and a failure’s note fades")
        }
        print("PASS: a tab joined to a session elsewhere (hop, ssh, mosh, tmux attach) shows where, is kept, and Resume All rejoins it; nothing else is re-run")
        // Recovery fixtures never read or alter the user's operation directory.
        let operationDirectory = temporary.appendingPathComponent("operations")
        try FileManager.default.createDirectory(at: operationDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        let phases = ["running", "paused", "preparing", "resuming", "attention", "review"]
        for (index, phase) in phases.enumerated() {
            let snapshot = PauseSnapshot(surfaceID: "surface-\(index)", phase: phase, activities: [], summary: "",
                detail: phase == "attention" ? "Approve Claude’s permission request to continue." : "Writing session notes…",
                name: ["api", "billing", "docs", "intermission", "mobile", "legacy"][index],
                identity: PauseIdentity(provider: .claude, sessionID: UUID().uuidString, cwd: "/work"),
                updatedAt: Date().timeIntervalSince1970, requestID: "request-\(index)", retryStage: "wrapup")
            try encoder.encode(snapshot).write(to: operationDirectory.appendingPathComponent("\(index).json"))
        }
        let recovery = PauseCoordinator(directory: operationDirectory)
        precondition(recovery.operations["surface-1"]?.phase == "paused")
        precondition(recovery.operations["surface-2"]?.phase == "attention")
        precondition(recovery.operations["surface-5"]?.retryStage == "checkpoint")
        precondition(recovery.operations["surface-5"]?.phase == "attention")
        precondition(recovery.operations["surface-0"]?.showsActivity == false)
        precondition(recovery.operations["surface-1"]?.showsActivity == false)
        precondition(recovery.operations["surface-4"]?.showsActivity == true)
        print("PASS: interrupted operations and legacy review recover; success rows hide activity")

        // Saved rows survive tab closure and focus changes; the stable operation
        // key follows the conversation when Resume creates a new terminal.
        let retained = recovery.operations["surface-1"]!
        let savedPanel = SessionPanelModel()
        savedPanel.update(Inventory(running: false, windows: []), operations: [retained.surfaceID: retained], reset: true)
        precondition(savedPanel.sessions.count == 1 && !savedPanel.sessions[0].present)
        precondition(savedPanel.sessions[0].id == "saved/" + retained.surfaceID)
        var moved = retained
        moved.terminalID = "new-terminal"
        let split = GhosttyTab(id: "split", name: "shared", terminals: [
            Terminal(id: "new-terminal", cwd: "/work", provider: .claude, sessionID: retained.identity!.sessionID),
            Terminal(id: "other-pane", cwd: "/work", provider: .claude, sessionID: "other-conversation")
        ], focusedTerminalID: "other-pane")
        savedPanel.update(inventory([split]), operations: [moved.surfaceID: moved])
        precondition(savedPanel.sessions.map(\.id) == ["new-terminal", "other-pane"])
        precondition(savedPanel.sessions.allSatisfy(\.present))
        precondition(savedPanel.sessions[0].tab.terminals[0].id == "new-terminal")
        precondition(savedPanel.pausedCount([moved.surfaceID: moved]) == 0)
        print("PASS: closed-tab retention, split-pane visibility and stable recreated-terminal mapping")

        let reused = GhosttyTab(id: "reused", name: retained.name!, terminals: [
            Terminal(id: retained.currentTerminalID, cwd: retained.identity!.cwd, provider: .claude, sessionID: "new-conversation")])
        savedPanel.update(inventory([reused]), operations: [retained.surfaceID: retained], reset: true)
        precondition(savedPanel.openSessions.count == 1 && savedPanel.savedConversations.count == 1)
        precondition(savedPanel.openSessions[0].operationID == nil)
        precondition(savedPanel.openSessions[0].controlID == "new-conversation")
        precondition(savedPanel.savedConversations[0].controlID == retained.surfaceID)
        precondition(savedPanel.savedConversations[0].tab.displayName == retained.name)
        // Renaming/reusing a shell cannot absorb a paused record either.
        let emptyShell = GhosttyTab(id: "reused", name: "Renamed shell", terminals: [Terminal(id: retained.currentTerminalID, cwd: "/work")])
        savedPanel.update(inventory([emptyShell]), operations: [retained.surfaceID: retained], reset: true)
        precondition(savedPanel.openSessions[0].operationID == nil && savedPanel.savedConversations.count == 1)
        savedPanel.update(inventory([reused]), operations: [:])
        precondition(savedPanel.savedConversations.isEmpty && savedPanel.openSessions.count == 1)
        let completedExit = PauseSnapshot(surfaceID: "legacy", phase: "attention", activities: [
            PauseActivity(id: "exit", label: "Agent stopped", status: "success", detail: "")], summary: "", detail: "Conversation changed",
            name: "Docs", identity: retained.identity, retryStage: "stop")
        precondition(completedExit.confirmedPaused && completedExit.pausedAt == nil)
        precondition(!recovery.operations["surface-4"]!.confirmedPaused)
        let unidentifiedError = PauseSnapshot(surfaceID: retained.currentTerminalID, phase: "attention", activities: [], summary: "", detail: "Unavailable")
        precondition(!unidentifiedError.matches(reused.terminals[0]))
        precondition(unidentifiedError.needsDiscardConfirmation)
        let starting = PauseSnapshot(surfaceID: "new-conversation", phase: "preparing", activities: [], summary: "", detail: "Starting", terminalID: retained.currentTerminalID)
        precondition(starting.matches(reused.terminals[0]))
        print("PASS: same-name reused tab keeps separate saved entry; removal leaves current row; legacy exit proof needs no fabricated time")

        // A verified pause leaves the same shell in the same tab. Keep one
        // named Paused row there, while refusing any changed foreground.
        var attachedPause = retained
        attachedPause.shell = PauseShell(pid: 90, tty: "/dev/ttys4", start: "Mon Nov 16 01:44:03 2026", command: "-/bin/zsh")
        attachedPause.pausedAt = 200
        let retainedTerminal = Terminal(id: attachedPause.currentTerminalID, cwd: "/work", pid: 90, tty: "/dev/ttys4",
            processStart: "Mon Nov 16 01:44:03 2026", processCommand: "-/bin/zsh")
        let retainedTab = GhosttyTab(id: "retained", name: "/work", terminals: [retainedTerminal])
        savedPanel.update(inventory([retainedTab]), operations: [attachedPause.surfaceID: attachedPause], reset: true)
        precondition(savedPanel.openSessions.count == 1 && savedPanel.savedConversations.isEmpty)
        precondition(savedPanel.openSessions[0].operationID == attachedPause.surfaceID)
        // Named as Ghostty shows the tab now; the pause's name is its second line.
        precondition(savedPanel.openSessions[0].tab.displayName == "/work", savedPanel.openSessions[0].tab.displayName)
        precondition(savedPanel.pausedCount([attachedPause.surfaceID: attachedPause]) == 1)
        precondition(attachedPause.matchesRetainedShell(retainedTerminal))
        for change in 0..<6 {
            var replacement = retainedTerminal
            switch change {
            case 0: replacement.pid = 91
            case 1: replacement.processStart = "different start"
            case 2: replacement.tty = "/dev/ttys5"
            case 3: replacement.processCommand = "vim"
            case 4: replacement.provider = .claude; replacement.sessionID = "replacement"
            default: replacement.processStart = nil
            }
            precondition(!attachedPause.matches(replacement))
        }
        var resumedInPlace = attachedPause
        resumedInPlace.phase = "resuming"
        precondition(resumedInPlace.matches(retainedTerminal))
        let olderPause = PauseSnapshot(surfaceID: "older", phase: "paused", activities: [], summary: "", detail: "",
            name: "Earlier conversation", identity: PauseIdentity(provider: .claude, sessionID: "earlier", cwd: "/work"),
            terminalID: attachedPause.currentTerminalID, pausedAt: 100, shell: attachedPause.shell)
        savedPanel.update(inventory([retainedTab]), operations: [olderPause.surfaceID: olderPause, attachedPause.surfaceID: attachedPause], reset: true)
        precondition(savedPanel.openSessions[0].operationID == attachedPause.surfaceID)
        precondition(savedPanel.savedConversations.map(\.controlID) == [olderPause.surfaceID])
        precondition(savedPanel.pausedCount([olderPause.surfaceID: olderPause, attachedPause.surfaceID: attachedPause]) == 2)
        print("PASS: paused tab retains name/status without duplicate; changed shell stays separate; latest pause owns retained shell")

        for phase in ["paused", "resuming", "running"] {
            let (fixtureInventory, fixtureOperations) = retainedDocsFixture(phase)
            let fixtureModel = SessionPanelModel()
            fixtureModel.update(fixtureInventory, operations: fixtureOperations, reset: true)
            precondition(fixtureModel.openSessions.count == 1 && fixtureModel.savedConversations.isEmpty)
            let session = fixtureModel.openSessions[0]
            let shown = SessionRowPresentation(session: session, operation: fixtureOperations[session.operationID!])
            precondition(shown.status == (phase == "paused" ? .paused : phase == "resuming" ? .resuming : .running))
            precondition(shown.action == (phase == "paused" ? .resume : phase == "running" ? .pause : nil))
            // A paused conversation still in its own tab has no bin.
            precondition(!shown.showsSavedControls)
            if phase == "paused" { precondition(shown.action?.title == "Restore") }
        }
        var midLaunch = retainedTerminal
        midLaunch.pid = 51000; midLaunch.provider = .claude; midLaunch.processCommand = "claude"
        precondition(resumedInPlace.matches(midLaunch))
        midLaunch.sessionID = "different-conversation"
        precondition(!resumedInPlace.matches(midLaunch))
        var reconciled = attachedPause
        reconciled.phase = "attention"; reconciled.retryStage = "stop"
        let exitProved = PauseSnapshot(surfaceID: reconciled.surfaceID, phase: "attention",
            activities: [PauseActivity(id: "exit", label: "Agent stopped", status: "success", detail: "")], summary: "", detail: "",
            identity: reconciled.identity, retryStage: "stop", terminalID: reconciled.currentTerminalID, shell: reconciled.shell)
        let attachedSession = savedPanel.openSessions[0]
        precondition(SessionRowPresentation(session: attachedSession, operation: exitProved).status == .paused)
        precondition(SessionRowPresentation(session: attachedSession, operation: exitProved).action == .resume)
        print("PASS: visible Paused/Resume/trash, mid-launch Resuming in same row, and detected Running/Pause")
        let (reopenedInventory, _) = retainedDocsFixture("running")
        let (_, pausedOperations) = retainedDocsFixture("paused")
        let reopenedModel = SessionPanelModel()
        reopenedModel.update(reopenedInventory, operations: pausedOperations, reset: true)
        let reopened = reopenedModel.openSessions[0]
        let retainedPause = pausedOperations[reopened.operationID!]!
        let reason = "Enter a wrap-up instruction in Settings…"
        let failedPause = SessionRowPresentation(session: reopened, operation: retainedPause, preflightError: reason)
        precondition(failedPause.manuallyResumed && failedPause.status == .attention && failedPause.action == .retry)
        precondition(failedPause.activity == reason)
        precondition(SessionRowPresentation(session: reopened, operation: retainedPause).activity == nil)
        precondition(SessionRowPresentation(session: attachedSession, operation: exitProved).activity == nil)
        // Reopened by hand, its paused record kept: running, so its second line is the
        // folder, never "· paused".
        let reopenedName = SessionPanelRow.displayName(reopened, operation: retainedPause)
        let reopenedStatus = SessionRowPresentation(session: reopened, operation: retainedPause).status
        precondition(reopenedStatus == .running, "\(String(describing: reopenedStatus))")
        let reopenedLine = SessionPanelRow.secondLine(reopened, operation: retainedPause, name: reopenedName, paused: reopenedStatus == .paused)
        precondition(reopenedLine == "~/projects/docs", reopenedLine)
        // A stop whose exit was proved is paused in the attention phase: it
        // still says what the tab held.
        var namedExit = exitProved; namedExit.name = "Custom session"
        let exitStatus = SessionRowPresentation(session: attachedSession, operation: namedExit).status
        let exitLine = SessionPanelRow.secondLine(attachedSession, operation: namedExit,
                                                  name: SessionPanelRow.displayName(attachedSession, operation: namedExit), paused: exitStatus == .paused)
        precondition(exitStatus == .paused && exitLine == "Custom session · saved", exitLine)
        print("PASS: manually reopened conversation preserves failed Pause explanation; successful paused rows hide activity; its second line follows the row's status")

        // The native coordinator talks to a disposable helper using the real
        // stdout/Process path. This helper has no Ghostty/provider operations.
        let fixture = temporary.appendingPathComponent("helper.py")
        try #"""
        import json, os, pathlib, sys, time
        root = pathlib.Path(os.environ['INTERMISSION_DATA_DIR'])
        action, surface = sys.argv[1:3]
        if surface.startswith('conversation-batch-'):
            with (root / 'batch-calls').open('a') as log:
                log.write(json.dumps(sys.argv[1:]) + '\n')
        marker = root / (surface + '.cancel')
        if action == 'cancel':
            if surface == 'race': time.sleep(.2)
            marker.write_text('cancel')
            sys.exit(0)
        snapshot = dict(surfaceID=surface, phase='preparing', activities=[], summary='',
                        detail='Writing session notes…', name=surface,
                        requestID=surface, retryStage='wrapup', updatedAt=time.time())
        if (surface == 'early' and not (root / 'allow').exists()) or surface == 'conversation-batch-fail':
            snapshot['phase'] = 'running'
            print(json.dumps(dict(error='Enter an instruction in Settings.', preflight=True, previous=snapshot)), flush=True)
            sys.exit(1)
        if action == 'retry' and surface == 'race' and marker.exists():
            snapshot['phase'] = 'running'
            print(json.dumps(snapshot), flush=True)
            sys.exit(0)
        assert action in ('prepare', 'resume'), 'Preflight retry must start prepare'
        def publish(phase):
            snapshot['phase'] = phase
            print(json.dumps(snapshot), flush=True)
        if surface == 'race':
            publish('preparing')
            time.sleep(.12)
            publish('attention')
            sys.exit(0)
        if action == 'resume':
            publish('resuming')
            time.sleep(.15)
            publish('running')
        else:
            publish('preparing')
            for _ in range(20):
                if marker.exists():
                    publish('running')
                    sys.exit(0)
                time.sleep(.05)
            publish('paused')
        """#.write(to: fixture, atomically: true, encoding: .utf8)
        guard let runtime = PythonRuntime.find() else { fatalError("No working test Python") }
        let coordinator = PauseCoordinator(directory: temporary.appendingPathComponent("fixture-operations"), helperURL: fixture, interpreter: runtime)
        let batchRoot = temporary.appendingPathComponent("batch")
        try FileManager.default.createDirectory(at: batchRoot, withIntermediateDirectories: true)
        let batch = PauseCoordinator(directory: batchRoot.appendingPathComponent("operations"), helperURL: fixture, interpreter: runtime)
        let batchPanel = SessionPanelModel()
        let batchTabs = ["batch-fail", "batch-ok", "batch-cancel", "batch-codex", "batch-unknown"].map { id in
            GhosttyTab(id: id, name: id, terminals: [Terminal(id: id, cwd: "/same-repo",
                provider: id == "batch-codex" ? .codex : .claude,
                sessionID: id == "batch-unknown" ? nil : "conversation-" + id)])
        }
        batchPanel.update(inventory(batchTabs), reset: true)
        precondition(batchPanel.sessions.filter { batch.canPrepare($0, settings: reloaded) }.count == 3)
        batch.pauseAll(batchPanel.sessions, settings: reloaded)
        batch.pauseAll(batchPanel.sessions, settings: reloaded) // No duplicate launches.
        precondition(batch.batchInProgress && batch.queued.count == 3)
        batch.cancel("conversation-batch-cancel")
        var maximumActive = 0
        for _ in 0..<150 {
            maximumActive = max(maximumActive, batch.busy.count)
            if !batch.hasWork { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(!batch.hasWork && maximumActive == 1)
        precondition(batch.preflightErrors["conversation-batch-fail"] != nil)
        precondition(batch.operations["conversation-batch-ok"]?.phase == "paused")
        let batchCalls = try String(contentsOf: batchRoot.appendingPathComponent("batch-calls"), encoding: .utf8)
            .split(separator: "\n").map { try! JSONDecoder().decode([String].self, from: Data($0.utf8)) }
        precondition(batchCalls.map { $0[1] } == ["conversation-batch-fail", "conversation-batch-ok"])
        precondition(batchCalls.allSatisfy { $0.count == 6 && $0[2] == "--expected-session" && $0[3] == $0[1] && $0[4] == "--terminal" && $0[1] == "conversation-" + $0[5] })
        print("PASS: Pause All serializes saves, continues after failure, excludes unsupported rows, cancels queued work and resists double clicks")
        coordinator.run("prepare", surface: "first", name: "first")
        coordinator.run("prepare", surface: "second", name: "second")
        for _ in 0..<100 {
            if coordinator.operations["first"]?.canCancel == true && coordinator.operations["second"]?.canCancel == true { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(coordinator.busy == ["first", "second"])
        coordinator.cancel("first")
        for _ in 0..<150 {
            if coordinator.busy.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(coordinator.busy.isEmpty && coordinator.cancelling.isEmpty)
        precondition(coordinator.operations["first"]?.phase == "running", "Cancel became an error")
        precondition(coordinator.operations["second"]?.phase == "paused", "One cancel affected another session")
        coordinator.run("resume", surface: "second", name: "second")
        precondition(coordinator.operations["second"]?.phase == "resuming", "Resume did not update immediately")
        for _ in 0..<100 {
            if coordinator.busy.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(coordinator.operations["second"]?.phase == "running")
        coordinator.run("prepare", surface: "early", name: "early")
        for _ in 0..<100 {
            if coordinator.busy.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(coordinator.operations["early"]?.phase == "running")
        precondition(coordinator.preflightErrors["early"] != nil)
        try Data().write(to: temporary.appendingPathComponent("allow"))
        coordinator.run("retry", surface: "early", name: "early")
        for _ in 0..<100 {
            if coordinator.busy.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(coordinator.operations["early"]?.phase == "paused")
        precondition(coordinator.preflightErrors["early"] == nil)
        print("PASS: native concurrent workers, acknowledged cancel, independent completion, Resume and preflight retry")

        coordinator.run("prepare", surface: "race", name: "race")
        for _ in 0..<100 {
            if coordinator.operations["race"]?.canCancel == true { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        coordinator.cancel("race")
        for _ in 0..<200 {
            if coordinator.operations["race"]?.phase == "running" && coordinator.busy.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(coordinator.operations["race"]?.phase == "running", "Accepted cancel was lost when the monitor ended")
        print("PASS: accepted cancellation is acknowledged even when monitoring ends at the same time")

        let failedLaunch = PauseCoordinator(directory: operationDirectory, helperURL: fixture,
            interpreter: temporary.appendingPathComponent("missing-python"))
        failedLaunch.run("resume", surface: "surface-1", name: "billing")
        for _ in 0..<100 {
            if failedLaunch.busy.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(failedLaunch.operations["surface-1"]?.phase == "attention")
        failedLaunch.run("retry", surface: "surface-1", name: "billing")
        for _ in 0..<200 {
            if failedLaunch.busy.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(failedLaunch.operations["surface-1"]?.phase == "running", "An unsent resume could not be retried")
        print("PASS: failed helper launch retries the unsent Resume without losing its saved point")

        // Protected discard is inline; changed persisted bytes require a new
        // confirmation, and Keep does not change the record.
        let pausedPath = operationDirectory.appendingPathComponent("surface-1.json")
        try encoder.encode(recovery.operations["surface-1"]!).write(to: pausedPath)
        recovery.run("dismiss", surface: "surface-1", name: "billing")
        precondition(recovery.discards["surface-1"]?.identity?.resumeCommand != nil)
        let originalRecord = try Data(contentsOf: pausedPath)
        recovery.keepResumePoint("surface-1")
        let keptRecord = try Data(contentsOf: pausedPath)
        precondition(keptRecord == originalRecord)
        recovery.run("dismiss", surface: "surface-1", name: "billing")
        var changed = recovery.operations["surface-1"]!
        changed.detail = "Changed on disk"
        try encoder.encode(changed).write(to: pausedPath)
        recovery.discardResumePoint("surface-1")
        precondition(FileManager.default.fileExists(atPath: pausedPath.path), "Discard ignored a changed record")
        let displaySnapshot = recovery.operations["surface-1"]!
        recovery.discardResumePoint("surface-1")
        precondition(!FileManager.default.fileExists(atPath: pausedPath.path))
        precondition(recovery.operations["surface-1"] == nil && recovery.discards["surface-1"] == nil)
        // Restore only the in-memory fixture for visual QA below.
        recovery.receive(displaySnapshot)
        print("PASS: inline discard, Keep, changed-record protection and confirmed archive")
        recovery.receive(unidentifiedError)
        recovery.run("dismiss", surface: unidentifiedError.surfaceID, name: "Saved session")
        precondition(recovery.discards[unidentifiedError.surfaceID] != nil)
        precondition(recovery.operations[unidentifiedError.surfaceID] != nil)
        recovery.discardResumePoint(unidentifiedError.surfaceID)
        precondition(recovery.operations[unidentifiedError.surfaceID] == nil)

        // Row actions are small grey buttons, quieter than the solid blue Save Workspace
        // and Restore, and still at least the 20pt desktop minimum to click. No setting
        // changes it.
        do {
            func size(_ role: ActionButtonStyling.Role) -> NSSize {
                let button = Button {} label: { Label("Restore", systemImage: SessionRowAction.resume.symbol).labelStyle(.titleAndIcon).imageScale(.small) }
                    .modifier(ActionButtonStyling(role: role))
                let host = NSHostingView(rootView: button)
                host.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
                host.layoutSubtreeIfNeeded()
                return host.fittingSize
            }
            let row = size(.row), header = size(.header), restore = size(.restore), allGrey = size(.allGrey)
            precondition(row.height >= 20, "Row action \(row.height)pt is under the 20pt desktop minimum")
            // The three All buttons are large and Pause All is blue; row buttons are
            // standard.
            precondition(header.height > row.height && restore == header && allGrey.height == header.height,
                         "All buttons \(header.height)pt, rows \(row.height)pt")
            UserDefaults.standard.set("prominent", forKey: "ActionButtonLook")
            precondition(size(.row) == row, "The old comparison setting no longer changes the rows")
            UserDefaults.standard.removeObject(forKey: "ActionButtonLook")
        }
        print("PASS: row buttons are standard grey, at least 20pt; the three All buttons are large, Pause All and Resume All blue, Restart All grey")

        // Restart: exit and reopen each Claude conversation in its own tab, no wrap-up,
        // for updates, new tools and settings. Rows say Restarting…, never Paused; a
        // busy turn is waited for (the helper's own tests).
        do {
            // Versions: Claude Code keeps each version in its own folder; an
            // open tab runs the one it started with.
            let installed = ClaudeVersions.parse("/Users/x/.local/share/claude/versions/2.1.327")!
            precondition(installed.version == "2.1.327" && installed.folder == "/Users/x/.local/share/claude/versions")
            precondition(ClaudeVersions.parse("/opt/homebrew/Cellar/node/22.1.0/bin/node")?.folder != installed.folder,
                         "Another runtime’s version never passes for Claude’s")
            precondition(ClaudeVersions.parse("/usr/bin/claude") == nil)
            precondition(ClaudeVersions.isOlder("2.1.325", than: "2.1.327") && !ClaudeVersions.isOlder("2.1.327", than: "2.1.327"))
            precondition(!ClaudeVersions.isOlder("2.10.0", than: "2.9.9") && ClaudeVersions.isOlder("2.9", than: "2.9.1"))
            precondition(ClaudeVersions.running(pid: getpid(), alongside: installed) == nil)
            func claude(_ id: String, _ version: String?) -> GhosttyTab {
                GhosttyTab(id: id, name: id, terminals: [Terminal(id: "t-" + id, cwd: "/w", provider: .claude, sessionID: "s-" + id, agentVersion: version)])
            }
            var versions = inventory([claude("mobile", "2.1.325"), claude("intermission", "2.1.325"), claude("billing", "2.1.327"),
                                      claude("unknown", nil),
                                      GhosttyTab(id: "codex", name: "codex", terminals: [Terminal(id: "t-codex", cwd: "/w", provider: .codex, agentVersion: "0.1.0")])])
            precondition(versions.claudeTabsOnOlderVersion == 0, "No note when the installed version is unknown")
            versions.installedClaudeVersion = "2.1.327"
            precondition(versions.claudeTabsOnOlderVersion == 2)
            // Restart All and Save All fit on the Open Tabs heading, untruncated, and Save
            // All's outcome in the toolbar, even at the window's narrowest; every outcome
            // fits its slot in two lines at most.
            do {
                func width<V: View>(_ view: V) -> CGFloat {
                    let host = NSHostingView(rootView: view); host.frame = NSRect(x: 0, y: 0, width: 800, height: 100)
                    host.layoutSubtreeIfNeeded(); return host.fittingSize.width
                }
                let restart = width(Button {} label: { Label("Restart All", systemImage: SessionRowAction.restart.symbol).labelStyle(.titleAndIcon).imageScale(.small) }
                    .modifier(ActionButtonStyling(role: .allGrey)))
                let save = width(Button {} label: { Label("Save All", systemImage: SessionRowAction.pause.symbol).labelStyle(.titleAndIcon).imageScale(.small) }
                    .modifier(ActionButtonStyling(role: .header)))
                // The heading: margins, icon, word, the recaps button, then both buttons.
                let title = width(Text("Open Tabs").font(SessionPanel.headingFont))
                let needed = 10 + 10 + 20 + 6 + title + 6 + 24 + 8 + restart + 6 + save + 10 + 10
                precondition(needed <= sessionWindowMinWidth, "The Open Tabs heading needs \(needed)pt of \(sessionWindowMinWidth)pt")
                // The toolbar: traffic lights and their margin, then the outcome.
                precondition(80 + AllActions.outcomeWidth + 20 <= sessionWindowMinWidth)
                let phases: [(WorkspaceSaver.Phase, [String]?, Bool, Bool)] = [
                    (.pausing(name: "x", total: 12), [], false, false), (.done(name: "x", launch: 1), [], false, false),
                    (.done(name: "x", launch: 1), nil, false, false), (.done(name: "x", launch: 1), [], true, false),
                    (.done(name: "x", launch: 1), [], false, true), (.done(name: "x", launch: 1), Array(repeating: "a", count: 12), false, false),
                    (.failed("Nothing saved: couldn’t write the tabs to disk"), [], false, false),
                    (.failed("Restore All stopped partway"), [], false, false)]
                for (phase, running, failing, restarting) in phases {
                    let words = WorkspaceSaver.status(phase, stillRunning: running, remaining: 12, autosaveFailing: failing, restarting: restarting)
                    let host = NSHostingView(rootView: Text(words).font(.system(size: 12)).fixedSize())
                    // The badge and its gap come out of the slot.
                    let room = AllActions.outcomeWidth - 22
                    precondition(host.fittingSize.width <= room * 1.8, "\(words): \(host.fittingSize.width) of \(room)")
                }
            }
            // A tab behind the installed Claude Code says so: "Older Claude Code
            // version".
            precondition(SessionPanel.olderVersionHelp == "Older Claude Code version. Restart to update.")
            // A yellow exclamation beside Restart, rimmed like the other status marks,
            // with hover text.
            precondition(SessionPanel.olderVersionSymbol == "exclamationmark" && SessionPanel.olderVersionColor == .systemYellow)
            // The menu draws its own tooltip under the pointer, kept on screen.
            do {
                let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)
                let under = HoverTip.frame(for: NSSize(width: 200, height: 20), at: NSPoint(x: 500, y: 400), within: screen)
                precondition(under.maxY < 400 && under.minX == 496, "Below and beside the pointer")
                let edge = HoverTip.frame(for: NSSize(width: 200, height: 20), at: NSPoint(x: 990, y: 10), within: screen)
                precondition(edge.maxX <= 996 && edge.minY > 10, "Kept on screen at the corner")
                // Hover is tracked even while Intermission isn't the active app.
                precondition(HoverTipArea.TipView.trackingOptions.contains(.activeAlways))
                precondition(HoverTipArea.TipView(text: "x").hitTest(.zero) == nil, "Clicks pass through to the row")
            }
            let rows = SessionPanelModel(); rows.update(versions, reset: true)
            precondition(rows.sessions.filter { SessionPanel.isOutdated($0, installed: versions.installedClaudeVersion) }.map(\.tab.name)
                         == ["mobile", "intermission"], "Only tabs behind the installed version")
            precondition(!rows.sessions.contains { SessionPanel.isOutdated($0, installed: nil) }, "No arrow when the installed version is unknown")

            // Who can restart: a live, identified Claude tab with no pause or restart of
            // its own under way. Never Codex, an unidentified or headless agent, a saved
            // session, or a conversation Restore holds.
            let eligibility = PauseCoordinator(directory: temporary.appendingPathComponent("restart-eligibility"))
            let model = SessionPanelModel()
            let codexTab = GhosttyTab(id: "codex", name: "codex", terminals: [Terminal(id: "t-codex", cwd: "/w", provider: .codex)])
            let unidentified = GhosttyTab(id: "u", name: "u", terminals: [Terminal(id: "t-u", cwd: "/w", provider: .claude)])
            let shell = GhosttyTab(id: "sh", name: "sh", terminals: [Terminal(id: "t-sh", cwd: "/w")])
            model.update(inventory([claude("mobile", nil), claude("billing", nil), codexTab, unidentified, shell]), reset: true)
            func eligible() -> [String] { model.sessions.filter { eligibility.canRestart($0) }.map(\.tab.name) }
            precondition(eligible() == ["mobile", "billing"], "\(eligible())")
            // Only shells, Codex or an unidentified Claude: Pause All is off.
            let pauseAllSettings = SettingsStore(url: temporary.appendingPathComponent("pause-all-settings.json"))
            precondition(SessionPanel.canPauseAll(model.sessions, pause: eligibility, settings: pauseAllSettings))
            let nothingToPause = SessionPanelModel()
            nothingToPause.update(inventory([codexTab, unidentified, shell]), reset: true)
            precondition(!SessionPanel.canPauseAll(nothingToPause.sessions, pause: eligibility, settings: pauseAllSettings))
            print("PASS: Pause All is off when no open Claude session can pause")
            precondition(eligibility.reserve(["s-billing"]).isEmpty)
            precondition(eligible() == ["mobile"], "Restore’s conversations can’t restart")
            eligibility.release(["s-billing"])
            var paused = PauseSnapshot(surfaceID: "s-billing", phase: "paused", activities: [], summary: "", detail: "Paused",
                                       name: "billing", identity: PauseIdentity(provider: .claude, sessionID: "s-billing", cwd: "/w"))
            eligibility.receive(paused)
            let pausedShell = GhosttyTab(id: "billing", name: "billing", terminals: [Terminal(id: "t-billing", cwd: "/w")])
            model.update(inventory([claude("mobile", nil), pausedShell]), operations: eligibility.operations, reset: true)
            precondition(eligible() == ["mobile"], "A paused conversation resumes; it doesn’t restart")
            // Its conversation running again in a tab: it can.
            model.update(inventory([claude("mobile", nil), claude("billing", nil)]), operations: eligibility.operations, reset: true)
            precondition(eligible() == ["mobile", "billing"], "\(eligible())")
            paused.phase = "running"
            eligibility.receive(paused)
            model.update(inventory([claude("mobile", nil), claude("billing", nil)]), operations: eligibility.operations, reset: true)
            precondition(eligible() == ["mobile", "billing"])
            var savedRow = model.sessions[0]; savedRow.saved = true
            precondition(!eligibility.canRestart(savedRow))

            // What a row says through a restart: waiting (with Cancel), then
            // Restarting… through exit and resume, never Paused, then Running.
            let session = model.sessions[1]
            func shown(_ phase: String, stage: String? = nil, busy: Bool = true, notice: String? = nil,
                       detail: String = "Waiting to restart…") -> SessionRowPresentation {
                var op = PauseSnapshot(surfaceID: "s-billing", phase: phase, activities: [], summary: "", detail: detail,
                    name: "billing", identity: PauseIdentity(provider: .claude, sessionID: "s-billing", cwd: "/w"),
                    requestID: "r", retryStage: stage, notice: notice, restart: true)
                if phase == "paused" { op.pausedAt = Date().timeIntervalSince1970 }
                return SessionRowPresentation(session: session, operation: op, busy: busy)
            }
            let waiting = shown("preparing", stage: "restart-wait")
            precondition(waiting.status == .restarting && waiting.action == .cancel && waiting.activity == "Waiting to restart…")
            let needsInput = shown("preparing", stage: "restart-wait", detail: "Waiting to restart: Claude needs your input.")
            precondition(needsInput.activity == "Waiting to restart: Claude needs your input.")
            for (phase, stage) in [("ready", "checkpoint"), ("stopping", "stop"), ("paused", "stop"), ("resuming", "resume")] {
                let row = shown(phase, stage: stage, detail: "Restarting…")
                // Until the exit starts it can still be cancelled; after, nothing.
                precondition(row.status == .restarting && row.action == (phase == "ready" ? .cancel : nil) && row.activity == nil,
                             "\(phase): \(String(describing: row.status)) \(String(describing: row.action))")
            }
            let gaveUp = shown("running", busy: false, notice: "Not restarted: Claude was still working after 30 minutes. Nothing was stopped.", detail: "Running")
            precondition(gaveUp.status == .running && gaveUp.action == .pause && gaveUp.activity?.hasPrefix("Not restarted") == true)
            let queued = SessionRowPresentation(session: session, operation: nil, queued: true, queuedForRestart: true)
            precondition(queued.status == .restarting && queued.action == .cancel && queued.activity == "Waiting to restart…")
            let failed = shown("attention", stage: "resume", busy: false, detail: "Couldn’t confirm the session opened. Check the tab; it wasn’t tried again.")
            precondition(failed.status == .attention && failed.action == .retry)
            // Waiting on a busy conversation says which kind of wait it is.
            precondition(shown("preparing", stage: "restart-wait", detail: "Waiting for its reply…").activity == "Waiting for its reply…")
            precondition(shown("preparing", stage: "restart-wait", detail: "Waiting for background work…").activity == "Waiting for background work…")
            // Exited but never reopened (Intermission or its helper stopped
            // mid-restart): it says so, with Resume, rather than plain Paused.
            var exitedOp = PauseSnapshot(surfaceID: "s-billing", phase: "paused", activities: [], summary: "", detail: "Paused",
                name: "billing", identity: PauseIdentity(provider: .claude, sessionID: "s-billing", cwd: "/w"),
                requestID: "r", retryStage: "stop", restart: true)
            exitedOp.pausedAt = Date().timeIntervalSince1970 - 60
            let shellTab = GhosttyTab(id: "billing", name: "billing", terminals: [Terminal(id: "t-billing", cwd: "/w")])
            let interrupted = SessionRowPresentation(session: PanelSession(window: GhosttyWindow(id: "w", tabs: [shellTab]), tab: shellTab,
                                                                           operationID: "s-billing"),
                                                     operation: exitedOp, capturedAt: 0)
            precondition(interrupted.status == .paused && interrupted.action == .resume
                         && interrupted.activity == "The restart was interrupted. Restore opens the session again.")

            // Pause All's "Safe to quit" never shows while a restart is under way.
            precondition(!WorkspaceSaver.isSafe(.done(name: "x", launch: nil), stillRunning: [], autosaveFailing: false, restarting: true))
            precondition(WorkspaceSaver.isSafe(.done(name: "x", launch: nil), stillRunning: [], autosaveFailing: false))
            precondition(WorkspaceSaver.status(.done(name: "x", launch: nil), stillRunning: [], remaining: 0, autosaveFailing: false, restarting: true)
                         == "Waiting for a restart to finish…")
        }

        // Restart Sessions runs one tab at a time, passes each exact
        // conversation and tab to the helper, cancels queued tabs, repeats a
        // refused Restart as a Restart (never a Pause), and never overlaps
        // Save Workspace's pauses.
        do {
            let restartRoot = temporary.appendingPathComponent("restart-batch")
            try FileManager.default.createDirectory(at: restartRoot, withIntermediateDirectories: true)
            let restartFixture = restartRoot.appendingPathComponent("restart_fixture.py")
            try #"""
            import json, os, pathlib, sys, time
            root = pathlib.Path(os.environ['INTERMISSION_DATA_DIR'])
            action, surface = sys.argv[1:3]
            if action == 'cancel':
                (root / (surface + '.cancelled')).write_text('')
                print(json.dumps(dict(cancelRequested=True)), flush=True)
                sys.exit(0)
            with (root / 'calls').open('a') as log:
                log.write(json.dumps(sys.argv[1:]) + '\n')
            snapshot = dict(surfaceID=surface, phase='preparing', activities=[], summary='', detail='Waiting to restart…',
                            name=surface, requestID=surface, retryStage='restart-wait', restart=True, updatedAt=time.time())
            if surface == 's-refused' and not (root / 'allow').exists():
                print(json.dumps(dict(error='The conversation changed since Restart was selected. No action was taken.', preflight=True, previous=None)), flush=True)
                sys.exit(1)
            def publish(phase, detail):
                snapshot.update(phase=phase, detail=detail)
                print(json.dumps(snapshot), flush=True)
            publish('preparing', 'Waiting for background work…' if surface == 's-slow' else 'Waiting to restart…')
            time.sleep(.8 if surface == 's-slow' else .1)
            publish('paused', 'Paused')
            time.sleep(.05)
            publish('resuming', 'Resuming the exact conversation…')
            time.sleep(.05)
            snapshot['retryStage'] = None
            publish('running', 'Running')
            with (root / 'calls').open('a') as log:
                log.write(json.dumps(['done', surface]) + '\n')
            """#.write(to: restartFixture, atomically: true, encoding: .utf8)
            guard let restartRuntime = PythonRuntime.find() else { fatalError("No working test Python") }
            let restarts = PauseCoordinator(directory: restartRoot.appendingPathComponent("operations"), helperURL: restartFixture, interpreter: restartRuntime)
            let model = SessionPanelModel()
            let tabs = ["one", "two", "three", "slow"].map { id in
                GhosttyTab(id: id, name: id, terminals: [Terminal(id: "t-" + id, cwd: "/w", provider: .claude, sessionID: "s-" + id)])
            } + [GhosttyTab(id: "codex", name: "codex", terminals: [Terminal(id: "t-codex", cwd: "/w", provider: .codex)])]
            model.update(inventory(tabs), reset: true)
            // Every tab restarts on its own, in parallel.
            precondition(restarts.restartAll(model.sessions) == 4)
            precondition(restarts.restartAll(model.sessions) == 0, "No second batch over the first")
            precondition(restarts.pauseAll(model.sessions, settings: reloaded) == 0, "Save Workspace waits for Restart Sessions")
            precondition(restarts.batchKind == .restart && restarts.queued.isEmpty && restarts.busy.count == 4 && restarts.restartInProgress)
            var maximumActive = 0
            var othersRanWhileSlowWaited = false
            for _ in 0..<300 {
                maximumActive = max(maximumActive, restarts.busy.count)
                if restarts.busy.contains("s-slow"), restarts.operations["s-one"]?.phase == "running",
                   restarts.operations["s-three"]?.phase == "running" { othersRanWhileSlowWaited = true }
                if !restarts.hasWork { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            precondition(!restarts.hasWork && !restarts.restartInProgress)
            precondition(maximumActive == 4, "Every tab restarts at once: \(maximumActive)")
            precondition(othersRanWhileSlowWaited, "A tab still working never holds up the others")
            precondition(["s-one", "s-two", "s-three", "s-slow"].allSatisfy { restarts.operations[$0]?.phase == "running" })
            var calls = try String(contentsOf: restartRoot.appendingPathComponent("calls"), encoding: .utf8)
                .split(separator: "\n").map { try! JSONDecoder().decode([String].self, from: Data($0.utf8)) }
            let starts = calls.filter { $0.first == "restart" }
            precondition(Set(starts.map { $0 }) == Set(["one", "two", "three", "slow"].map {
                ["restart", "s-" + $0, "--expected-session", "s-" + $0, "--terminal", "t-" + $0] }), "\(starts)")
            // Nobody waits for anybody: the quick tabs finish while the slow one still waits.
            precondition(["s-one", "s-two", "s-three"].allSatisfy { id in calls.firstIndex(of: ["done", id])! < calls.firstIndex(of: ["done", "s-slow"])! },
                         "\(calls)")
            calls = []

            // A refused Restart shows why, and Try Again restarts it again.
            let refusedTab = GhosttyTab(id: "refused", name: "refused", terminals: [Terminal(id: "t-refused", cwd: "/w", provider: .claude, sessionID: "s-refused")])
            restarts.run("restart", surface: "s-refused", name: "refused", expectedSessionID: "s-refused", terminalID: "t-refused")
            for _ in 0..<100 { if restarts.busy.isEmpty { break }; try await Task.sleep(nanoseconds: 20_000_000) }
            precondition(restarts.preflightErrors["s-refused"] != nil && restarts.operations["s-refused"] == nil)
            try Data().write(to: restartRoot.appendingPathComponent("allow"))
            restarts.run("retry", surface: "s-refused", name: "refused", expectedSessionID: "s-refused", terminalID: "t-refused")
            for _ in 0..<100 { if restarts.busy.isEmpty { break }; try await Task.sleep(nanoseconds: 20_000_000) }
            let lastCall = try String(contentsOf: restartRoot.appendingPathComponent("calls"), encoding: .utf8)
                .split(separator: "\n").map { try! JSONDecoder().decode([String].self, from: Data($0.utf8)) }
                .last { $0.first != "done" }
            precondition(lastCall?.first == "restart", "Try Again after a refused Restart must restart, not pause: \(String(describing: lastCall))")
            precondition(restarts.operations["s-refused"]?.phase == "running")
            _ = refusedTab

            // And the other way: Restart Sessions waits for Save Workspace's pauses.
            let pauses = PauseCoordinator(directory: restartRoot.appendingPathComponent("pause-ops"), helperURL: restartFixture, interpreter: restartRuntime)
            model.update(inventory(tabs), reset: true)
            precondition(pauses.pauseAll(model.sessions, settings: reloaded) == 4)
            precondition(pauses.batchKind == .pause)
            precondition(pauses.restartAll(model.sessions) == 0, "Restart Sessions waits for Save Workspace")
            precondition(!model.sessions.contains { pauses.canRestart($0) }, "No single-tab Restart during Save Workspace either")
            for id in ["s-one", "s-two", "s-three", "s-slow"] { pauses.cancel(id) }
            for _ in 0..<200 { if !pauses.hasWork { break }; try await Task.sleep(nanoseconds: 20_000_000) }
        }
        print("PASS: Restart reopens each Claude conversation in its own tab one at a time, says Restarting… throughout, counts tabs on an older Claude Code, and never overlaps Save Workspace")

        if let index = CommandLine.arguments.firstIndex(of: "--render"), CommandLine.arguments.indices.contains(index + 1) {
            let output = URL(fileURLWithPath: CommandLine.arguments[index + 1])
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                // Settings: both pages, the app's own SwiftUI in a drawn window frame
                // (an offscreen render can't draw the real one).
                for (pane, section) in [("general", SettingsSection.general), ("before-pausing", .beforePausing), ("status", .status)] {
                    AgentSpinner.renderSeconds = 0.3
                    defer { AgentSpinner.renderSeconds = nil }
                    let view = SettingsChrome(title: "Intermission Settings", section: section,
                                              detail: SettingsDetail(section: section, store: reloaded, styles: MarkStyleStore.shared))
                    try render(view, width: 720, appearance: appearance,
                               to: output.appendingPathComponent("settings-\(pane)-" + label + ".png"))
                }
                // Wrap-up on with no instruction: the card says so.
                let emptyStore = SettingsStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("empty-\(UUID().uuidString).json"))
                emptyStore.update(.claude, PreparationSettings(enabled: true, instruction: ""))
                try render(SettingsChrome(title: "Intermission Settings", section: .beforePausing,
                                          detail: SettingsDetail(section: .beforePausing, store: emptyStore, styles: MarkStyleStore.shared)),
                           width: 720, appearance: appearance, to: output.appendingPathComponent("settings-empty-instruction-" + label + ".png"))
                // The detail alone, 440 × 720 points, one pixel per point.
                do {
                    let hosting = NSHostingView(rootView: SettingsDetail(section: .beforePausing, store: emptyStore, styles: MarkStyleStore.shared))
                    hosting.appearance = NSAppearance(named: appearance)
                    hosting.frame = NSRect(x: 0, y: 0, width: 440, height: 720)
                    hosting.layoutSubtreeIfNeeded()
                    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 440, pixelsHigh: 720, bitsPerSample: 8, samplesPerPixel: 4,
                                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    bitmap.size = NSSize(width: 440, height: 720)
                    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!
                        .write(to: output.appendingPathComponent("settings-empty-detail-440-" + label + ".png"))
                }
                let renderPause = PauseCoordinator(directory: temporary.appendingPathComponent("render-empty"))
                var savedHome = retained
                savedHome.name = "docs"
                savedHome.pausedAt = Date().timeIntervalSince1970 - 5400
                renderPause.receive(savedHome)
                let model = SessionPanelModel()
                let tabs = [
                    GhosttyTab(id: "docs-tab", name: "docs", terminals: [Terminal(id: retained.currentTerminalID, cwd: "/Users/example/projects/docs", provider: .claude, sessionID: "new-docs")]),
                    GhosttyTab(id: "mobile-tab", name: "mobile", terminals: [Terminal(id: "mobile-terminal", cwd: "/Users/example/work/mobile", provider: .claude, sessionID: "mobile-current")]),
                    GhosttyTab(id: "api-tab", name: "api", terminals: [Terminal(id: "api-terminal", cwd: "/Users/example/work/api", provider: .codex)])
                ]
                model.update(inventory(tabs), operations: renderPause.operations, reset: true)
                let view = SessionPanel(store: SessionStore(), pause: renderPause, settings: reloaded, model: model,
                                        open: { _ in })
                try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent("panel-" + label + ".png"))
                // Recaps: a button after each Claude row's dot and one on the heading;
                // closed, then all open.
                do {
                    let home = NSHomeDirectory()
                    let recapTabs = remoteTabs(home).prefix(1) + localTabs(home) + [GhosttyTab(id: "house", name: "✳ house", terminals: [
                        Terminal(id: "t-house", cwd: home + "/projects/house", provider: .claude, sessionID: "s-house")])]
                    let fixed = ["s-ops": Recap(text: "Moving the docs site to the new theme, which now builds cleanly. Next, fix the broken links in the API reference, then choose a quiet time to deploy it.", at: Date().addingTimeInterval(-3 * 3600 - 60)),
                                 "s-intermission": Recap(text: "The pricing page is live on the website. Next, choose how the plans show on phones.", at: Date().addingTimeInterval(-720))]
                    for (state, open) in [("closed", Set<String>()), ("open", Set(fixed.keys))] {
                        let recapModel = SessionPanelModel()
                        let recapInventory = inventory(Array(recapTabs))
                        recapModel.update(recapInventory, operations: [:], reset: true)
                        let recapPause = PauseCoordinator(directory: temporary.appendingPathComponent("render-recaps-" + state + label))
                        let recapView = SessionPanel(store: SessionStore(preview: recapInventory), pause: recapPause, settings: reloaded, model: recapModel,
                                                     open: { _ in },
                                                     recaps: RecapStore(fixed: fixed, open: open))
                        try render(recapView, width: 760, appearance: appearance, to: output.appendingPathComponent("recaps-" + state + "-" + label + ".png"))
                        // A long recap in a narrow window: cut at three lines, its age kept.
                        if state == "open" {
                            let long = Recap(text: String(repeating: "Moved the billing jobs onto the new queue and checked every retry. ", count: 12),
                                             at: Calendar.current.date(byAdding: .day, value: -1, to: Date())!)
                            try render(RecapBlock(recap: long).frame(width: 426).padding(12).background(Color(nsColor: .textBackgroundColor)), width: 450, appearance: appearance,
                                       to: output.appendingPathComponent("recap-long-" + label + ".png"))
                        }
                        // The whole window as it opens, its toolbar empty until Save All runs.
                        if state == "open" {
                            try render(WindowFrame(toolbar: EmptyView(), content: recapView), width: 760, appearance: appearance,
                                       to: output.appendingPathComponent("window-" + label + ".png"))
                        }
                    }
                }
                // Restore after Ghostty closed: offered, under way, stopped; and a
                // saved session Restore is reopening, which offers no Resume.
                do {
                    let savedID = savedHome.identity?.sessionID ?? "docs"
                    let restoreSnapshot = WorkspaceSnapshot(capturedAt: Date().timeIntervalSince1970 - 1800, windows: [.init(tabs: [
                        .init(title: "mobile", cwd: "/m", provider: .claude, conversation: .init(provider: .claude, id: "c-mobile", cwd: "/m", paused: false)),
                        .init(title: "api | work", cwd: "/b", provider: .codex),
                        .init(title: "billing", cwd: "/f", provider: .claude, conversation: .init(provider: .claude, id: "c-billing", cwd: "/f", paused: true)),
                        .init(title: "docs", cwd: "/h", provider: .claude, conversation: .init(provider: .claude, id: savedID, cwd: "/h", paused: true)),
                        .init(title: "~/code", cwd: "/c")])])
                    let restorePlan = RestorePlan.make(restoreSnapshot, openConversations: [], folderExists: { _ in true })
                    let offered = RestoreOffer(snapshot: restoreSnapshot, record: RestoreRecord(snapshot: restoreSnapshot.capturedAt, plan: restorePlan, now: 0))
                    var underWay = offered
                    underWay.running = true
                    for index in 0..<3 { underWay.record.items[index].state = .created }
                    underWay.record.items[3].state = .requested
                    var halted = underWay
                    halted.running = false
                    halted.record.items[3].state = .uncertain
                    var closed = offered
                    closed.ghosttyClosed = true
                    let restoreTabs = Array(tabs.dropFirst())
                    // After a restore: its notes on the restored tabs' rows.
                    let restoredNotes = ["mobile-terminal": "Not wrapped up before Ghostty closed; it continues from its last reply.",
                                         "api-terminal": "Codex couldn’t be identified, so it wasn’t restarted."]
                    for (state, shown) in [("offered", offered), ("running", underWay), ("stopped", halted), ("closed", closed), ("restored", nil)] {
                        let restoreModel = SessionPanelModel()
                        restoreModel.update(inventory(restoreTabs), operations: renderPause.operations, reset: true)
                        restoreModel.restores = shown.map { [$0] } ?? []
                        if state == "restored" { restoreModel.restoreNotes = restoredNotes }
                        if state == "offered" { precondition(restoreModel.savedConversations.count == 1) }
                        // Restore holds its conversations while running or stopped.
                        let holds = state == "running" || state == "stopped"
                        if holds { precondition(renderPause.reserve([savedID]).isEmpty) }
                        let restoreView = SessionPanel(store: SessionStore(), pause: renderPause, settings: reloaded, model: restoreModel,
                            open: { _ in })
                        try render(restoreView, width: 760, appearance: appearance,
                                   to: output.appendingPathComponent("restore-" + state + "-" + label + ".png"))
                        if holds { renderPause.release([savedID]) }
                    }
                }
                // Save Workspace and the Restore section, from real tab shapes: naming
                // (replacing the last save), saved and safe, saved with a conversation
                // still running, and both restore rows.
                do {
                    let home = NSHomeDirectory()
                    let liveTabs = realisticTabs(home)
                    // With `hop` in settings, a joined window offers Restart.
                    let remoteSettings: () -> [String] = { ["hop"] }
                    let slotDirectory = temporary.appendingPathComponent("render-slot-" + label)
                    let slot = SavedWorkspaceStore(directory: slotDirectory)
                    let renderSaver = WorkspaceSaver(store: slot)
                    let earlier = WorkspaceSnapshot(ghosttyLaunchedAt: 1, capturedAt: Date().timeIntervalSince1970 - 7200, windows: [.init(tabs: [])])
                    try slot.replace(with: SavedWorkspace(name: "Monday wrap", savedAt: earlier.capturedAt, snapshot: earlier), now: 0)
                    // The Autosaved row while its run is open: saved a moment
                    // ago (Resume All disabled), or failing.
                    let liveSnapshot = WorkspaceSnapshot.capture(inventory(liveTabs), operations: [:], ghosttyLaunchedAt: 1,
                                                                 now: Date().timeIntervalSince1970 - 40)
                    let autosavedNote = SessionPanel.autosaveNote(savedAt: Date().timeIntervalSince1970 - 40, error: nil, current: liveSnapshot)
                    func saveView(_ state: String, tabs: [GhosttyTab], operations: [String: PauseSnapshot] = [:],
                                  autosave: AutosaveNote? = autosavedNote) throws {
                        let liveInventory = inventory(tabs)
                        let statePause = PauseCoordinator(directory: temporary.appendingPathComponent("render-save-" + state + label))
                        statePause.rejoinCommands = remoteSettings
                        for operation in operations.values { statePause.receive(operation) }
                        let model = SessionPanelModel()
                        model.update(liveInventory, operations: statePause.operations, reset: true)
                        model.autosave = autosave
                        let view = SessionPanel(store: SessionStore(preview: liveInventory), pause: statePause,
                                                settings: reloaded, model: model, open: { _ in },
                                                saver: renderSaver)
                        try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent("save-" + state + "-" + label + ".png"))
                    }
                    // Before any save is under way, so no save outcome line competes with it.
                    try saveView("autosave-failing", tabs: liveTabs,
                                 autosave: SessionPanel.autosaveNote(savedAt: nil, error: CocoaError(.fileWriteOutOfSpace), current: liveSnapshot))
                    var finishRender: (@MainActor () -> Void)?
                    renderSaver.save(snapshot: WorkspaceSnapshot.capture(inventory(liveTabs), operations: [:], ghosttyLaunchedAt: 1,
                        now: Date().timeIntervalSince1970), pauseAll: { done in finishRender = done; return 2 }, operations: { [:] })
                    try saveView("pausing", tabs: liveTabs)
                    finishRender?()
                    let realisticLocal = [("ops", home + "/projects/ops"), ("intermission", home + "/projects/intermission")]
                    let (partialInventory, partialOperations) = savedWorkspaceFixture(stillRunning: ["intermission"], local: realisticLocal,
                                                                                      before: remoteTabs(home), plainTab: false)
                    try saveView("partial", tabs: partialInventory.windows[0].tabs, operations: partialOperations)
                    let (savedInventory, savedOperations) = savedWorkspaceFixture(local: realisticLocal, before: remoteTabs(home), plainTab: false)
                    try saveView("saved", tabs: savedInventory.windows[0].tabs, operations: savedOperations)
                    // Pause All done with the joined tabs disconnected: paused, with
                    // Resume, like the local ones.
                    do {
                        let detachPause = PauseCoordinator(directory: temporary.appendingPathComponent("render-detached-" + label))
                        detachPause.rejoinCommands = remoteSettings
                        detachPause.detacher = { target in .done(ShellIdentity(pid: target.foreground, start: "Sun Nov 22 08:00:00 2026", name: "zsh")) }
                        for operation in savedOperations.values { detachPause.receive(operation) }
                        let joinedModel = SessionPanelModel()
                        joinedModel.update(savedInventory, operations: detachPause.operations, reset: true)
                        _ = detachPause.pauseAll(joinedModel.openSessions.filter { detachPause.canDetach($0) }, settings: reloaded)
                        var waited = 0
                        while !detachPause.detaching.isEmpty && waited < 300 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                        let asShells = Inventory(running: true, windows: savedInventory.windows.map { window in
                            GhosttyWindow(id: window.id, tabs: window.tabs.map { tab in
                                GhosttyTab(id: tab.id, name: tab.terminals.contains { $0.remote != nil } ? "~" : (tab.terminals.first?.provider == nil ? tab.terminals.first?.displayedFolder ?? tab.name : tab.name), terminals: tab.terminals.map { terminal in
                                    var shell = terminal; shell.remote = nil; shell.remoteAgent = nil
                                    if terminal.remote != nil { shell.processStart = "Sun Nov 22 08:00:00 2026"; shell.processCommand = "-zsh" }
                                    return shell
                                }, focusedTerminalID: tab.focusedTerminalID, nameOverride: tab.nameOverride)
                            }, selectedTabID: window.selectedTabID)
                        })
                        let shown = detachPause.decorateDetached(asShells)
                        precondition(shown.windows[0].tabs.filter { $0.terminals[0].detached == true }.count == 3)
                        let model = SessionPanelModel()
                        model.update(shown, operations: detachPause.operations, reset: true)
                        model.autosave = SessionPanel.autosaveNote(savedAt: Date().timeIntervalSince1970 - 20, error: nil,
                            current: WorkspaceSnapshot.capture(shown, operations: detachPause.operations, ghosttyLaunchedAt: 1, now: Date().timeIntervalSince1970))
                        let view = SessionPanel(store: SessionStore(preview: shown), pause: detachPause, settings: reloaded, model: model,
                                                open: { _ in }, saver: renderSaver)
                        try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent("save-detached-" + label + ".png"))
                        // One place to save, one to restore: running, just saved,
                        // Ghostty reopened, some restored, and a new tab beside an older
                        // autosave.
                        do {
                            let now = Date().timeIntervalSince1970
                            let kept = WorkspaceSnapshot.capture(shown, operations: detachPause.operations, ghosttyLaunchedAt: 1, now: now - 60)!
                            let userSaved = SavedWorkspace(name: "x", savedAt: now - 60, snapshot: kept)
                            let blankTab = GhosttyTab(id: "new", name: "~", terminals: [Terminal(id: "t-new", cwd: home)])
                            let older = WorkspaceSnapshot(ghosttyLaunchedAt: 0, capturedAt: now - 90000, windows: [.init(tabs: [
                                .init(title: "docs", cwd: "/h", provider: .claude, conversation: .init(provider: .claude, id: "c-docs", cwd: "/h", paused: false))])])
                            func offer(_ snapshot: WorkspaceSnapshot, _ source: RestoreSource) -> RestoreOffer {
                                RestoreOffer(snapshot: snapshot, record: RestoreRecord(snapshot: snapshot.capturedAt,
                                    plan: RestorePlan.make(snapshot, openConversations: [], folderExists: { _ in true }), now: 0), source: source)
                            }
                            let runningAgain = Inventory(running: true, windows: [GhosttyWindow(id: "w",
                                tabs: Array(liveTabs.prefix(3)) + Array(shown.windows[0].tabs.dropFirst(3)))])
                            let withNewTab = Inventory(running: true, windows: [GhosttyWindow(id: "w", tabs: shown.windows[0].tabs + [blankTab])])
                            let idle = PauseCoordinator(directory: temporary.appendingPathComponent("render-one-place-" + label))
                            idle.rejoinCommands = remoteSettings
                            // As it is after Save All, quit and reopen: the saved
                            // sessions are still there too, which an empty coordinator
                            // would hide.
                            let after = PauseCoordinator(directory: temporary.appendingPathComponent("render-one-place-after-" + label))
                            after.rejoinCommands = remoteSettings
                            for operation in savedOperations.values { after.receive(operation) }
                            let closedOne = PauseCoordinator(directory: temporary.appendingPathComponent("render-one-place-closed-" + label))
                            closedOne.rejoinCommands = remoteSettings
                            closedOne.receive(savedOperations["s-intermission"]!)
                            // The README's picture: two working, one waiting for an answer.
                            if label == "light" {
                                AgentSpinner.renderSeconds = 0.3
                                let activity: [String: AgentActivity] = ["t-devbox-mobile": .idle, "t-devbox-billing": .busy, "t-ops": .waiting, "t-intermission": .busy]
                                let names = ["t-intermission": ("✳ website", "/projects/website"), "t-ops": ("✳ docs", "/projects/docs")]
                                let picture = inventory(liveTabs.map { tab in
                                    GhosttyTab(id: tab.id, name: names[tab.terminals[0].id]?.0 ?? tab.name, terminals: tab.terminals.map { terminal in
                                        var terminal = terminal
                                        terminal.agentActivity = activity[terminal.id]
                                        guard let folder = names[terminal.id]?.1 else { return terminal }
                                        return Terminal(id: terminal.id, cwd: home + folder, provider: terminal.provider, sessionID: terminal.sessionID, agentActivity: terminal.agentActivity)
                                    }) })
                                let model = SessionPanelModel()
                                model.update(picture, operations: [:], reset: true)
                                model.autosave = SessionPanel.autosaveNote(savedAt: now - 20, error: nil, current: kept, saved: userSaved)
                                try render(SessionPanel(store: SessionStore(preview: picture), pause: idle, settings: reloaded, model: model, open: { _ in }, saver: WorkspaceSaver(store: SavedWorkspaceStore(directory: temporary.appendingPathComponent("readme-slot")))).environment(\.controlActiveState, .key),
                                    width: 760, appearance: appearance, to: output.appendingPathComponent("readme.png"))
                                AgentSpinner.renderSeconds = nil
                            }
                            let states: [(String, Inventory, PauseCoordinator, [RestoreOffer])] = [
                                ("running", inventory(liveTabs), idle, []), ("saved", shown, detachPause, []),
                                ("reopened", inventory([blankTab]), after, [offer(kept, .saved)]),
                                ("saved-then-closed", inventory(Array(liveTabs.prefix(4))), closedOne, []),
                                ("some-restored", runningAgain, detachPause, []),
                                ("new-tab-older-autosave", withNewTab, detachPause, [offer(older, .autosaved)])]
                            for (state, tabs, coordinator, offers) in states {
                                let model = SessionPanelModel()
                                model.update(tabs, operations: coordinator.operations, reset: true)
                                model.restores = offers
                                model.autosave = SessionPanel.autosaveNote(savedAt: now - 20, error: nil,
                                    current: WorkspaceSnapshot.capture(tabs, operations: coordinator.operations, ghosttyLaunchedAt: 1, now: now), saved: userSaved)
                                let view = SessionPanel(store: SessionStore(preview: tabs), pause: coordinator, settings: reloaded, model: model,
                                    open: { _ in },
                                    saver: state == "saved" ? renderSaver : WorkspaceSaver(store: SavedWorkspaceStore(directory: temporary.appendingPathComponent("one-place-slot-" + label))))
                                try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent("one-place-" + state + "-" + label + ".png"))
                            }
                        }
                    }
                    // After Pause All, Ghostty's window closed; the "Safe to quit" line
                    // ends with its job.
                    do {
                        let noWindows = Inventory(running: true, windows: [])
                        renderSaver.refresh(ghosttyRunning: true, launch: 1, windows: 0)
                        precondition(renderSaver.phase == nil)
                        let model = SessionPanelModel()
                        model.update(noWindows, operations: [:], reset: true)
                        let view = SessionPanel(store: SessionStore(preview: noWindows), pause: PauseCoordinator(directory: temporary.appendingPathComponent("render-after-pause" + label)),
                                                settings: reloaded, model: model, open: { _ in },
                                                saver: renderSaver)
                        try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent("save-windows-closed-" + label + ".png"))
                    }

                    // Pause All of every tab, quit, Ghostty opened and closed with
                    // one blank tab, opened again. One row, "Saved today at…". Then a
                    // different set of tabs autosaved after it: both rows. Driven
                    // through the real RestoreController.
                    do {
                        let dir = temporary.appendingPathComponent("render-saved-" + label + UUID().uuidString)
                        let liveStore = WorkspaceSnapshotStore(directory: dir)
                        let slot = SavedWorkspaceStore(directory: dir)
                        do {
                            var six = WorkspaceSnapshot.capture(inventory(liveTabs), operations: [:], ghosttyLaunchedAt: 1795800000, now: 1795817607)!
                            var mine = SavedWorkspace(name: "x", savedAt: 1795817000, snapshot: six)
                            mine.snapshot.capturedAt = 1795817000
                            for w in mine.snapshot.windows.indices { for t in mine.snapshot.windows[w].tabs.indices where mine.snapshot.windows[w].tabs[t].rejoin != nil {
                                mine.snapshot.windows[w].tabs[t].detached = true } }
                            try slot.replace(with: mine, now: mine.savedAt)
                            six.endReason = .processEnded
                            try FileManager.default.createDirectory(at: liveStore.previousDirectory, withIntermediateDirectories: true)
                            try JSONEncoder().encode(six).write(to: liveStore.previousDirectory.appendingPathComponent("1795817607.json"))
                            var blank = WorkspaceSnapshot(ghosttyLaunchedAt: 1795817630, capturedAt: 1795817634, windows: [.init(tabs: [.init(title: "~", cwd: home)])])
                            blank.endedAt = 1795817640; blank.endReason = .processEnded
                            try JSONEncoder().encode(blank).write(to: liveStore.previousDirectory.appendingPathComponent("1795817634.json"))
                            let blankTab = [GhosttyTab(id: "new", name: "~", terminals: [Terminal(id: "t-new", cwd: home)])]
                            func shown(_ name: String, launch: TimeInterval, tabs: [GhosttyTab]? = nil,
                                       recaps: RecapStore? = nil) throws {
                                let tabs = tabs ?? blankTab
                                let recaps = recaps ?? RecapStore(fixed: [:])
                                let controller = RestoreController(workspace: WorkspaceSnapshotStore(directory: dir), launchDate: { launch })
                                controller.refresh(inventory(tabs))
                                let model = SessionPanelModel()
                                model.update(inventory(tabs), operations: [:], reset: true)
                                model.restores = controller.offers
                                model.autosave = SessionPanel.autosaveNote(savedAt: Date().timeIntervalSince1970 - 5, error: nil,
                                    current: WorkspaceSnapshot.capture(inventory(tabs), operations: [:], ghosttyLaunchedAt: launch, now: Date().timeIntervalSince1970 - 5),
                                    saved: slot.current)
                                let view = SessionPanel(store: SessionStore(preview: inventory(tabs)),
                                    pause: PauseCoordinator(directory: temporary.appendingPathComponent("render-" + name + label + UUID().uuidString)),
                                    settings: reloaded, model: model, open: { _ in },
                                    saver: WorkspaceSaver(store: slot), recaps: recaps)
                                try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent(name + "-" + label + ".png"))
                            }
                            try shown("saved-after-pause-all", launch: 1795817700)
                            // The tabs open, a save and an autosave of different tabs:
                            // each way of telling the two sections apart.
                            func sections() throws {
                                do {
                                    let controller = RestoreController(workspace: WorkspaceSnapshotStore(directory: dir), launchDate: { 1795823700 })
                                    // As in a real window: every Claude tab shows its state
                                    // mark at the left, level with the headings' icons.
                                    let marked = liveTabs.map { tab -> GhosttyTab in
                                        GhosttyTab(id: tab.id, name: tab.name, terminals: tab.terminals.map { terminal in
                                            var terminal = terminal
                                            if terminal.provider == .claude || terminal.remoteAgent == .claude {
                                                terminal.agentActivity = terminal.id.hasSuffix("ops") ? .busy : .idle }
                                            return terminal
                                        }, focusedTerminalID: tab.focusedTerminalID)
                                    }
                                    let open = inventory(marked)
                                    controller.refresh(open)
                                    let model = SessionPanelModel()
                                    model.update(open, operations: [:], reset: true)
                                    model.restores = controller.offers
                                    model.autosave = SessionPanel.autosaveNote(savedAt: Date().timeIntervalSince1970 - 5, error: nil,
                                        current: WorkspaceSnapshot.capture(open, operations: [:], ghosttyLaunchedAt: 1795823700, now: Date().timeIntervalSince1970 - 5),
                                        saved: slot.current)
                                    let view = SessionPanel(store: SessionStore(preview: open),
                                        pause: PauseCoordinator(directory: temporary.appendingPathComponent("render-sections" + label + UUID().uuidString)),
                                        settings: reloaded, model: model, open: { _ in }, saver: WorkspaceSaver(store: slot))
                                    try render(WindowFrame(toolbar: EmptyView(), content: view), width: 760, appearance: appearance,
                                               to: output.appendingPathComponent("sections-" + label + ".png"))
                                }
                            }
                            // The save's own tab names: the filed run's disconnected tabs
                            // read "~", which the names option would show.
                            var different = mine.snapshot
                            different.endReason = .processEnded
                            different.capturedAt = 1795820000; different.endedAt = 1795823600; different.ghosttyLaunchedAt = 1795819990
                            different.windows[0].tabs.removeLast()
                            different.windows[0].tabs.append(.init(title: "gloss", cwd: home + "/code/gloss", provider: .claude,
                                conversation: .init(provider: .claude, id: "gloss-new", cwd: home + "/code/gloss", paused: false)))
                            for w in different.windows.indices { for t in different.windows[w].tabs.indices {
                                different.windows[w].tabs[t].conversation?.paused = false; different.windows[w].tabs[t].detached = nil } }
                            try JSONEncoder().encode(different).write(to: liveStore.previousDirectory.appendingPathComponent("1795820000.json"))
                            // Both rows, then the
                            // autosave on its own.
                            try shown("picked-both", launch: 1795823700)
                            try sections()
                            // Save All's name box, filled with the last set's name, and
                            // with a new one; then two sets side by side.
                            for (name, initial) in [("save-name-replaces", nil), ("save-name-new", "before update")] as [(String, String?)] {
                                let box = SaveNameBox(saver: WorkspaceSaver(store: slot), save: { _ in }, cancel: {}, initialName: initial)
                                    .background(Color(nsColor: .windowBackgroundColor))
                                try render(box, width: 320, appearance: appearance, to: output.appendingPathComponent(name + "-" + label + ".png"))
                            }
                            do {
                                var second = mine
                                second.id = "set-render"; second.name = "before update"; second.named = true
                                second.savedAt = mine.savedAt + 3600; second.snapshot.capturedAt = mine.snapshot.capturedAt + 3600
                                second.snapshot.windows[0].tabs.removeLast()
                                try slot.replace(with: second, now: second.savedAt)
                                defer { try? slot.delete(id: "set-render", now: second.savedAt + 1) }
                                try shown("sets-two", launch: 1795823700)
                                // A set's name clicked to rename it; then a name another set has.
                                RestoreRow.rendersRenameFor = (.set("set-render"), "before update", nil)
                                try shown("set-rename", launch: 1795823700)
                                RestoreRow.rendersRenameFor = (.set("set-render"), "Workspace 1", "Name already used")
                                try shown("set-rename-taken", launch: 1795823700)
                                RestoreRow.rendersRenameFor = nil
                            }
                            // The chevron opened on Pause All's row: its tabs, numbered.
                            RestoreRow.rendersNamesFor = .saved
                            try shown("names-open", launch: 1795823700)
                            // The save's tabs as the open ones are shown: one of them open again
                            // already (its Restore off), the recaps closed and then opened.
                            do {
                                let recaps = RecapStore(fixed: [
                                    "s-ops": Recap(text: "Moving the docs site to the new theme, which now builds cleanly. Next, fix the broken links in the API reference, then choose a quiet time to deploy it.", at: Date().addingTimeInterval(-3 * 3600 - 60)),
                                    "s-intermission": Recap(text: "The pricing page is live on the website. Next, choose how the plans show on phones.", at: Date().addingTimeInterval(-720))])
                                let reopened = blankTab + [GhosttyTab(id: "again", name: "✳ intermission", terminals: [
                                    Terminal(id: "t-again", cwd: home + "/projects/intermission", provider: .claude, sessionID: "s-intermission")])]
                                try shown("saved-tabs", launch: 1795823700, tabs: reopened, recaps: recaps)
                                SavedTabRows.rendersRecapsOpen = true
                                defer { SavedTabRows.rendersRecapsOpen = false }
                                try shown("saved-tabs-recaps", launch: 1795823700, tabs: reopened, recaps: recaps)
                            }
                            RestoreRow.rendersNamesFor = nil
                            // Save All part-way through Workspace 1: its card says "Saving…", as
                            // the toolbar does, never "Saved" at the time it started.
                            do {
                                let open = inventory(liveTabs)
                                let saver = WorkspaceSaver(store: slot)
                                var finishSave: (@MainActor () -> Void)?
                                saver.save(snapshot: mine.snapshot, named: "Workspace 1", now: Date(timeIntervalSince1970: mine.savedAt + 7200),
                                           pauseAll: { done in finishSave = done; return 5 }, operations: { [:] })
                                let controller = RestoreController(workspace: WorkspaceSnapshotStore(directory: dir), launchDate: { 1795823700 })
                                controller.refresh(open)
                                let model = SessionPanelModel()
                                model.update(open, operations: [:], reset: true)
                                model.restores = controller.offers
                                // The open tabs are the set being written: its card is theirs.
                                model.autosave = SessionPanel.autosaveNote(savedAt: Date().timeIntervalSince1970 - 5, error: nil,
                                    current: WorkspaceSnapshot.capture(open, operations: [:], ghosttyLaunchedAt: 1795823700, now: Date().timeIntervalSince1970 - 5),
                                    saved: slot.current, saving: true)
                                let pause = PauseCoordinator(directory: temporary.appendingPathComponent("render-saving" + label + UUID().uuidString))
                                let store = SessionStore(preview: open)
                                let view = SessionPanel(store: store, pause: pause, settings: reloaded, model: model, open: { _ in }, saver: saver)
                                try render(WindowFrame(toolbar: SaveOutcome(saver: saver, pause: pause, store: store), content: view), width: 760,
                                           appearance: appearance, to: output.appendingPathComponent("set-saving-" + label + ".png"))
                                // Done: the set is the tabs open, its chevron opened on them,
                                // each one's Restore off.
                                finishSave?()
                                model.autosave = SessionPanel.autosaveNote(savedAt: Date().timeIntervalSince1970 - 5, error: nil,
                                    current: WorkspaceSnapshot.capture(open, operations: [:], ghosttyLaunchedAt: 1795823700, now: Date().timeIntervalSince1970 - 5),
                                    saved: slot.current)
                                LiveAutosaveRow.rendersNamesOpen = true
                                defer { LiveAutosaveRow.rendersNamesOpen = false }
                                try render(WindowFrame(toolbar: SaveOutcome(saver: saver, pause: pause, store: store), content: view), width: 760,
                                           appearance: appearance, to: output.appendingPathComponent("set-open-tabs-" + label + ".png"))
                            }
                            // The autosave alone takes the main row's look.
                            try slot.delete(now: mine.savedAt + 1)
                            try shown("picked-alone", launch: 1795823700)
                            try slot.replace(with: mine, now: mine.savedAt)
                            try shown("saved-and-autosaved", launch: 1795823700)
                            // One session didn't pause: the orange mark.
                            if let w = mine.snapshot.windows.indices.first(where: { mine.snapshot.windows[$0].tabs.contains { $0.conversation != nil } }),
                               let t = mine.snapshot.windows[w].tabs.firstIndex(where: { $0.conversation != nil }) {
                                mine.snapshot.windows[w].tabs[t].conversation?.paused = false
                                try slot.replace(with: mine, now: mine.savedAt)
                                try shown("saved-partly-paused", launch: 1795823700)
                            }
                        }
                    }

                    // Ghostty opened again: both restores, the saved one first.
                    // Paused half an hour ago, kept working in, then Ghostty
                    // closed a minute ago: the same workspace, so the same
                    // counts, and both rows stand.
                    var savedSnapshot = slot.current!.snapshot
                    savedSnapshot.capturedAt = Date().timeIntervalSince1970 - 1800
                    var autosaved = savedSnapshot
                    autosaved.capturedAt = Date().timeIntervalSince1970 - 90; autosaved.endedAt = Date().timeIntervalSince1970 - 60
                    let savedOffer = RestoreOffer(snapshot: savedSnapshot, record: RestoreRecord(snapshot: savedSnapshot.capturedAt,
                        plan: RestorePlan.make(savedSnapshot, openConversations: [], folderExists: { _ in true }, rejoinCommands: ["hop"]), now: 0), source: .saved, name: "before update")
                    // After Pause All every local session is recorded paused (2
                    // of 2); after a crash none is (0 of 2).
                    func offer(_ base: WorkspaceSnapshot, paused: Bool) -> RestoreOffer {
                        var snap = base
                        for w in snap.windows.indices { for t in snap.windows[w].tabs.indices {
                            snap.windows[w].tabs[t].conversation?.paused = paused
                            if snap.windows[w].tabs[t].rejoin != nil { snap.windows[w].tabs[t].detached = paused ? true : nil }
                        } }
                        return RestoreOffer(snapshot: snap, record: RestoreRecord(snapshot: snap.capturedAt,
                            plan: RestorePlan.make(snap, openConversations: [], folderExists: { _ in true }, rejoinCommands: ["hop"]), now: 0))
                    }
                    let autoOffer = offer(autosaved, paused: true)
                    let reopened = [GhosttyTab(id: "new", name: "~", terminals: [Terminal(id: "t-new", cwd: home)])]
                    var crashed = offer(autosaved, paused: false)
                    crashed.ghosttyClosed = true
                    let closedOffers = [crashed]
                    // Its Resume All was clicked: Ghostty is opening.
                    var openingOffers = closedOffers
                    openingOffers[0].launching = true
                    for (state, offers, confirm) in [("restore-both", [savedOffer, autoOffer], false), ("restore-delete", [savedOffer], true),
                                                     ("restore-ghostty-closed", closedOffers, false), ("restore-opening-ghostty", openingOffers, false)] {
                        let model = SessionPanelModel()
                        let shownInventory = state.hasPrefix("restore-ghostty-closed") || state == "restore-opening-ghostty"
                            ? Inventory(running: false, windows: []) : inventory(reopened)
                        model.update(shownInventory, operations: [:], reset: true)
                        model.restores = offers
                        // Ghostty reopened: the real Autosaved offer stands in for the live row.
                        model.autosave = SessionPanel.autosaveNote(savedAt: Date().timeIntervalSince1970 - 5, error: nil,
                            current: WorkspaceSnapshot.capture(inventory(reopened), operations: [:], ghosttyLaunchedAt: 2, now: Date().timeIntervalSince1970 - 5))
                        let quiet = WorkspaceSaver(store: SavedWorkspaceStore(directory: temporary.appendingPathComponent("render-quiet-" + label)))
                        var view: AnyView = AnyView(SessionPanel(store: SessionStore(preview: shownInventory),
                            pause: PauseCoordinator(directory: temporary.appendingPathComponent("render-" + state + label)),
                            settings: reloaded, model: model, open: { _ in }, saver: quiet))
                        if confirm {
                            view = AnyView(RestoreRow(offer: savedOffer, restore: {}, dismiss: {}, showsDeleteConfirmation: true)
                                .padding(6).frame(width: sessionWindowMinWidth - 40).background(Color(nsColor: .windowBackgroundColor)))
                        }
                        try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent(state + "-" + label + ".png"))
                    }

                    // Restart: two tabs on an older Claude Code; billing waiting for
                    // its reply to finish, api mid-restart; then the same menu at rest.
                    var versionTabs = liveTabs.map { tab -> GhosttyTab in
                        var terminals = tab.terminals
                        if terminals[0].provider == .claude {
                            terminals[0].agentVersion = tab.id == "intermission" ? "2.1.325" : "2.1.327"
                        }
                        return GhosttyTab(id: tab.id, name: tab.name, terminals: terminals, focusedTerminalID: tab.focusedTerminalID)
                    }
                    var versionInventory = inventory(versionTabs)
                    versionInventory.installedClaudeVersion = "2.1.327"
                    for (state, restarting) in [("restart-rest", false), ("restart-running", true)] {
                        let restartPause = PauseCoordinator(directory: temporary.appendingPathComponent("render-" + state + label))
                        restartPause.rejoinCommands = remoteSettings
                        if restarting {
                            restartPause.receive(PauseSnapshot(surfaceID: "s-ops", phase: "preparing", activities: [], summary: "",
                                detail: "Waiting for background work…", name: "✳ ops",
                                identity: PauseIdentity(provider: .claude, sessionID: "s-ops", cwd: home + "/projects/ops"),
                                requestID: "r1", retryStage: "restart-wait", restart: true))
                            restartPause.receive(PauseSnapshot(surfaceID: "s-intermission", phase: "stopping", activities: [], summary: "",
                                detail: "Restarting…", name: "◐ intermission",
                                identity: PauseIdentity(provider: .claude, sessionID: "s-intermission", cwd: home + "/projects/intermission"),
                                requestID: "r2", retryStage: "stop", restart: true))
                        }
                        let model = SessionPanelModel()
                        model.update(versionInventory, operations: restartPause.operations, reset: true)
                        model.autosave = autosavedNote
                        let quiet = WorkspaceSaver(store: SavedWorkspaceStore(directory: temporary.appendingPathComponent("render-quiet-" + state + label)))
                        let view = SessionPanel(store: SessionStore(preview: versionInventory), pause: restartPause, settings: reloaded, model: model,
                                                open: { _ in }, saver: quiet)
                        try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent(state + "-" + label + ".png"))
                    }
                    _ = versionTabs; versionTabs = []

                    // A remote tab among local ones.
                    let remoteTabs = liveTabs
                    do {
                        let remoteInventory = inventory(remoteTabs)
                        let remotePause = PauseCoordinator(directory: temporary.appendingPathComponent("render-remote" + label))
                        // With a restart verb in settings: the row offers Restart.
                        remotePause.rejoinCommands = remoteSettings
                        let model = SessionPanelModel()
                        model.update(remoteInventory, operations: [:], reset: true)
                        model.autosave = autosavedNote
                        let quiet = WorkspaceSaver(store: SavedWorkspaceStore(directory: temporary.appendingPathComponent("render-quiet-remote" + label)))
                        let view = SessionPanel(store: SessionStore(preview: remoteInventory), pause: remotePause, settings: reloaded, model: model,
                                                open: { _ in }, saver: quiet)
                        try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent("remote-" + label + ".png"))
                        // Heading variants: the same state with each heading type, all
                        // with the tighter spacing; render only, the app keeps
                        // `shipped`.
                        if label == "light" {
                            let tight = SessionPanel.HeadingStyle(sectionGap: 10, titleBottom: 4, tabsMinHeight: 32, tabsTop: 0, tabsBottom: 6)
                            func variant(_ size: CGFloat, _ weight: Font.Weight, secondary: Bool = false, smallCaps: Bool = false) -> SessionPanel.HeadingStyle {
                                var style = tight; style.size = size; style.weight = weight
                                style.secondary = secondary; style.smallCaps = smallCaps; return style
                            }
                            let variants: [(String, SessionPanel.HeadingStyle)] = [
                                ("now", .shipped), ("a", variant(14, .semibold)), ("b", variant(14, .medium)),
                                ("c", variant(15, .semibold)), ("d", variant(13, .semibold, secondary: true)),
                                ("e", variant(15, .medium)), ("f", variant(12, .semibold, secondary: true, smallCaps: true))]
                            defer { SessionPanel.heading = .shipped }
                            for (name, style) in variants {
                                SessionPanel.heading = style
                                let view = SessionPanel(store: SessionStore(preview: remoteInventory), pause: remotePause, settings: reloaded, model: model,
                                                        open: { _ in }, saver: quiet)
                                try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent("headings-" + name + ".png"))
                            }
                        }
                        // The status dots, every kind at once: one waiting for the user,
                        // two working, one ready, one disconnected by Pause All, a plain
                        // tab.
                        do {
                            let states: [String: AgentActivity] = ["t-devbox-mobile": .waiting, "t-devbox-billing": .busy,
                                                                    "t-ops": .idle, "t-intermission": .busy]
                            let dotTabs = remoteTabs.map { tab in
                                GhosttyTab(id: tab.id, name: tab.name, terminals: tab.terminals.map { terminal in
                                    var terminal = terminal
                                    terminal.agentActivity = states[terminal.id]
                                    if terminal.id == "t-devbox-api" { terminal.detached = true }
                                    return terminal
                                })
                            } + [GhosttyTab(id: "code", name: "~/code", terminals: [Terminal(id: "t-code", cwd: home + "/code")])]
                            let dotInventory = inventory(dotTabs)
                            let dotModel = SessionPanelModel()
                            dotModel.update(dotInventory, operations: [:], reset: true)
                            dotModel.autosave = autosavedNote
                            let view = SessionPanel(store: SessionStore(preview: dotInventory), pause: remotePause, settings: reloaded, model: dotModel,
                                                    open: { _ in }, saver: quiet)
                            try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent("dots-" + label + ".png"))
                        }
                        // The two marks as they show: every agent state, a tab mid-pause
                        // (orb, spinner after the name, its note), one needing
                        // attention, Codex, a plain tab; light and dark, and frames for
                        // a short film of the orbs moving.
                        do {
                            let states: [String: AgentActivity] = ["t-devbox-mobile": .waiting, "t-devbox-billing": .busy,
                                                                    "t-ops": .idle, "t-intermission": .busy, "t-docs": .waiting]
                            let orbTabs = (remoteTabs + [GhosttyTab(id: "docs", name: "✳ docs", terminals: [Terminal(id: "t-docs", cwd: home + "/projects/docs",
                                    provider: .claude, sessionID: "s-docs")]),
                                GhosttyTab(id: "code", name: "~/code", terminals: [Terminal(id: "t-code", cwd: home + "/code")])]).map { tab in
                                GhosttyTab(id: tab.id, name: tab.name, terminals: tab.terminals.map { terminal in
                                    var terminal = terminal
                                    terminal.agentActivity = states[terminal.id]
                                    return terminal
                                })
                            }
                            let orbInventory = inventory(orbTabs)
                            let orbPause = PauseCoordinator(directory: temporary.appendingPathComponent("render-orbs-" + label))
                            orbPause.rejoinCommands = remoteSettings
                            orbPause.receive(PauseSnapshot(surfaceID: "s-intermission", phase: "preparing", activities: [], summary: "",
                                detail: "Claude is wrapping up…", name: "◐ intermission",
                                identity: PauseIdentity(provider: .claude, sessionID: "s-intermission", cwd: home + "/projects/intermission"),
                                requestID: "r-orbs"))
                            orbPause.receive(PauseSnapshot(surfaceID: "s-docs", phase: "attention", activities: [], summary: "",
                                detail: "Claude asked a question before pausing. Answer it in the tab, then pause again.", name: "✳ docs",
                                identity: PauseIdentity(provider: .claude, sessionID: "s-docs", cwd: home + "/projects/docs")))
                            let orbModel = SessionPanelModel()
                            orbModel.update(orbInventory, operations: orbPause.operations, reset: true)
                            orbModel.autosave = autosavedNote
                            func orbView() -> some View {
                                SessionPanel(store: SessionStore(preview: orbInventory), pause: orbPause, settings: reloaded, model: orbModel,
                                             open: { _ in }, saver: quiet)
                            }
                            defer { AgentSpinner.renderSeconds = nil }
                            AgentSpinner.renderSeconds = 1.3
                            try render(orbView(), width: 760, appearance: appearance, to: output.appendingPathComponent("marks-" + label + ".png"))
                            if ProcessInfo.processInfo.environment["INTERMISSION_ORB_FRAMES"] != nil {
                                let frames = output.appendingPathComponent("orb-frames-" + label)
                                try? FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
                                for frame in 0..<120 {
                                    AgentSpinner.renderSeconds = Double(frame) / 30
                                    try render(orbView(), width: 760, appearance: appearance,
                                               to: frames.appendingPathComponent(String(format: "%04d.png", frame)))
                                }
                            }
                        }
                        // Heading icon variants: the normal state plus one paused session
                        // with no tab, so all three headings show; render only.
                        if label == "light" {
                            let (_, docsSaves) = savedWorkspaceFixture(local: [("docs", home + "/projects/docs")], plainTab: false)
                            let iconPause = PauseCoordinator(directory: temporary.appendingPathComponent("render-heading-icons"))
                            iconPause.rejoinCommands = remoteSettings
                            for operation in docsSaves.values { iconPause.receive(operation) }
                            let iconModel = SessionPanelModel()
                            iconModel.update(remoteInventory, operations: iconPause.operations, reset: true)
                            iconModel.autosave = autosavedNote
                            func icons(_ tabs: String, _ saved: String, _ paused: String, look: SessionPanel.HeadingStyle.IconLook = .grey) -> SessionPanel.HeadingStyle {
                                var style = SessionPanel.HeadingStyle.shipped
                                style.icons = ["Open Tabs": tabs, "Saved Tabs": saved]
                                style.iconLook = look
                                style.tileColors = ["Open Tabs": .systemBlue, "Saved Tabs": .systemIndigo]
                                return style
                            }
                            let iconVariants: [(String, SessionPanel.HeadingStyle)] = [
                                ("0", .shipped),
                                ("orig", icons("macwindow", "square.stack", "pause.circle")),
                                ("1", icons("macwindow.on.rectangle", "clock.arrow.circlepath", "pause.circle")),
                                ("2", icons("rectangle.stack", "tray.full", "pause.circle")),
                                ("3", icons("square.on.square", "archivebox", "pause.rectangle")),
                                ("4", icons("terminal", "clock", "pause.circle")),
                                ("5", icons("macwindow.on.rectangle", "clock.arrow.circlepath", "pause.circle", look: .accent)),
                                ("6", icons("macwindow.on.rectangle", "clock.arrow.circlepath", "pause.fill", look: .tile))]
                            defer { SessionPanel.heading = .shipped }
                            for (name, style) in iconVariants {
                                SessionPanel.heading = style
                                let view = SessionPanel(store: SessionStore(preview: remoteInventory), pause: iconPause, settings: reloaded, model: iconModel,
                                                        open: { _ in }, saver: quiet)
                                try render(view, width: 760, appearance: appearance, to: output.appendingPathComponent("heading-icons-" + name + ".png"))
                            }
                        }
                    }
                }
                for phase in ["paused", "resuming", "running"] {
                    let (fixtureInventory, fixtureOperations) = retainedDocsFixture(phase)
                    let fixturePause = PauseCoordinator(directory: temporary.appendingPathComponent("render-retained-" + phase))
                    for operation in fixtureOperations.values { fixturePause.receive(operation) }
                    let fixtureModel = SessionPanelModel()
                    fixtureModel.update(fixtureInventory, operations: fixturePause.operations, reset: true)
                    let fixtureView = SessionPanel(store: SessionStore(), pause: fixturePause, settings: reloaded, model: fixtureModel,
                        open: { _ in })
                    try render(fixtureView, width: 760, appearance: appearance, to: output.appendingPathComponent("retained-docs-" + phase + "-" + label + ".png"))
                }
                // Check long status labels and progress without a live session.
                let statusPause = PauseCoordinator(directory: temporary.appendingPathComponent("render-statuses"))
                let statusTabs = ["preparing", "resuming", "attention"].enumerated().map { index, phase -> GhosttyTab in
                    let id = "status-\(index)"
                    statusPause.receive(PauseSnapshot(surfaceID: id, phase: phase, activities: [], summary: "",
                        detail: phase == "attention" ? "The conversation needs your attention." : "Checking the conversation…",
                        name: "Project \(index + 1)", identity: PauseIdentity(provider: .claude, sessionID: id, cwd: "/work/project")))
                    return GhosttyTab(id: id, name: "Project \(index + 1)", terminals: [Terminal(id: id, cwd: "/work/project", provider: .claude, sessionID: id)])
                }
                let statusModel = SessionPanelModel()
                statusModel.update(inventory(statusTabs), operations: statusPause.operations, reset: true)
                let statusView = SessionPanel(store: SessionStore(preview: inventory(statusTabs)), pause: statusPause, settings: reloaded, model: statusModel,
                    open: { _ in })
                try render(statusView, width: 760, appearance: appearance, to: output.appendingPathComponent("panel-statuses-" + label + ".png"))

                // The shared realistic set, as every other render uses it, with the hop
                // restart verb set.
                let home = NSHomeDirectory()
                let actualTabs = realisticTabs(home)
                let actualPause = PauseCoordinator(directory: temporary.appendingPathComponent("render-actual"))
                actualPause.rejoinCommands = { ["hop"] }
                let actualModel = SessionPanelModel()
                actualModel.update(inventory(actualTabs), operations: actualPause.operations, reset: true)
                precondition(actualModel.openSessions.map { SessionPanelRow.displayName($0, operation: nil) } == ["mobile", "billing", "api", "ops", "intermission"])
                let actualView = SessionPanel(store: SessionStore(preview: inventory(actualTabs)), pause: actualPause, settings: reloaded, model: actualModel,
                    open: { _ in })
                try render(actualView, width: 760, appearance: appearance, to: output.appendingPathComponent("panel-actual-" + label + ".png"))

                // The same, with ops mid-pause.
                let designPause = PauseCoordinator(directory: temporary.appendingPathComponent("render-designs"))
                designPause.rejoinCommands = { ["hop"] }
                designPause.receive(PauseSnapshot(surfaceID: "s-ops", phase: "preparing", activities: [], summary: "",
                    detail: "Saving context…", name: "✳ ops", identity: PauseIdentity(provider: .claude, sessionID: "s-ops", cwd: home + "/projects/ops")))
                let designModel = SessionPanelModel()
                designModel.update(inventory(actualTabs), operations: designPause.operations, reset: true)
                let designView = SessionPanel(store: SessionStore(preview: inventory(actualTabs)), pause: designPause, settings: reloaded, model: designModel,
                    open: { _ in })
                try render(designView, width: 760, appearance: appearance, to: output.appendingPathComponent("design-" + label + ".png"))

            }
            print("PASS: native view snapshots rendered without ordering any window onscreen")
        }

        // This integration check opens real windows. Ordinary test runs open none;
        // run --window-tests only when the screen can be given over to it.
        if CommandLine.arguments.contains("--window-tests") {
            NSApp.setActivationPolicy(.accessory)
            let settingsWindow = SettingsWindow()
            settingsWindow.show(store: reloaded)
            let firstWindow = settingsWindow.window!
            precondition(NSApp.activationPolicy() == .regular)
            precondition(firstWindow.isVisible && !firstWindow.hidesOnDeactivate)
            precondition(firstWindow.styleMask.contains(.miniaturizable))
            settingsWindow.show(store: reloaded)
            precondition(settingsWindow.window === firstWindow, "Settings opened a duplicate window")
            let otherWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
            otherWindow.isReleasedWhenClosed = false
            AppWindows.shared.show(otherWindow)
            firstWindow.performClose(nil)
            try await Task.sleep(nanoseconds: 30_000_000)
            precondition(NSApp.activationPolicy() == .regular, "Closing Settings stranded another app window")
            otherWindow.performClose(nil)
            try await Task.sleep(nanoseconds: 30_000_000)
            precondition(!firstWindow.isVisible && NSApp.activationPolicy() == .accessory)
            settingsWindow.show(store: reloaded)
            precondition(settingsWindow.window === firstWindow && firstWindow.isVisible)
            precondition(NSApp.activationPolicy() == .regular)
            firstWindow.performClose(nil)
            try await Task.sleep(nanoseconds: 30_000_000)
            precondition(NSApp.activationPolicy() == .accessory)
            // Closing and reopening in one turn must not drop the replacement from
            // the app switcher when the deferred close callback runs.
            settingsWindow.show(store: reloaded)
            firstWindow.performClose(nil)
            settingsWindow.show(store: reloaded)
            try await Task.sleep(nanoseconds: 30_000_000)
            precondition(firstWindow.isVisible && NSApp.activationPolicy() == .regular)
            firstWindow.performClose(nil)
            try await Task.sleep(nanoseconds: 30_000_000)
            print("PASS: shared window/Dock lifecycle, single Settings window, close without quit and reopen races")
        }

        let processes = AgentProcess.parse("""
          11 ttys004 Mon Nov 16 01:44:03 2026 claude
          12 ttys003 Mon Nov 16 01:44:03 2026 /opt/homebrew/bin/codex
          13 ttys002 Mon Nov 16 01:44:03 2026 -/bin/zsh
          14 ?? Mon Nov 16 01:44:03 2026 codex
          bad row
          15 ttys001 Mon Nov 16 01:44:03 2026 /tmp/claude-helper
        """)
        precondition(processes[11]?.provider(matchingTTY: "/dev/ttys004") == .claude)
        precondition(processes[12]?.provider(matchingTTY: "/dev/ttys003") == .codex)
        precondition(processes[11]?.provider(matchingTTY: "/dev/ttys003") == nil)
        precondition(processes[11]?.provider(matchingTTY: nil) == nil)
        precondition(processes[13]?.provider(matchingTTY: "/dev/ttys002") == nil)
        precondition(processes[14]?.provider(matchingTTY: "/dev/??") == nil)
        precondition(processes[15]?.provider(matchingTTY: "/dev/ttys001") == nil)
        let claude = Terminal(id: "a", cwd: "/same", provider: .claude)
        let codex = Terminal(id: "b", cwd: "/same", provider: .codex)
        let shell = Terminal(id: "c", cwd: "/same")
        precondition(GhosttyTab(id: "t", name: "codex", terminals: [shell]).provider == nil)
        precondition(GhosttyTab(id: "t", name: "", terminals: [claude, codex], focusedTerminalID: "b").provider == .codex)
        precondition(GhosttyTab(id: "t", name: "", terminals: [claude, shell], focusedTerminalID: "c").provider == nil)
        precondition(GhosttyTab(id: "t", name: "", terminals: [claude, codex]).provider == nil)
        for terminalFields in ["{\"a\", \"/same\"}", "{\"a\", \"/same\", 11, \"/dev/ttys004\"}"] {
            let script = NSAppleScript(source: "return {{\"w\", {{\"t\", \"tab\", {" + terminalFields + "}, \"a\"}}}}")!
            var error: NSDictionary?
            let descriptor = script.executeAndReturnError(&error)
            precondition(error == nil)
            let inventory = try GhosttyReader.parse(descriptor)
            precondition(inventory.windows[0].tabs[0].focusedTerminalID == "a")
            precondition(inventory.windows[0].tabs[0].terminals[0].cwd == "/same")
        }
        print("PASS: provider detection, tty mismatch, unknown processes, focused splits and legacy metadata")

        let normal = GhosttyWorker(executableURL: URL(fileURLWithPath: "/usr/bin/printf"))
        let output = try await run(normal, ["hello"]).get()
        precondition(String(decoding: output, as: UTF8.self) == "hello")

        // More than a pipe buffer: collecting output must not deadlock the helper.
        let large = GhosttyWorker(executableURL: URL(fileURLWithPath: "/usr/bin/head"))
        let data = try await run(large, ["-c", "262144", "/dev/zero"]).get()
        precondition(data.count == 262144)

        let noisy = GhosttyWorker(executableURL: URL(fileURLWithPath: "/bin/sh"))
        let payload = try await run(noisy, ["-c", "printf payload; /usr/bin/head -c 262144 /dev/zero >&2"]).get()
        precondition(String(decoding: payload, as: UTF8.self) == "payload")
        let noisyFailure = await run(noisy, ["-c", "printf invalid-data; printf useful-error >&2; exit 1"])
        guard case .failure(let diagnostic) = noisyFailure else { fatalError("Expected failure") }
        precondition(diagnostic.localizedDescription == "useful-error")

        let failure = GhosttyWorker(executableURL: URL(fileURLWithPath: "/usr/bin/false"))
        guard case .failure = await run(failure, []) else { fatalError("Nonzero exit was accepted") }

        let stalled = GhosttyWorker(executableURL: URL(fileURLWithPath: "/bin/sleep"), timeout: 0.15)
        let start = Date()
        guard case .failure(let error) = await run(stalled, ["30"]),
              case InventoryError.timeout = error else { fatalError("Missing deadline error") }
        precondition(Date().timeIntervalSince(start) < 2)

        // A cancelled operation cannot publish into the next request.
        var cancelledCallback = false
        stalled.run(arguments: ["30"]) { _ in cancelledCallback = true }
        stalled.cancel()
        _ = try await run(stalled, ["0"]).get()
        try await Task.sleep(nanoseconds: 300_000_000)
        precondition(!cancelledCallback)
        print("PASS: success, large output, independent stderr, failure diagnostics, deadline, cancellation and reuse")

        // One reader answers every read: one process, not one per read.
        func fakeReader(_ script: String, timeout: TimeInterval = 12) -> GhosttyReaderClient {
            GhosttyReaderClient(executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], timeout: timeout)
        }
        let steady = fakeReader(#"while read cmd id; do printf '%s +"%s"\n' "$id" "$$"; done"#)
        let first = String(decoding: try await readOnce(steady).get(), as: UTF8.self)
        let second = String(decoding: try await readOnce(steady).get(), as: UTF8.self)
        precondition(first == second && first == "\"\(steady.processIdentifier!)\"", "Each read started a new reader: \(first) \(second)")

        // What the reader couldn't do comes back as the message the menu shows.
        let refusing = fakeReader(#"while read cmd id; do printf '%s -Ghostty said no\n' "$id"; done"#)
        guard case .failure(let refusal) = await readOnce(refusing), refusal.localizedDescription == "Ghostty said no" else {
            fatalError("Reader's error message lost")
        }

        // A reader that stops answering is replaced; the next read works.
        let marks = FileManager.default.temporaryDirectory.appendingPathComponent("reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: marks, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: marks) }
        let stalls = fakeReader(#"""
            while read cmd id; do
              if [ ! -e "\#(marks.path)/stalled" ]; then touch "\#(marks.path)/stalled"; sleep 30; fi
              printf '%s +"ok"\n' "$id"
            done
            """#, timeout: 0.3)
        let stalledStart = Date()
        guard case .failure(let stall) = await readOnce(stalls), case InventoryError.timeout = stall else { fatalError("Stalled reader kept") }
        precondition(Date().timeIntervalSince(stalledStart) < 2)
        let stalledPID = stalls.processIdentifier
        precondition(stalledPID == nil, "A stalled reader is let go")
        let recovered = String(decoding: try await readOnce(stalls).get(), as: UTF8.self)
        precondition(recovered == "\"ok\"")

        // A reader that exits mid-read fails that read with what it said, and is replaced.
        let crashes = fakeReader(#"""
            while read cmd id; do
              if [ ! -e "\#(marks.path)/crashed" ]; then touch "\#(marks.path)/crashed"; echo "reader broke" >&2; exit 3; fi
              printf '%s +"back"\n' "$id"
            done
            """#)
        guard case .failure(let crash) = await readOnce(crashes), crash.localizedDescription == "reader broke" else { fatalError("Crash not reported") }
        let restarted = String(decoding: try await readOnce(crashes).get(), as: UTF8.self)
        precondition(restarted == "\"back\"")

        // A cancelled read never answers, even when its reply arrives later; the next read
        // gets its own answer, not the cancelled one's.
        let slowReader = fakeReader(#"while read cmd id; do sleep 0.2; printf '%s +"%s"\n' "$id" "$id"; done"#)
        var cancelledRead = false
        slowReader.read { _ in cancelledRead = true }
        slowReader.cancel()
        let own = String(decoding: try await readOnce(slowReader).get(), as: UTF8.self)
        try await Task.sleep(nanoseconds: 300_000_000)
        precondition(!cancelledRead && own == "\"2\"", "Got \(own)")
        print("PASS: one reader for every read, its messages, stalled and crashed readers replaced, cancelled reads dropped")
    }
}
