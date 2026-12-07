import AppKit
import Foundation

// Ghostty's scripting, sent as Apple Events to one running Ghostty process, addressed by
// its process ID. An event addressed this way never launches Ghostty and never reaches
// another run of it: if that process is gone, the event fails with "process not found"
// and nothing is created. The codes are Ghostty's own, from its scripting dictionary
// (Ghostty.sdef).
struct GhosttyEvents {
    let pid: pid_t

    // "pid@seconds.micro" (GhosttyRunning.launch) → its process ID.
    init?(launch: String) {
        guard let pid = launch.split(separator: "@").first.flatMap({ pid_t($0) }), pid > 0 else { return nil }
        self.pid = pid
    }
    init(pid: pid_t) { self.pid = pid }

    static func code(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }

    // A failure before anything could have reached the process (it isn't
    // there): nothing was sent. Anything else after a create was sent is
    // uncertain, and is never sent again.
    enum Failure: Error, Equatable { case notDelivered, failed(Int) }

    func event(_ eventClass: String, _ eventID: String) -> NSAppleEventDescriptor {
        NSAppleEventDescriptor.appleEvent(withEventClass: Self.code(eventClass), eventID: Self.code(eventID),
                                          targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                          returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }

    func send(_ event: NSAppleEventDescriptor, timeout: TimeInterval = 15) throws -> NSAppleEventDescriptor? {
        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply, .neverInteract, NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDontReconnect))], timeout: timeout)
        } catch let error as NSError {
            // procNotFound, or no such process: the event never left.
            if error.code == -600 || error.code == Int(ESRCH) { throw Failure.notDelivered }
            throw Failure.failed(error.code)
        }
        if let number = reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value, number != 0 {
            throw Failure.failed(Int(number))
        }
        return reply.paramDescriptor(forKeyword: keyDirectObject)
    }

    // MARK: object specifiers

    static func specifier(_ want: String, form: OSType, data: NSAppleEventDescriptor,
                          in container: NSAppleEventDescriptor?) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(want)), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(data, forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(container ?? NSAppleEventDescriptor.null(), forKeyword: AEKeyword(keyAEContainer))
        return record.coerce(toDescriptorType: DescType(typeObjectSpecifier)) ?? record
    }
    static func property(_ property: String, of container: NSAppleEventDescriptor?) -> NSAppleEventDescriptor {
        specifier("prop", form: OSType(formPropertyID), data: NSAppleEventDescriptor(typeCode: code(property)), in: container)
    }
    static func element(_ kind: String, index: Int32, of container: NSAppleEventDescriptor?) -> NSAppleEventDescriptor {
        specifier(kind, form: OSType(formAbsolutePosition), data: NSAppleEventDescriptor(int32: index), in: container)
    }
    static func every(_ kind: String, of container: NSAppleEventDescriptor?) -> NSAppleEventDescriptor {
        specifier(kind, form: OSType(formAbsolutePosition),
                  data: NSAppleEventDescriptor(descriptorType: DescType(typeAbsoluteOrdinal), bytes: [UInt32(kAEAll)], length: 4)!,
                  in: container)
    }
    static func element(_ kind: String, id: String, of container: NSAppleEventDescriptor?) -> NSAppleEventDescriptor {
        specifier(kind, form: OSType(formUniqueID), data: NSAppleEventDescriptor(string: id), in: container)
    }

    // MARK: reads (change nothing)

    func get(_ specifier: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor? {
        let getd = event("core", "getd")
        getd.setParam(specifier, forKeyword: keyDirectObject)
        return try send(getd)
    }

    func windowIDs() throws -> [String] { try ids("Gwnd", of: nil) }
    func tabIDs(in window: String) throws -> [String] { try ids("Gtab", of: Self.element("Gwnd", id: window, of: nil)) }
    func terminalIDs(in tab: NSAppleEventDescriptor) throws -> [String] { try ids("Gtrm", of: tab) }
    func frontWindowID() throws -> String? {
        try get(Self.property("ID  ", of: Self.property("GFWn", of: nil)))?.stringValue
    }

    private func ids(_ kind: String, of container: NSAppleEventDescriptor?) throws -> [String] {
        guard let list = try get(Self.property("ID  ", of: Self.every(kind, of: container))) else { return [] }
        if list.descriptorType == DescType(typeAEList) {
            return (0..<list.numberOfItems).compactMap { list.atIndex($0 + 1)?.stringValue }
        }
        return list.stringValue.map { [$0] } ?? []
    }

    // A new surface configuration from Ghostty itself (no window is made),
    // with the folder and the text to type set in it.
    func configuration(folder: String, input: String) throws -> NSAppleEventDescriptor {
        guard let config = try send(event("Ghst", "NSCf")) else { throw Failure.failed(-1) }
        let record = config.descriptorType == DescType(typeAERecord) ? config : (config.coerce(toDescriptorType: DescType(typeAERecord)) ?? config)
        record.setDescriptor(NSAppleEventDescriptor(string: folder), forKeyword: Self.code("GScD"))
        if !input.isEmpty { record.setDescriptor(NSAppleEventDescriptor(string: input), forKeyword: Self.code("GScI")) }
        return record
    }

    // MARK: changes

    func newWindow(configuration: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let create = event("Ghst", "NWin")
        create.setParam(configuration, forKeyword: Self.code("GNwS"))
        guard let window = try send(create) else { throw Failure.failed(-1) }
        return window
    }

    func newTab(in window: NSAppleEventDescriptor, configuration: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let create = event("Ghst", "NTab")
        create.setParam(window, forKeyword: Self.code("GNtW"))
        create.setParam(configuration, forKeyword: Self.code("GNtS"))
        guard let tab = try send(create) else { throw Failure.failed(-1) }
        return tab
    }

    func select(tab: NSAppleEventDescriptor) throws {
        let select = event("Ghst", "SlTb")
        select.setParam(tab, forKeyword: keyDirectObject)
        _ = try send(select)
    }

    func setNameOverride(_ name: String, of tab: NSAppleEventDescriptor) throws {
        let set = event("core", "setd")
        set.setParam(Self.property("GTno", of: tab), forKeyword: keyDirectObject)
        set.setParam(NSAppleEventDescriptor(string: name), forKeyword: Self.code("data"))
        _ = try send(set)
    }

    func firstTerminalID(of tab: NSAppleEventDescriptor) throws -> String? {
        try get(Self.property("ID  ", of: Self.element("Gtrm", index: 1, of: tab)))?.stringValue
    }
}
