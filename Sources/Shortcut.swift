import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

// The keys that open the window from any app: a key and its modifiers as Carbon names
// them, and the key as it was shown when recorded.
struct MenuShortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var key: String

    static let standard = MenuShortcut(keyCode: UInt32(kVK_ANSI_I), modifiers: UInt32(shiftKey | cmdKey), key: "I")
    static let off = MenuShortcut(keyCode: 0, modifiers: 0, key: "")
    var isOff: Bool { key.isEmpty }

    // In the Mac's order: ⌃⌥⇧⌘, then the key.
    var symbols: [String] {
        var shown: [String] = []
        if modifiers & UInt32(controlKey) != 0 { shown.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { shown.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { shown.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { shown.append("⌘") }
        return shown + [key]
    }
    var spoken: String { symbols.joined() }

    // A key pressed while recording, if it can be a shortcut: it needs ⌘, ⌃ or ⌥, so
    // ordinary typing never opens the window.
    static func from(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> MenuShortcut? {
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        guard modifiers != 0 else { return nil }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        guard let key = name(keyCode: keyCode, characters: characters) else { return nil }
        return MenuShortcut(keyCode: UInt32(keyCode), modifiers: modifiers, key: key)
    }

    private static let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                                       kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]

    static func name(keyCode: UInt16, characters: String?) -> String? {
        if let index = functionKeys.firstIndex(of: Int(keyCode)) { return "F\(index + 1)" }
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Escape, kVK_Delete, kVK_ForwardDelete, kVK_Shift, kVK_RightShift, kVK_Command, kVK_RightCommand,
             kVK_Option, kVK_RightOption, kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function:
            return nil
        default:
            guard let characters = characters?.trimmingCharacters(in: .whitespacesAndNewlines), !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
            return characters.uppercased()
        }
    }
}

// The shortcut, registered with macOS so it works whichever app is in front. Needs no
// permission: a registered hot key is all the app sees, never other typing.
@MainActor
final class GlobalHotKey {
    var action: () -> Void = {}
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?

    // false when macOS refuses it, usually because another app has the same keys.
    @discardableResult
    func register(_ shortcut: MenuShortcut?) -> Bool {
        unregister()
        guard let shortcut, !shortcut.isOff else { return true }
        installHandler()
        let id = EventHotKeyID(signature: OSType(0x494E_544D), id: 1)   // "INTM"
        return RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &reference) == noErr
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
    }

    private func installHandler() {
        guard handler == nil else { return }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { hotKey.action() } }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}

// Whether the shortcut field is waiting for keys: the registered shortcut is let go
// meanwhile, so pressing it is recorded rather than opening the window.
extension Notification.Name {
    static let intermissionRecordingShortcut = Notification.Name("IntermissionRecordingShortcut")
}

// Open at login, as macOS keeps it for this app.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }
    // The error's words, or nil when it worked.
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return on ? "macOS didn’t allow it. Check Login Items in System Settings." : nil
        }
    }
}

// The shortcut field: its keys, or "Type a shortcut" after a click; Esc cancels and ⓧ
// turns it off.
struct ShortcutRecorder: View {
    let shortcut: MenuShortcut?
    let change: (MenuShortcut?) -> Void
    @ViewState private var recording = false
    @ViewState private var monitor: Any?
    @ViewState private var resign: [NSObjectProtocol] = []

    var body: some View {
        HStack(spacing: 6) {
            Button(action: start) {
                HStack(spacing: 3) {
                    if recording {
                        Text("Type a shortcut").font(.system(size: 12)).foregroundStyle(.secondary)
                    } else if let shortcut {
                        ForEach(Array(shortcut.symbols.enumerated()), id: \.offset) { _, key in
                            Text(key).font(.system(size: 12, weight: .medium)).padding(.horizontal, key.count > 1 ? 4 : 0)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                        }
                    } else {
                        Text("None").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if shortcut != nil || recording {
                Button { stop(); change(nil) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.tertiary)
                }.buttonStyle(.plain).accessibilityLabel("Turn off the shortcut")
            }
        }
        .padding(.horizontal, 8).frame(width: 150, height: 26)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .strokeBorder(recording ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: recording ? 2 : 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Keyboard shortcut")
        .accessibilityValue(recording ? "Type a shortcut" : shortcut?.spoken ?? "None")
        .onDisappear(perform: stop)
    }

    // What a key pressed while recording does. Only keys typed in the window the recorder
    // is in count: anything typed in another window passes through to it untouched.
    enum Step: Equatable { case passThrough, cancel, beep, record(MenuShortcut) }
    static func step(inRecorderWindow: Bool, keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> Step {
        guard inRecorderWindow else { return .passThrough }
        if keyCode == UInt16(kVK_Escape) { return .cancel }
        guard let recorded = MenuShortcut.from(keyCode: keyCode, flags: flags, characters: characters) else { return .beep }
        return .record(recorded)
    }

    private func start() {
        guard !recording, let window = NSApp.keyWindow else { return }
        recording = true
        NotificationCenter.default.post(name: .intermissionRecordingShortcut, object: true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch Self.step(inRecorderWindow: event.window === window, keyCode: event.keyCode,
                             flags: event.modifierFlags, characters: event.charactersIgnoringModifiers) {
            case .passThrough: return event
            case .cancel: stop(); return nil
            case .beep: NSSound.beep(); return nil
            case .record(let recorded): stop(); change(recorded); return nil
            }
        }
        // Leaving the window, or the app, ends recording and gives the old keys back.
        resign = [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: name == NSWindow.didResignKeyNotification ? window : nil,
                                                   queue: .main) { _ in MainActor.assumeIsolated { stop() } }
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        resign.forEach(NotificationCenter.default.removeObserver)
        resign = []
        if recording {
            recording = false
            NotificationCenter.default.post(name: .intermissionRecordingShortcut, object: false)
        }
    }
}
