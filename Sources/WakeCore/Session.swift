import Foundation

public enum Kind: String, CaseIterable, Codable, Sendable {
    case system = "PreventUserIdleSystemSleep"
    case display = "PreventUserIdleDisplaySleep"
    case disk = "PreventDiskIdle"
}

public struct Preferences: Codable, Equatable, Sendable {
    public var protections: Set<Kind> = [.system, .display]
    public var lowBattery = true
    public var threshold = 20
    public var showMenuTime = true
    public var showDock = false
    public var showDockTime = true
    public var notify = false
    public var menuReminder: Bool?
    public var preferSystemLid: Bool?
    public var lidCommand: LidCommand { preferSystemLid == true ? .automatic : .takeOver }
    public var presets = [15, 30, 60, 120]

    public init() {}

    public func needsClock(panelVisible: Bool) -> Bool {
        panelVisible || showMenuTime || (showDock && showDockTime)
    }

    // macOS also prevents idle system sleep while it keeps the display on.
    // Show that dependency without persisting an extra choice on the user's behalf.
    public func visibleProtections(lidOn: Bool) -> Set<Kind> {
        lidOn || protections.contains(.display) ? protections.union([.system]) : protections
    }

    public func canToggle(_ kind: Kind, lidOn: Bool) -> Bool {
        if kind == .system && (lidOn || protections.contains(.display)) { return false }
        return visibleProtections(lidOn: lidOn) != [kind]
    }

    public mutating func toggleProtection(_ kind: Kind, lidOn: Bool) {
        guard canToggle(kind, lidOn: lidOn) else { return }
        if protections.contains(kind) {
            // A legacy display-only selection can turn off the screen option
            // without leaving an empty session or disabling every control.
            protections = protections.count == 1 ? [.system] : protections.subtracting([kind])
        } else {
            protections.insert(kind)
        }
    }

    public mutating func normalize() {
        if protections.isEmpty { protections = [.system] }
        threshold = min(95, max(5, threshold))
        presets = Array(Set(presets.filter { (1...10080).contains($0) })).sorted()
        presets = Array(presets.prefix(8))
    }
}

public struct Battery: Equatable, Sendable {
    public let percent: Int
    public let pluggedIn: Bool

    public init?(current: Int, maximum: Int, pluggedIn: Bool) {
        guard maximum > 0, (0...maximum).contains(current) else { return nil }
        self.percent = Int((Double(current) * 100 / Double(maximum)).rounded(.down))
        self.pluggedIn = pluggedIn
    }

    public func shouldStop(_ preferences: Preferences) -> Bool {
        preferences.lowBattery && !pluggedIn && percent < preferences.threshold
    }
}

public struct Session: Codable, Equatable, Sendable {
    public let started: Date
    public let deadline: Date?

    public init?(now: Date, until: Date?) {
        if let until, until <= now { return nil }
        started = now
        deadline = until
    }

    public func expired(at now: Date) -> Bool {
        deadline.map { $0 <= now } ?? false
    }

    public func countdown(at now: Date) -> String {
        guard let deadline else { return "∞" }
        let total = Int(max(0, min(1e12, deadline.timeIntervalSince(now).rounded(.up))))
        let ms = String(format: "%02d:%02d", total / 60 % 60, total % 60)
        return total >= 3600 ? "\(total / 3600):" + ms : ms
    }
}

public protocol AssertionDriver {
    func create(_ kind: Kind) throws -> UInt32
    func release(_ id: UInt32) throws
}

/// The caller serializes updates. A failed release remains tracked for the next cleanup.
public struct Assertions<Driver: AssertionDriver> {
    private let driver: Driver
    public private(set) var held = [Kind: UInt32]()
    public private(set) var created = 0
    public private(set) var released = 0

    public init(_ driver: Driver) { self.driver = driver }

    public mutating func apply(_ wanted: Set<Kind>) throws {
        var failure: Error?
        for kind in Kind.allCases where !wanted.contains(kind) {
            guard let id = held[kind] else { continue }
            do {
                try driver.release(id)
                held[kind] = nil
                released += 1
            } catch { failure = error }
        }
        if let failure { throw failure }
        do {
            for kind in Kind.allCases where wanted.contains(kind) && held[kind] == nil {
                held[kind] = try driver.create(kind)
                created += 1
            }
        } catch {
            // A partial policy must never appear to be fully active.
            try? apply([])
            throw error
        }
    }
}
