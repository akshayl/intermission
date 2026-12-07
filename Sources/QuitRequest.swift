import Foundation

// How scripts/setup.sh stops the app before replacing it. Only the app knows whether a
// save, a restart or a restore is under way, so it is asked; it answers and quits in one
// step, and nothing can start in between.
enum QuitRequest {
    enum Answer: Equatable { case quitting, busy(String), none }
    private static let ask = Notification.Name("co.electricmonk.intermission.quit-if-idle")
    private static let reply = Notification.Name("co.electricmonk.intermission.quit-answer")

    static func same(_ a: String, _ b: String) -> Bool {
        URL(fileURLWithPath: a).resolvingSymlinksInPath().path == URL(fileURLWithPath: b).resolvingSymlinksInPath().path
    }

    // `work` says what is under way, or nil. Another copy of the app ignores the request.
    @MainActor
    static func listen(app: String = Bundle.main.bundlePath, work: @escaping @MainActor () -> String?,
                       quit: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        // Registered on the main thread, so delivered there.
        DistributedNotificationCenter.default().addObserver(forName: ask, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let asked = note.userInfo?["app"] as? String, let token = note.userInfo?["token"] as? String, same(asked, app) else { return }
                let busy = work()
                DistributedNotificationCenter.default().postNotificationName(reply, object: nil,
                    userInfo: ["token": token, "busy": busy ?? ""], deliverImmediately: true)
                if busy == nil { quit() }
            }
        }
    }

    static func send(to app: String, wait: TimeInterval = 5) -> Answer {
        let token = UUID().uuidString, center = DistributedNotificationCenter.default()
        final class Box: @unchecked Sendable { var answer = Answer.none }
        let box = Box()
        let observer = center.addObserver(forName: reply, object: nil, queue: nil) { note in
            guard note.userInfo?["token"] as? String == token, let busy = note.userInfo?["busy"] as? String else { return }
            box.answer = busy.isEmpty ? .quitting : .busy(busy)
        }
        defer { center.removeObserver(observer) }
        center.postNotificationName(ask, object: nil, userInfo: ["app": app, "token": token], deliverImmediately: true)
        let deadline = Date().addingTimeInterval(wait)
        while box.answer == .none && Date() < deadline { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        return box.answer
    }
}
