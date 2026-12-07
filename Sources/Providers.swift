import AppKit

enum AgentProvider: String, Codable {
    case claude, codex

    // A real, transparent image reserves the native menu's image column for
    // unrecognised sessions too; nil would pull their text to the left.
    static let emptyMenuImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in true }
        image.accessibilityDescription = ""
        return image
    }()
    private static let claudeImage = image(.claude)
    private static let codexImage = image(.codex)

    var displayName: String { self == .claude ? "Claude Code" : "Codex" }

    var menuImage: NSImage? { self == .claude ? Self.claudeImage : Self.codexImage }

    // The logos belong to their owners and aren't part of this project: an image a
    // local build adds, else the icon of the maker's own app on this Mac, else a plain
    // mark.
    private static func image(_ provider: AgentProvider) -> NSImage {
        let image = added(provider == .claude ? "Claude" : "OpenAI")
            ?? installed(provider == .claude ? ["com.anthropic.claudefordesktop"] : ["com.openai.codex", "com.openai.chat"])
            ?? plainMark(provider)
        image.size = NSSize(width: 18, height: 18)
        image.accessibilityDescription = provider.displayName
        return image
    }
    private static func added(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }
    private static func installed(_ bundleIDs: [String]) -> NSImage? {
        bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
            .map { NSWorkspace.shared.icon(forFile: $0.path).copy() as! NSImage }
    }
    static func plainMark(_ provider: AgentProvider) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            (provider == .claude ? NSColor(srgbRed: 0.72, green: 0.38, blue: 0.26, alpha: 1) : NSColor(srgbRed: 0.25, green: 0.27, blue: 0.31, alpha: 1)).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
            let text = NSAttributedString(string: provider == .claude ? "C" : ">_", attributes: [
                .font: NSFont.systemFont(ofSize: provider == .claude ? 11 : 8, weight: .bold), .foregroundColor: NSColor.white])
            let size = text.size()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
    }
}

struct AgentProcess {
    let tty: String
    let command: String
    let start: String

    func provider(matchingTTY device: String?) -> AgentProvider? {
        guard let device, device.hasPrefix("/dev/"), tty != "??",
              device == "/dev/" + tty else { return nil }
        // Only the foreground process, never arguments, tab titles, cwd or an
        // unrelated descendant. Unknown runtimes and wrappers stay unlabelled.
        switch (command as NSString).lastPathComponent {
        case "claude": return .claude
        case "codex": return .codex
        default: return nil
        }
    }

    static func parse(_ output: String) -> [Int32: AgentProcess] {
        var result: [Int32: AgentProcess] = [:]
        for line in output.split(separator: "\n") {
            let fields = line.split(maxSplits: 7, whereSeparator: { $0.isWhitespace })
            guard fields.count == 8, let pid = Int32(fields[0]), pid > 0 else { continue }
            result[pid] = AgentProcess(tty: String(fields[1]), command: String(fields[7]).trimmingCharacters(in: .whitespaces),
                                      start: fields[2...6].joined(separator: " "))
        }
        return result
    }

    // A launcher in front (a Python or shell wrapper) with exactly one kind of agent
    // among its direct children on the same terminal. Identifies the provider for the
    // icon and status only; pausing still needs the agent itself in front.
    static func wrappedProviders(_ wrappers: [Int32: String], psOutput: String) -> [Int32: AgentProvider] {
        var found: [Int32: Set<AgentProvider>] = [:]
        for line in psOutput.split(separator: "\n") {
            let f = line.split(maxSplits: 3, whereSeparator: { $0.isWhitespace })
            guard f.count == 4, let ppid = Int32(f[1]), let tty = wrappers[ppid], String(f[2]) == tty else { continue }
            switch (String(f[3]).trimmingCharacters(in: .whitespaces) as NSString).lastPathComponent {
            case "claude": found[ppid, default: []].insert(.claude)
            case "codex": found[ppid, default: []].insert(.codex)
            default: break
            }
        }
        return found.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    static func readWrapped(_ wrappers: [Int32: String]) -> [Int32: AgentProvider] {
        guard !wrappers.isEmpty else { return [:] }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-A", "-o", "pid=,ppid=,tty=,comm="]
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "C"]) { _, new in new }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [:] }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [:] }
        return wrappedProviders(wrappers, psOutput: String(decoding: output, as: UTF8.self))
    }

    static func read(pids: [Int32]) -> [Int32: AgentProcess] {
        let unique = Set(pids.filter { $0 > 0 }).sorted()
        guard !unique.isEmpty else { return [:] }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        // Keep comm last: macOS ps otherwise truncates this column.
        process.arguments = ["-p", unique.map(String.init).joined(separator: ","), "-o", "pid=,tty=,lstart=,comm="]
        process.environment = ProcessInfo.processInfo.environment.merging(["TZ": "UTC", "LC_ALL": "C"]) { _, new in new }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        // This executes inside the existing disposable, deadline-bound helper.
        do { try process.run() } catch { return [:] }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [:] }
        return parse(String(decoding: output, as: UTF8.self))
    }
}

// Supported provider discovery; native pid files are not needed by the UI.
struct ClaudeSession: Equatable {
    let id: String
    let cwd: String?
    let executable: String
    // What Claude says the conversation is doing right now.
    var activity: AgentActivity? = nil
}

// Claude's own word for a conversation's state in `claude agents --json`:
// idle (its turn ended, ready for the user), busy (working, including
// background work) or waiting (a permission prompt or question for the
// user). Anything else is unknown and shows as plain running.
enum AgentActivity: String, Codable, Equatable {
    case idle, busy, waiting

    // Claude's word as it reports it. "shell" is a finished turn with a
    // background shell command still running: work under way, so it reads
    // as busy, like a background agent (Claude Code 2.1.330).
    static func from(_ status: String?) -> AgentActivity? {
        status == "shell" ? .busy : status.flatMap(AgentActivity.init(rawValue:))
    }

    static func parse(_ rows: [[String: Any]]) -> [Int32: AgentActivity] {
        var result: [Int32: AgentActivity] = [:]
        for row in rows {
            if let pid = (row["pid"] as? NSNumber)?.int32Value,
               let activity = AgentActivity.from(row["status"] as? String) {
                result[pid] = activity
            }
        }
        return result
    }
}

enum ClaudeSessions {
    // Each running conversation by process ID, with its own folder: Claude
    // files a conversation under the folder it started in, which can differ
    // from the folder Ghostty reports for the tab, and Restore resumes there.
    // Nil when Claude's list couldn't be read at all.
    static func read() -> [Int32: ClaudeSession]? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let candidates = [home.appendingPathComponent(".local/bin/claude").path,
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let child = Process()
        let output = Pipe()
        child.executableURL = URL(fileURLWithPath: binary)
        child.arguments = ["agents", "--json"]
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { return nil }
        return parse(data, executable: binary)
    }

    static func parse(_ data: Data, executable: String) -> [Int32: ClaudeSession]? {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var result: [Int32: ClaudeSession] = [:]
        for row in rows {
            if let pid = (row["pid"] as? NSNumber)?.int32Value, let id = row["sessionId"] as? String,
               UUID(uuidString: id) != nil {
                let cwd = (row["cwd"] as? String).flatMap { $0.hasPrefix("/") ? $0 : nil }
                result[pid] = ClaudeSession(id: id, cwd: cwd, executable: executable,
                                            activity: AgentActivity.from(row["status"] as? String))
            }
        }
        return result
    }
}

// Which Claude Code version is installed, and which one each open tab runs.
// Claude Code's own installer keeps each version in its own folder
// (…/claude/versions/2.1.327) and points `claude` at the newest; an open
// conversation keeps running the binary it started with. Only a version read
// from that same layout is reported, so another runtime (a Node install, say)
// never passes off its own version number as Claude's.
struct InstalledClaude: Equatable {
    let version: String
    let folder: String  // the path up to the version component
}

enum ClaudeVersions {
    static func installed(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> InstalledClaude? {
        let candidates = [home.appendingPathComponent(".local/bin/claude").path,
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        return parse(URL(fileURLWithPath: binary).resolvingSymlinksInPath().path)
    }

    static func running(pid: Int32, alongside installed: InstalledClaude) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        guard let found = parse(String(cString: buffer)), found.folder == installed.folder else { return nil }
        return found.version
    }

    // The last path component that is a version number, and the folder it sits in.
    static func parse(_ path: String) -> InstalledClaude? {
        let components = (path as NSString).pathComponents
        guard let index = components.lastIndex(where: { isVersion($0) }) else { return nil }
        return InstalledClaude(version: components[index],
                               folder: NSString.path(withComponents: Array(components[..<index])))
    }

    static func isVersion(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    static func isOlder(_ lhs: String, than rhs: String) -> Bool {
        let left = lhs.split(separator: ".").map { Int($0) ?? 0 }, right = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0, b = index < right.count ? right[index] : 0
            if a != b { return a < b }
        }
        return false
    }
}

// A tab joined to a session on another machine: ssh, mosh or et to a host, `tmux
// attach`, or a command the user names in Settings' file as one that joins a session
// elsewhere (`hop`, say). Resume All types `command` into the tab's shell again, so the
// tab rejoins. Nothing else a tab was running is ever re-run.
struct RemoteJoin: Codable, Equatable {
    // As it is typed again: the program and its arguments, every word plain, so the line
    // means the same to the shell it's typed into and to a far shell.
    var command: String
    // The machine it joins, when it can be told: "devbox".
    var host: String? = nil

    // The row's second line, where a local tab shows its folder.
    var label: String {
        if let host { return "on " + host }
        return Self.words(command).first.map(Self.name) == "tmux" ? "in tmux" : "attached elsewhere"
    }
    // Once Pause has disconnected it: "disconnected from devbox".
    var disconnectedLabel: String { host.map { "disconnected from " + $0 } ?? "disconnected" }

    // The session it joins on the far side, when the command names one: `tmux attach -t
    // NAME`, `ssh host tmux a -t NAME`, or a named rejoin command's last word (`hop
    // api`). Used only to ask the host what runs there; never typed anywhere.
    var sessionName: String? {
        var words = Self.words(command)
        guard let first = words.first else { return nil }
        if Self.builtIn.contains(Self.name(first)) {
            guard let target = Self.target(Self.name(first), Array(words.dropFirst())), !target.remote.isEmpty else { return nil }
            words = target.remote
        }
        guard let head = words.first.map(Self.name) else { return nil }
        if head == "tmux" {
            guard let flag = words.firstIndex(of: "-t"), flag + 1 < words.count else { return nil }
            let name = words[flag + 1].split(separator: ":").first.map(String.init) ?? ""
            return name.isEmpty ? nil : name
        }
        guard words.count >= 2, let last = words.last, !last.hasPrefix("-") else { return nil }
        return last
    }

    // The row's Restart for a joined session: the same rejoin command with its restart
    // verb after the program, run here (`/…/hop restart mobile`); the command itself
    // reaches the far side, as it does to join. Only a named rejoin command with a verb,
    // every word plain, the program a full path; never ssh, mosh, et or tmux themselves.
    static let builtIn: Set<String> = ["ssh", "mosh", "et"]
    static let tmuxAttach: Set<String> = ["attach", "a", "at", "attach-session"]
    static let screenAttach: Set<String> = ["-r", "-x", "-R", "-dr", "-rd", "-DR"]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh"]
    // ssh's options that take a value as the next word.
    private static let sshValueFlags = Set("BbcDEeFIiJLlmOoPpQRSWw")

    // A word typed again must mean the same to any shell, here or over there: letters,
    // digits and. _ @: / +, % = -, not starting with "=". Anything else (; & | ` $ ( ) <
    // > quotes, spaces, ~, globs, braces) and the tab is not rejoined.
    static func isPlain(_ word: String) -> Bool {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._@:/+,%=-")
        return !word.isEmpty && !word.hasPrefix("=") && word.unicodeScalars.allSatisfy { safe.contains($0) }
    }

    // A process's real arguments, as the kernel holds them (not ps's text, whose spaces
    // can't be told from argument boundaries), and the file it runs.
    struct ProcessArgs: Equatable {
        var executable: String
        var argv: [String]
    }

    // `own` is the tab's foreground process; `children` what it started on
    // the same terminal (a wrapper's own ssh), read only for the host.
    static func detect(_ own: ProcessArgs, children: [ProcessArgs] = [], rejoinCommands: [String] = []) -> RemoteJoin? {
        guard let first = own.argv.first else { return nil }
        let program: String, arguments: [String]
        if shells.contains(name(own.executable)) || shells.contains(name(first)) {
            // A script run by its shell, by its full path ("/bin/zsh
            // /Users/me/.local/bin/hop mobile"): typed again as that exact script. A login
            // shell, `zsh -c …` or a relative path: no.
            guard own.argv.count >= 2, own.argv[1].hasPrefix("/") else { return nil }
            program = own.argv[1]; arguments = Array(own.argv.dropFirst(2))
        } else {
            guard own.executable.hasPrefix("/") else { return nil }
            program = own.executable; arguments = Array(own.argv.dropFirst())
        }
        guard isPlain(program), arguments.allSatisfy(isPlain) else { return nil }
        let command = ([program] + arguments).joined(separator: " ")
        switch name(program) {
        case "ssh", "mosh", "et":
            guard let target = target(name(program), arguments, strict: true), isPlain(target.host),
                  joinsSession(target.remote, rejoinCommands: rejoinCommands) else { return nil }
            return RemoteJoin(command: command, host: target.host)
        case "tmux":
            guard isTmuxAttach(arguments) else { return nil }
            return RemoteJoin(command: command)
        default:
            guard rejoinCommands.contains(name(program)) else { return nil }
            let host = children.lazy.compactMap { child -> String? in
                let head = name(child.executable)
                guard builtIn.contains(head) else { return nil }
                return target(head, Array(child.argv.dropFirst())).flatMap { isPlain($0.host) ? $0.host : nil }
            }.first
            return RemoteJoin(command: command, host: host)
        }
    }

    // Before a saved command is typed again, it is checked once more: every
    // word plain, and a built-in program used only to join (an older or
    // hand-edited save can't slip anything else through).
    static func isSafeToType(_ command: String, rejoinCommands: [String]) -> Bool {
        let words = words(command)
        guard let first = words.first, words.allSatisfy(isPlain), !command.contains("  "),
              command == words.joined(separator: " ") else { return false }
        switch name(first) {
        case "ssh", "mosh", "et":
            guard let target = target(name(first), Array(words.dropFirst()), strict: true) else { return false }
            return joinsSession(target.remote, rejoinCommands: rejoinCommands)
        case "tmux": return isTmuxAttach(Array(words.dropFirst()))
        default: return rejoinCommands.contains(name(first))
        }
    }

    // The host and any command run there, from ssh's, mosh's or et's arguments. `strict`
    // is for a command that will be typed again: only options known to just connect are
    // allowed, anything else (a command or control option, a forward, a config file, an
    // unknown flag) and it is no rejoin. Not strict reads only the host, from a
    // wrapper's own ssh, which is never typed again.
    static func target(_ program: String, _ arguments: [String], strict: Bool = false) -> (host: String, remote: [String])? {
        var index = 0
        if strict {
            guard let end = allowedOptionsEnd(program, arguments) else { return nil }
            index = end
        } else {
            while index < arguments.count {
                let word = arguments[index]
                if word == "--" { index += 1; break }
                guard word.hasPrefix("-"), word.count > 1 else { break }
                if program == "ssh", word.count == 2, sshValueFlags.contains(word.last!) { index += 1 }
                else if program != "ssh", ["-p", "--port", "--ssh", "--client", "--server", "--predict", "--family", "--bind-server", "-t", "--jumphost", "--jport"].contains(word) { index += 1 }
                index += 1
            }
        }
        guard index < arguments.count else { return nil }
        var host = arguments[index]
        if strict && host.hasPrefix("-") { return nil }
        if host.hasPrefix("ssh://") { host = String(host.dropFirst(6)) }
        if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
        if program != "ssh" || !host.contains("[") { host = String(host.split(separator: ":").first ?? Substring(host)) }
        guard !host.isEmpty else { return nil }
        var remote = Array(arguments[(index + 1)...])
        if remote.first == "--" { remote.removeFirst() }
        return (host, remote)
    }

    // ssh flags that only change how it connects, combinable ("-tq").
    static let sshPlainFlags = Set("46AaCqtTxXv")
    // ssh -o keys that only change how it connects; command, forwarding,
    // proxy, include and match keys are not here.
    static let sshSafeKeys: Set<String> = ["connecttimeout", "serveraliveinterval", "serveralivecountmax", "loglevel",
        "batchmode", "port", "user", "identityfile", "identitiesonly", "compression", "connectionattempts"]

    // Where the options end and the host begins, if every option is one of
    // the allowed ones; nil for anything else.
    static func allowedOptionsEnd(_ program: String, _ arguments: [String]) -> Int? {
        func digits(_ value: String) -> Bool { !value.isEmpty && value.allSatisfy(\.isNumber) }
        var index = 0
        while index < arguments.count {
            let word = arguments[index]
            guard word.hasPrefix("-"), word.count > 1 else { return index }
            guard isPlain(word) else { return nil }
            switch program {
            case "ssh":
                if word == "-p" || word == "-l" || word == "-i" {
                    guard index + 1 < arguments.count else { return nil }
                    let value = arguments[index + 1]
                    guard isPlain(value), !value.hasPrefix("-"), word != "-p" || digits(value) else { return nil }
                    index += 2
                } else if word == "-o" || word.hasPrefix("-o") {
                    var option: String
                    if word == "-o" {
                        guard index + 1 < arguments.count else { return nil }
                        option = arguments[index + 1]; index += 2
                    } else {
                        option = String(word.dropFirst(2)); index += 1
                    }
                    var key = option, value: String? = nil
                    if let equals = option.firstIndex(of: "=") {
                        key = String(option[..<equals]); value = String(option[option.index(after: equals)...])
                    } else if index < arguments.count, word == "-o" {
                        // "-o Key Value": the value is the next word.
                        value = arguments[index]; index += 1
                    }
                    guard sshSafeKeys.contains(key.lowercased()), let value, isPlain(value), !value.hasPrefix("-") else { return nil }
                } else {
                    guard word.dropFirst().allSatisfy({ sshPlainFlags.contains($0) }) else { return nil }
                    index += 1
                }
            case "mosh":
                if word.hasPrefix("--port="), digits(String(word.dropFirst(7))) { index += 1 }
                else if word == "-p", index + 1 < arguments.count, digits(arguments[index + 1]) { index += 2 }
                else { return nil }
            case "et":
                if word == "-p", index + 1 < arguments.count, digits(arguments[index + 1]) { index += 2 }
                else { return nil }
            default: return nil
            }
        }
        return index
    }

    // Only a session to rejoin, never a command that does work there: no
    // command (a login), exactly `tmux attach`, `screen -r`/`-x`, or a named
    // command with plain words.
    static func joinsSession(_ remote: [String], rejoinCommands: [String]) -> Bool {
        guard let head = remote.first.map(name) else { return true }
        guard remote.allSatisfy(isPlain) else { return false }
        if head == "tmux" { return isTmuxAttach(Array(remote.dropFirst())) }
        if head == "screen" {
            let rest = Array(remote.dropFirst())
            guard let flag = rest.first, screenAttach.contains(flag), rest.count <= 2 else { return false }
            return rest.count == 1 || !rest[1].hasPrefix("-")
        }
        return rejoinCommands.contains(head)
    }

    // `tmux [-L name | -S path] attach|a|at|attach-session [-t target] [-d]`
    // and nothing more: no `\;` chaining another tmux command after it.
    static func isTmuxAttach(_ words: [String]) -> Bool {
        var index = 0
        if index < words.count, words[index] == "-L" || words[index] == "-S" {
            guard index + 1 < words.count, !words[index + 1].hasPrefix("-") else { return false }
            index += 2
        }
        guard index < words.count, tmuxAttach.contains(words[index]) else { return false }
        index += 1
        var seenTarget = false, seenDetach = false
        while index < words.count {
            if words[index] == "-t", !seenTarget, index + 1 < words.count, !words[index + 1].hasPrefix("-") {
                seenTarget = true; index += 2
            } else if words[index] == "-d", !seenDetach {
                seenDetach = true; index += 1
            } else { return false }
        }
        return words.allSatisfy(isPlain)
    }

    static func name(_ word: String) -> String {
        let trimmed = word.hasPrefix("-") ? String(word.dropFirst()) : word
        return (trimmed as NSString).lastPathComponent
    }

    // A saved command's words: plain, so one space apart.
    static func words(_ command: String) -> [String] { command.split(separator: " ").map(String.init) }

    // Each candidate's own arguments and its children's on the same terminal
    // (two levels). `psOutput` gives only the process tree (pid, ppid, tty);
    // arguments come from `args`, read from the kernel.
    static func parse(_ wrappers: [Int32: String], psOutput: String, args: [Int32: ProcessArgs],
                      rejoinCommands: [String]) -> [Int32: RemoteJoin] {
        let children = tree(psOutput)
        var result: [Int32: RemoteJoin] = [:]
        for (pid, tty) in wrappers {
            guard let own = args[pid] else { continue }
            let below = descendants(of: pid, tty: tty, in: children)
            if let join = detect(own, children: below.compactMap { args[$0] }, rejoinCommands: rejoinCommands) { result[pid] = join }
        }
        return result
    }

    static func tree(_ psOutput: String) -> [Int32: [(Int32, String)]] {
        var children: [Int32: [(Int32, String)]] = [:]
        for line in psOutput.split(separator: "\n") {
            let f = line.split(whereSeparator: { $0.isWhitespace })
            guard f.count >= 3, let pid = Int32(f[0]), let ppid = Int32(f[1]) else { continue }
            children[ppid, default: []].append((pid, String(f[2])))
        }
        return children
    }

    static func descendants(of pid: Int32, tty: String, in children: [Int32: [(Int32, String)]]) -> [Int32] {
        let direct = (children[pid] ?? []).filter { $0.1 == tty }
        let below = direct.flatMap { (children[$0.0] ?? []).filter { $0.1 == tty } }
        return (direct + below).map(\.0)
    }

    // Which of those aren't joins can only be said of the ones that could be read. The
    // rest are unknown, not absent: a restore must not take a join it couldn't see for
    // one that isn't open.
    static func unresolved(_ wrappers: [Int32: String], psOutput: String, args: [Int32: ProcessArgs], joins: [Int32: RemoteJoin],
                           otherUsers: (Int32) -> Bool = otherUsers) -> Set<Int32> {
        let children = tree(psOutput)
        return Set(wrappers.filter { pid, tty in
            guard joins[pid] == nil else { return false }
            return ([pid] + descendants(of: pid, tty: tty, in: children)).contains { args[$0] == nil && !otherUsers($0) }
        }.keys)
    }
    // Another user's process (`sudo …`) never shows its arguments. It isn't one of the
    // user's joins either: those were all read from their own.
    static func otherUsers(_ pid: Int32) -> Bool {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbsi_uid != getuid()
    }

    static func read(_ wrappers: [Int32: String], rejoinCommands: [String]) -> (joins: [Int32: RemoteJoin], unresolved: Set<Int32>) {
        guard !wrappers.isEmpty else { return ([:], []) }
        let unknown = ([Int32: RemoteJoin](), Set(wrappers.keys))
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-A", "-o", "pid=,ppid=,tty="]
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "C"]) { _, new in new }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return unknown }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return unknown }
        let children = tree(output)
        var args: [Int32: ProcessArgs] = [:]
        for (pid, tty) in wrappers {
            for each in [pid] + descendants(of: pid, tty: tty, in: children) { args[each] = readArgs(each) }
        }
        let joins = parse(wrappers, psOutput: output, args: args, rejoinCommands: rejoinCommands)
        return (joins, unresolved(wrappers, psOutput: output, args: args, joins: joins))
    }

    // KERN_PROCARGS2: argc, the executable's path, then each argument
    // NUL-terminated. Readable for one's own processes without privileges.
    static func readArgs(_ pid: Int32) -> ProcessArgs? {
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var limit = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&limit, 2, &argmax, &size, nil, 0) == 0, argmax > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(argmax))
        size = buffer.count
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return parseProcArgs(Array(buffer.prefix(size)))
    }

    static func parseProcArgs(_ buffer: [UInt8]) -> ProcessArgs? {
        guard buffer.count > 4 else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc > 0 else { return nil }
        var index = 4
        func string() -> String {
            let start = index
            while index < buffer.count, buffer[index] != 0 { index += 1 }
            return String(decoding: buffer[start..<index], as: UTF8.self)
        }
        let executable = string()
        while index < buffer.count, buffer[index] == 0 { index += 1 }
        var argv: [String] = []
        while argv.count < argc, index < buffer.count {
            argv.append(string())
            index += 1
        }
        guard argv.count == argc, !executable.isEmpty else { return nil }
        return ProcessArgs(executable: executable, argv: argv)
    }
}

// What runs in a remote tab's session, asked of its host. Never inferred from the tab's
// title: the host is asked over ssh, read-only, which tmux sessions it has and what runs
// in front in each pane. Only one session of that name, with one pane whose foreground
// runs `claude`, counts; anything else leaves the row as it was.
enum RemoteAgents {
    // Run on the host with `sh -s`: every tmux server of the user (each socket
    // once, /tmp and /private/tmp being one place on macOS), then the
    // foreground state of every terminal. Reads only.
    static let script = #"""
    t=; for c in /opt/homebrew/bin/tmux /usr/local/bin/tmux "$(command -v tmux 2>/dev/null)"; do
      [ -n "$c" ] && [ -x "$c" ] && { t=$c; break; }; done
    [ -n "$t" ] || exit 0
    seen=
    for d in "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)" "/tmp/tmux-$(id -u)" "/private/tmp/tmux-$(id -u)"; do
      r=$(cd "$d" 2>/dev/null && pwd -P) || continue
      case " $seen " in *" $r "*) continue;; esac
      seen="$seen $r"
      for s in "$r"/*; do [ -S "$s" ] || continue
        "$t" -S "$s" list-panes -a -F "P	$s	#{session_name}	#{pane_tty}	#{session_attached}" 2>/dev/null; done
    done
    ps -A -o tty=,stat=,comm=
    for c in "$HOME/.local/bin/claude" /opt/homebrew/bin/claude /usr/local/bin/claude; do
      [ -x "$c" ] || continue
      "$c" agents --json 2>/dev/null | awk '{print "A\t" $0}'
      ps -A -o pid=,tty= | awk '{print "Q\t" $1 "\t" $2}'
      break
    done
    """#

    // The one pane of the tmux session the tab joined. A session name can exist on
    // several tmux servers; when it does, only a session someone is attached to counts —
    // the tab's own.
    static func paneTTY(in output: String, session: String) -> String? {
        var servers: [String: (attached: Bool, ttys: [String])] = [:]  // socket → its session's panes
        for line in output.split(separator: "\n") where line.hasPrefix("P\t") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 4 || f.count == 5, f[2] == session else { continue }
            let attached = f.count == 4 || (Int(f[4]) ?? 0) > 0
            servers[f[1], default: (attached, [])].ttys.append(f[3].replacingOccurrences(of: "/dev/", with: ""))
        }
        let candidates = servers.count > 1 ? servers.filter { $0.value.attached } : servers
        guard candidates.count == 1, let ttys = candidates.values.first?.ttys, ttys.count == 1 else { return nil }
        return ttys[0]
    }

    static func agent(in output: String, session: String) -> AgentProvider? {
        var foreground: [String: Set<String>] = [:]  // tty → programs in front
        for line in output.split(separator: "\n") {
            if line.hasPrefix("A\t") || line.hasPrefix("Q\t") || line.hasPrefix("P\t") { continue }
            do {
                let f = line.split(maxSplits: 2, whereSeparator: { $0 == " " || $0 == "\t" })
                guard f.count == 3, f[1].contains("+") else { continue }
                foreground[String(f[0]), default: []].insert(RemoteJoin.name(String(f[2]).trimmingCharacters(in: .whitespaces)))
            }
        }
        guard let tty = paneTTY(in: output, session: session), let programs = foreground[tty] else { return nil }
        // Exactly one of the two in front, directly or as a launcher's child: that one.
        let claude = programs.contains("claude"), codex = programs.contains("codex")
        if claude && !codex { return .claude }
        if codex && !claude { return .codex }
        return nil
    }

    // What that session's Claude is doing, from the host's own `claude agents --json`:
    // the one Claude whose process sits on the session's one pane. Nil, a plain running
    // dot, when the host has no such list or it can't be matched exactly.
    static func activity(in output: String, session: String) -> AgentActivity? {
        guard agent(in: output, session: session) == .claude else { return nil }
        var json = "", ttys: [Int32: String] = [:]
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if f.first == "A" { json += f.dropFirst().joined(separator: "\t") + "\n" }
            else if f.first == "Q", f.count == 3, let pid = Int32(f[1]) { ttys[pid] = f[2] }
        }
        guard let tty = paneTTY(in: output, session: session),
              let rows = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return nil }
        // Every listed Claude on that pane counts, whatever its status says, so a row
        // with a missing or unknown status can't hide another one: exactly one there, or
        // the state is unknown.
        let pids = rows.compactMap { ($0["pid"] as? NSNumber)?.int32Value }.filter { ttys[$0] == tty }
        guard pids.count == 1, let pid = pids.first else { return nil }
        return AgentActivity.parse(rows)[pid]
    }
}

// One ssh per host at most every 5 s, run off the read path: a read gets whatever the
// last answer was and, when that is stale, starts a fresh ask in the background for the
// next read (Ghostty is read every 5 s).
final class RemoteAgentCache: @unchecked Sendable {
    static let shared = RemoteAgentCache()
    private let lock = NSLock()
    private var answers: [String: (at: Date, output: String?)] = [:]
    private var asking: Set<String> = []
    let interval: TimeInterval
    var now: () -> Date = Date.init
    // The ask itself; replaced in tests.
    var ask: (String) -> String? = RemoteAgentCache.askOverSSH
    var queue = DispatchQueue(label: "co.electricmonk.intermission.remote-agents", qos: .utility)

    init(interval: TimeInterval = 5) { self.interval = interval }

    func output(for host: String) -> String? {
        lock.lock()
        let answer = answers[host]
        let stale = answer.map { now().timeIntervalSince($0.at) >= interval } ?? true
        let start = stale && !asking.contains(host)
        if start { asking.insert(host) }
        lock.unlock()
        if start {
            queue.async { [self] in
                let output = ask(host)
                lock.lock()
                answers[host] = (now(), output)
                asking.remove(host)
                lock.unlock()
            }
        }
        return answer?.output
    }

    // The app decorates each inventory its --probe helper sends back. The cache, the ask
    // and its deadline live here in the app, which lasts; a helper exits after one read,
    // so a cache there would never be used.
    func decorate(_ inventory: Inventory) -> Inventory {
        var changed = false
        let windows = inventory.windows.map { window in
            GhosttyWindow(id: window.id, tabs: window.tabs.map { tab in
                GhosttyTab(id: tab.id, name: tab.name, terminals: tab.terminals.map { terminal in
                    var decorated = terminal
                    if let remote = terminal.remote, let host = remote.host, let session = remote.sessionName {
                        let answer = output(for: host)
                        decorated.remoteAgent = answer.flatMap { RemoteAgents.agent(in: $0, session: session) }
                        decorated.agentActivity = answer.flatMap { RemoteAgents.activity(in: $0, session: session) }
                        changed = true
                    }
                    return decorated
                }, focusedTerminalID: tab.focusedTerminalID, nameOverride: tab.nameOverride)
            }, selectedTabID: window.selectedTabID)
        }
        guard changed else { return inventory }
        var decorated = Inventory(running: inventory.running, windows: windows, capturedAt: inventory.capturedAt)
        decorated.claudeIdentityComplete = inventory.claudeIdentityComplete
        decorated.unresolvedTerminals = inventory.unresolvedTerminals
        decorated.installedClaudeVersion = inventory.installedClaudeVersion
        return decorated
    }

    static func askOverSSH(_ host: String) -> String? {
        guard RemoteJoin.isPlain(host), !host.hasPrefix("-") else { return nil }
        return run("/usr/bin/ssh", ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "LogLevel=ERROR", "--", host, "sh", "-s"],
                   input: Data(RemoteAgents.script.utf8), timeout: 15)
    }

    // Runs a child with a hard deadline: terminated at `timeout`, killed two
    // seconds later if still there. Never waits on a person.
    static func run(_ executable: String, _ arguments: [String], input: Data, timeout: TimeInterval) -> String? {
        let process = Process()
        let stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        stdin.fileHandleForWriting.write(input)
        try? stdin.fileHandleForWriting.close()
        let pid = process.processIdentifier
        let deadline = DispatchWorkItem {
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { kill(pid, SIGKILL) } }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
