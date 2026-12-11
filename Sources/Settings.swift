import AppKit
import SwiftUI

struct PreparationSettings: Codable, Equatable {
    var enabled = false
    var instruction = ""
    var timeoutMinutes = 30
}

extension PreparationSettings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        instruction = try values.decodeIfPresent(String.self, forKey: .instruction) ?? ""
        timeoutMinutes = try values.decodeIfPresent(Int.self, forKey: .timeoutMinutes) ?? 30
    }
}

struct AppSettings: Codable, Equatable {
    var version = 1
    var providers: [String: PreparationSettings] = [:]
    // No longer used; read and written back so an older settings file keeps its value.
    var enabledSessions: [String] = []
    // Commands that join a session on another machine, beyond ssh, mosh, et and tmux
    // attach; Resume All types them again. None by default; `hop` in the examples is
    // such a command.
    var rejoinCommands: [String]? = nil
    // A rejoin command that can also restart what it joins names its verb here, e.g.
    // {"hop": "restart"}: the row's Restart runs the same command with the verb after
    // the program. None by default. Read and kept, never used: a remote Restart
    // reconnects the tab now, so an older settings file still loads.
    var restartVerbs: [String: String]? = nil
    // The keys that open the menu from any app. None saved means ⇧⌘I; a saved shortcut
    // with no key means turned off.
    var menuShortcut: MenuShortcut? = nil

    var effectiveMenuShortcut: MenuShortcut? {
        guard let menuShortcut else { return .standard }
        return menuShortcut.isOff ? nil : menuShortcut
    }

    // Read straight from the file, for the helper that reads Ghostty.
    static func rejoinCommands(at url: URL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/Intermission/settings.json")) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else { return [] }
        return (settings.rejoinCommands ?? []).filter { !$0.isEmpty && !$0.contains("/") && !$0.contains(" ") }
    }

    // Only for a command that is also a rejoin command, and a verb that is one
    // plain word.
}

// A file written by hand may leave anything out.
extension AppSettings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
        providers = try values.decodeIfPresent([String: PreparationSettings].self, forKey: .providers) ?? [:]
        enabledSessions = try values.decodeIfPresent([String].self, forKey: .enabledSessions) ?? []
        rejoinCommands = try values.decodeIfPresent([String].self, forKey: .rejoinCommands)
        restartVerbs = try values.decodeIfPresent([String: String].self, forKey: .restartVerbs)
        // A shortcut that can't be read falls back to ⇧⌘I rather than losing the settings.
        menuShortcut = try? values.decodeIfPresent(MenuShortcut.self, forKey: .menuShortcut)
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    static let directory = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/Intermission", isDirectory: true)
    static let url = directory.appendingPathComponent("settings.json")
    @Published private(set) var value = AppSettings()
    @Published private(set) var error: String?
    private let url: URL

    init(url suppliedURL: URL? = nil) {
        let url = suppliedURL ?? Self.url
        self.url = url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let loaded = try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: url))
            guard loaded.version == 1 else { throw CocoaError(.coderReadCorrupt) }
            value = loaded
        } catch { self.error = "Settings couldn’t be read. Your saved file has been left intact." }
    }

    func preparation(_ provider: AgentProvider) -> PreparationSettings {
        value.providers[provider.rawValue] ?? PreparationSettings()
    }

    func update(_ provider: AgentProvider, _ preparation: PreparationSettings) {
        save(provider) { $0 = preparation }
    }

    // One field of one agent's settings, merged into that agent's settings as the file
    // has them now, so an edit made elsewhere to another field is kept.
    func update<T>(_ provider: AgentProvider, _ field: WritableKeyPath<PreparationSettings, T>, _ value: T) {
        save(provider) { $0[keyPath: field] = value }
    }

    // nil turns it off.
    func setMenuShortcut(_ shortcut: MenuShortcut?) {
        saveApp { $0.menuShortcut = shortcut ?? .off }
    }

    private func save(_ provider: AgentProvider, _ change: (inout PreparationSettings) -> Void) {
        saveApp { next in
            var edited = next.providers[provider.rawValue] ?? PreparationSettings()
            change(&edited)
            next.providers[provider.rawValue] = edited
        }
    }

    private func saveApp(_ change: (inout AppSettings) -> Void) {
        guard error == nil else { return }
        do {
            // The settings file can change outside this window. Merge the edit into the
            // latest valid file, never a stale copy.
            var next = value
            if FileManager.default.fileExists(atPath: url.path) {
                next = try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: url))
                guard next.version == 1 else { throw CocoaError(.coderReadCorrupt) }
            }
            change(&next)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(next).write(to: url, options: .atomic)
            value = next
        } catch { self.error = "Changes couldn’t be saved. Your previous settings are still in use." }
    }
}

@MainActor
final class SettingsWindow {
    private(set) var window: NSWindow?
    func show(store: SettingsStore) {
        if window == nil {
            // A sidebar of sections and a page per section.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 580),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Intermission Settings"
            window.identifier = NSUserInterfaceItemIdentifier("intermission-settings")
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.contentMinSize = NSSize(width: 640, height: 460)
            let hosting = NSHostingView(rootView: SettingsRedesignView(store: store))
            // The sidebar's own button and the title live in the toolbar.
            if #available(macOS 14.0, *) { hosting.sceneBridgingOptions = [.toolbars, .title] }
            window.toolbar = NSToolbar(identifier: "intermission-settings")
            window.toolbarStyle = .unified
            window.contentView = hosting
            window.center()
            self.window = window
        }
        if let window { AppWindows.shared.show(window) }
        if CommandLine.arguments.contains("--settings") {
            fputs("Settings window visible: \(window?.isVisible == true); frame: \(String(describing: window?.frame))\n", stderr)
            // Native view rendering for local visual QA, without capturing the
            // desktop or any other application's content.
            if let path = ProcessInfo.processInfo.environment["INTERMISSION_SETTINGS_SNAPSHOT"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let view = self?.window?.contentView else { return }
                    view.layoutSubtreeIfNeeded()
                    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    if let data = bitmap.representation(using: .png, properties: [:]) {
                        try? data.write(to: URL(fileURLWithPath: path))
                    }
                }
            }
        }
    }

}
