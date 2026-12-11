import Foundation
import SwiftUI

// Claude Code's recap of a session: the sentence or two it writes into the session's
// transcript when you come back to it after being away. The transcript's format isn't a
// promise Claude Code makes, so a recap that can't be found or read is simply absent:
// the row shows no button, never an error.
struct Recap: Equatable {
    let text: String
    let at: Date

    // "just now", "12 min ago", "3 h ago", "Yesterday", "Dec 3": when it was written,
    // so an old recap never passes for what the session is doing now.
    func age(now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(at)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if calendar.isDate(at, inSameDayAs: now) || seconds < 6 * 3600 { return "\(Int(seconds / 3600)) h ago" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(at, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return at.formatted(.dateTime.month(.abbreviated).day())
    }
}

enum RecapReader {
    private static let marker = Data("\"away_summary\"".utf8)
    private static let stamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    // The last recap among these transcript lines, if any. Lines that are cut off or
    // aren't recaps are skipped.
    static func latest(in data: Data) -> Recap? {
        var end = data.endIndex
        while end > data.startIndex {
            let start = data[data.startIndex..<end].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let line = data[start..<end]
            if line.range(of: marker) != nil, let recap = parse(line) { return recap }
            end = start > data.startIndex ? start - 1 : data.startIndex
        }
        return nil
    }

    static func parse(_ line: Data) -> Recap? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["type"] as? String == "system", object["subtype"] as? String == "away_summary",
              let text = (object["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { return nil }
        let at = (object["timestamp"] as? String).flatMap { stamp.date(from: $0) } ?? Date.distantPast
        return Recap(text: text, at: at)
    }
}

// Where Claude Code keeps a session's transcript, as session_control.py finds it.
enum ClaudeTranscripts {
    static var root: URL {
        if let configured = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !configured.isEmpty {
            return URL(fileURLWithPath: configured)
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude")
    }

    static func find(_ sessionID: String, root: URL = root) -> URL? {
        guard sessionID.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil else { return nil }
        let projects = root.appendingPathComponent("projects")
        guard let folders = try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) else { return nil }
        for folder in folders {
            let file = folder.appendingPathComponent(sessionID + ".jsonl")
            if FileManager.default.fileExists(atPath: file.path) { return file }
        }
        return nil
    }
}

// The recaps of the Claude sessions on screen, read in the background, and which rows
// have theirs open (kept between openings of the menu).
@MainActor
final class RecapStore: ObservableObject {
    @Published private(set) var recaps: [String: Recap] = [:]
    @Published private(set) var open: Set<String>

    private let defaults: UserDefaults?
    private let root: URL
    private let reads: Bool
    private let queue = DispatchQueue(label: "Intermission.recaps", qos: .utility)
    // Per session: its transcript and how far it has been read, so each refresh reads
    // only what was written since.
    private struct Progress { var file: URL; var offset: UInt64; var recap: Recap? }
    private var progress: [String: Progress] = [:]
    private var reading = false
    // How far back a first read looks. A recap older than this much transcript is not
    // shown; reading a whole long transcript every time the menu opens would cost more.
    nonisolated static let firstReadBytes: UInt64 = 8 * 1024 * 1024
    private static let openKey = "recapsOpen"

    init(defaults: UserDefaults? = .standard, root: URL = ClaudeTranscripts.root) {
        self.defaults = defaults
        self.root = root
        reads = true
        open = Set(defaults?.stringArray(forKey: Self.openKey) ?? [])
    }

    // For previews and tests: recaps as given, nothing read.
    init(fixed: [String: Recap], open: Set<String> = []) {
        defaults = nil
        root = URL(fileURLWithPath: "/nonexistent")
        reads = false
        recaps = fixed
        self.open = open
    }

    func recap(_ sessionID: String?) -> Recap? { sessionID.flatMap { recaps[$0] } }
    func isOpen(_ sessionID: String?) -> Bool { sessionID.map { open.contains($0) && recaps[$0] != nil } ?? false }

    func toggle(_ sessionID: String) {
        if open.contains(sessionID) { open.remove(sessionID) } else { open.insert(sessionID) }
        save()
    }

    // All of these open, or, if they all are already, all closed.
    func toggleAll(_ sessionIDs: [String]) {
        let shown = sessionIDs.filter { recaps[$0] != nil }
        guard !shown.isEmpty else { return }
        if shown.allSatisfy(open.contains) { open.subtract(shown) } else { open.formUnion(shown) }
        save()
    }

    func allOpen(_ sessionIDs: [String]) -> Bool {
        let shown = sessionIDs.filter { recaps[$0] != nil }
        return !shown.isEmpty && shown.allSatisfy(open.contains)
    }

    private func save() { defaults?.set(Array(open).sorted(), forKey: Self.openKey) }

    // The local Claude sessions in these tabs.
    static func sessionIDs(_ inventory: Inventory?) -> [String] {
        (inventory?.windows ?? []).flatMap(\.tabs).flatMap(\.terminals)
            .filter { $0.provider == .claude && $0.remote == nil }.compactMap(\.sessionID)
    }

    // `saved`: the sessions in the saved tabs shown, whose recaps open under their rows
    // too; a closed transcript is read once and then only checked for size.
    func refresh(_ inventory: Inventory?, saved: [String] = []) {
        guard reads else { return }
        var ids = Self.sessionIDs(inventory)
        ids += saved.filter { !ids.contains($0) }
        guard !reading else { return }
        reading = true
        let known = progress
        let root = self.root
        queue.async { [weak self] in
            var updated: [String: Progress] = [:]
            for id in ids {
                var entry = known[id]
                if entry == nil, let file = ClaudeTranscripts.find(id, root: root) {
                    entry = Progress(file: file, offset: 0, recap: nil)
                }
                guard var current = entry else { continue }
                current = Self.advance(current)
                updated[id] = current
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                self.progress = updated
                let found = updated.compactMapValues(\.recap)
                if found != self.recaps { self.recaps = found }
                // Forget open rows whose sessions are gone, once the list is real.
                if inventory?.running == true, !ids.isEmpty {
                    let kept = self.open.intersection(ids)
                    if kept != self.open { self.open = kept; self.save() }
                }
            }
        }
    }

    // Reads what was written since the last read and keeps the newest recap.
    nonisolated private static func advance(_ entry: Progress) -> Progress {
        var entry = entry
        guard let handle = try? FileHandle(forReadingFrom: entry.file) else { return entry }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return entry }
        if size < entry.offset { entry.offset = 0; entry.recap = nil }   // replaced: read again
        guard size > entry.offset else { return entry }
        let start = entry.offset == 0 && size > firstReadBytes ? size - firstReadBytes : entry.offset
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return entry }
        // Only whole lines: an unfinished last line is read again next time.
        let complete = data.lastIndex(of: 0x0A).map { data[data.startIndex...$0] } ?? Data()
        if let recap = RecapReader.latest(in: complete) { entry.recap = recap }
        entry.offset = start + UInt64(complete.count)
        return entry
    }
}
