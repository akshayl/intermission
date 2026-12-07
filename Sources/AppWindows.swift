import AppKit

/// Ordinary app windows share one Dock lifecycle. Menu-bar panels are not
/// registered here: opening a session menu must not create a Dock application.
/// Owners must close registered windows before releasing them; close is the
/// lifecycle exit (weak-reference deallocation alone sends no notification).
@MainActor
final class AppWindows: NSObject {
    static let shared = AppWindows()
    private let openWindows = NSHashTable<NSWindow>.weakObjects()
    private var presentation = 0

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(willClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
    }

    func show(_ window: NSWindow) {
        openWindows.add(window)
        presentation += 1
        let generation = presentation
        NSApp.setActivationPolicy(.regular)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        // The Dock needs a run-loop turn to register an accessory -> regular
        // transition before activation can reliably bring the app forward.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.presentation == generation,
                  self.openWindows.contains(window) else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func willClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              openWindows.contains(window) else { return }
        openWindows.remove(window)
        // Evaluate after the close, including any window opened in the same
        // turn. Minimized windows remain registered and returnable via Dock.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.openWindows.allObjects.isEmpty else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
