import AppKit
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let store = SessionStore()
    private let settings = SettingsStore()
    private let settingsWindow = SettingsWindow()
    private let pause = PauseCoordinator()
    private let workspace = WorkspaceSnapshotStore()
    private lazy var restore = RestoreController(workspace: workspace, reservations: pause)
    private lazy var panel = SessionPanelController(store: store, pause: pause, settings: settings)
    private var statusItem: NSStatusItem!
    private var observation: AnyCancellable?
    private var quitRequests: NSObjectProtocol?
    private let hotKey = GlobalHotKey()
    private var shortcutChanges: AnyCancellable?
    private var recordingShortcut: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installApplicationMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = "Intermission"
        statusItem.button?.image = IntermissionMark.statusImage()
        statusItem.button?.toolTip = "Intermission"
        statusItem.button?.setAccessibilityLabel("Intermission")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        // The icon shows pressed while the window is open.
        panel.onOpenChanged = { [weak self] open in
            DispatchQueue.main.async { self?.statusItem.button?.highlight(open) }
        }
        // The shortcut opens and closes the window from any app; changed in Settings, it
        // takes effect at once, and is let go while Settings records new keys.
        hotKey.action = { [weak self] in self?.togglePanel() }
        shortcutChanges = settings.$value.map(\.effectiveMenuShortcut).removeDuplicates().sink { [weak self] shortcut in
            guard let self else { return }
            HotKeyState.shared.refused = !self.hotKey.register(shortcut)
        }
        recordingShortcut = NotificationCenter.default.addObserver(forName: .intermissionRecordingShortcut, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                if note.object as? Bool == true { self.hotKey.unregister() }
                else { HotKeyState.shared.refused = !self.hotKey.register(self.settings.value.effectiveMenuShortcut) }
            }
        }
        quitRequests = QuitRequest.listen(work: { [weak self] in self?.workUnderWay }, quit: { NSApplication.shared.terminate(nil) })
        panel.restore = restore
        panel.saver.autosaveFailing = { [weak self] in self?.workspace.savingFailed ?? false }
        panel.autosaveNote = { [weak self] in
            guard let self else { return nil }
            return SessionPanel.autosaveNote(savedAt: self.workspace.lastSavedAt, error: self.workspace.lastSaveError,
                                             current: self.workspace.current,
                                             saving: self.panel.saver.saving)
        }
        restore.onChange = { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.panel.model.restores = self.restore.offers
            self.panel.model.restoreNotes = self.restore.notes
        }
        observation = store.$inventory.combineLatest(pause.$operations).sink { [weak self] inventory, operations in
            // Only the window on screen follows updates. The background refresh keeps the
            // store current while it's hidden; coming back on screen applies the latest list.
            guard let self else { return }
            // Every real read updates Intermission's save of the workspace.
            // No read yet (nil) says nothing about Ghostty, so it's skipped.
            // A failed save is kept on the store (savingFailed) and retried.
            if let inventory {
                let snapshot = WorkspaceSnapshot.capture(inventory, operations: operations,
                    ghosttyLaunchedAt: WorkspaceSnapshotStore.ghosttyLaunch(), now: Date().timeIntervalSince1970)
                // A run is filed as ended only when it really has: Ghostty up with no
                // windows, or the very Ghostty process that ran it gone. One read saying
                // "not running" while it runs is not an end.
                if let snapshot { try? self.workspace.observe(snapshot); self.panel.saver.record(snapshot) }
                else if let reason = WorkspaceSnapshotStore.ends(inventory, recentLaunch: self.workspace.recentLaunch) {
                    try? self.workspace.observe(nil, endedBecause: reason)
                }
            }
            self.panel.saver.refresh(ghosttyRunning: inventory?.running ?? true, launch: WorkspaceSnapshot.ghosttyLaunchDate(),
                                     windows: inventory.map(\.windows.count))
            // A Resume All clicked while Ghostty was closed goes ahead once it's running.
            self.restore.ghosttyRead(inventory)
            guard self.panel.isVisible else { return }
            self.panel.model.update(inventory, operations: operations)
            self.panel.recaps.refresh(inventory, saved: self.restore.savedSessionIDs)
            // The restores first: they decide which set the open tabs' card stands for.
            self.restore.refresh(inventory)
            self.panel.model.autosave = self.panel.autosaveNote()
        }
        // Joined tabs Pause All disconnected show as paused.
        store.decorateDetached = { [weak self] in self?.pause.decorateDetached($0) ?? $0 }
        // A finished disconnect is written into the autosave at once, join kept, before
        // Pause All says it's safe to quit.
        pause.afterDetach = { [weak self] in
            guard let self, let inventory = self.store.inventory else { return }
            // Only a workspace is written here; ending a run is the reads' to decide.
            guard let snapshot = WorkspaceSnapshot.capture(self.pause.decorateDetached(inventory), operations: self.pause.operations,
                ghosttyLaunchedAt: WorkspaceSnapshotStore.ghosttyLaunch(), now: Date().timeIntervalSince1970) else { return }
            try? self.workspace.observe(snapshot)
        }
        store.startBackgroundIfTrusted()
        if CommandLine.arguments.contains("--settings") {
            DispatchQueue.main.async { self.settingsWindow.show(store: self.settings) }
        }
        if CommandLine.arguments.contains("--show") {
            DispatchQueue.main.async { self.panel.show() }
        }
    }

    // Clicking the Dock icon with nothing showing brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { panel.show() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func installApplicationMenu() {
        let main = NSMenu()
        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu(title: "Intermission")
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        applicationMenu.addItem(settingsItem)
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "Hide Intermission", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = applicationMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        applicationMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        applicationMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Intermission", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        applicationMenu.addItem(quitItem)
        applicationItem.submenu = applicationMenu
        main.addItem(applicationItem)

        // Text editing in the wrap-up instruction uses the standard responder
        // chain, including clipboard shortcuts and the field's undo manager.
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        // Every toolbar-level command is in the menu bar too: the Open Tabs heading's two.
        let tabsItem = NSMenuItem()
        let tabs = NSMenu(title: "Tabs")
        let restartAll = tabs.addItem(withTitle: "Restart All", action: #selector(restartAll), keyEquivalent: "")
        restartAll.target = self
        let saveAll = tabs.addItem(withTitle: "Save All", action: #selector(saveAll), keyEquivalent: "s")
        saveAll.target = self
        tabsItem.submenu = tabs
        main.addItem(tabsItem)

        let windowItem = NSMenuItem()
        let windows = NSMenu(title: "Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windows
        main.addItem(windowItem)
        NSApp.mainMenu = main
        NSApp.windowsMenu = windows
    }


    // What quitting now would cut short.
    private var workUnderWay: String? {
        if restore.running || restore.resumeAfterLaunch != nil { return "Restore All is under way" }
        return pause.hasWork || panel.saver.saving ? "A save, restart or restore is under way" : nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let work = workUnderWay {
            let alert = NSAlert()
            alert.messageText = work
            alert.informativeText = "Let it finish, then quit. It carries on with the window closed."
            alert.runModal()
            return .terminateCancel
        }
        return .terminateNow
    }

    @objc private func togglePanel() { panel.toggle() }
    @objc private func restartAll() { panel.restartAll() }
    @objc private func saveAll() { panel.saveAll() }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(restartAll): return panel.canRestartAll
        case #selector(saveAll): return panel.canSaveAll
        default: return true
        }
    }
    @objc private func showSettings() { settingsWindow.show(store: settings) }
    @objc private func quit() { NSApplication.shared.terminate(nil) }
}

@main
enum Intermission {
    @MainActor
    static func main() {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--quit-if-idle" {
            switch QuitRequest.send(to: CommandLine.arguments[2]) {
            case .quitting: exit(0)
            case .busy(let work): print(work); exit(1)
            case .none: exit(2)
            }
        } else if CommandLine.arguments.contains("--runtime-check") {
            guard let runtime = PythonRuntime.find() else { fputs("No working Python 3.9+ found\n", stderr); exit(1) }
            print(runtime.path)
        } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--export-icons" {
            do {
                try IntermissionMark.writeIconset(at: URL(fileURLWithPath: CommandLine.arguments[2]))
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        } else if (4...5).contains(CommandLine.arguments.count), CommandLine.arguments[1] == "--select" {
            do {
                try GhosttyReader.select(windowID: CommandLine.arguments[2], tabID: CommandLine.arguments[3], terminalID: CommandLine.arguments.count == 5 ? CommandLine.arguments[4] : nil)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        } else if CommandLine.arguments.contains("--reader") {
            GhosttyReader.serve()
        } else if CommandLine.arguments.contains("--probe") {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(GhosttyReader.read())
                print(String(decoding: data, as: UTF8.self))
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        } else {
            // A write to a reader that has just exited must fail, not end the app.
            signal(SIGPIPE, SIG_IGN)
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let delegate = AppDelegate()
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}
