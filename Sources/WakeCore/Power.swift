import Foundation
import IOKit.ps
import IOKit.pwr_mgt

public struct SystemDriver: AssertionDriver {
    private let reason: String
    public init(reason: String = "NeverSleep active session") { self.reason = reason }

    public func create(_ kind: Kind) throws -> UInt32 {
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kind.rawValue as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString, &id)
        guard result == kIOReturnSuccess, id != 0 else {
            throw Failure(operation: kind.rawValue, code: result)
        }
        return id
    }

    public func release(_ id: UInt32) throws {
        let result = IOPMAssertionRelease(id)
        guard result == kIOReturnSuccess else {
            throw Failure(operation: "IOPMAssertionRelease", code: result)
        }
    }

    private struct Failure: LocalizedError {
        let operation: String
        let code: IOReturn
        var errorDescription: String? { operation + String(format: " (0x%08x)", code) }
    }
}

public enum PowerSource: Sendable, Equatable {
    case unknown, noBattery, battery(Battery)

    public static func read() -> Self {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue()
        else { return .unknown }
        for source in list as NSArray {
            guard let item = IOPSGetPowerSourceDescription(snapshot, source as CFTypeRef)?
                .takeUnretainedValue() as? [String: Any] else { return .unknown }
            guard item[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            guard let current = item[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = item[kIOPSMaxCapacityKey] as? Int,
                  let state = item[kIOPSPowerSourceStateKey] as? String,
                  [kIOPSACPowerValue, kIOPSBatteryPowerValue].contains(state),
                  let battery = Battery(current: current, maximum: maximum, pluggedIn: state == kIOPSACPowerValue)
            else { return .unknown }
            return .battery(battery)
        }
        return .noBattery
    }
}

public enum Health {
    // A conservative application policy, not a universal kernel limit.
    public static let caution = 900

    public static func parseCount(_ text: String) -> Int? {
        let fields = text.split(separator: "=").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard fields.count == 2, fields[0] == "RootDomainUserClient",
              let count = Int(fields[1]), count >= 0 else { return nil }
        return count
    }

    public static func clientCount() -> Int? {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/ioclasscount")
        task.arguments = ["RootDomainUserClient"]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: timeout)
        defer { timeout.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        return parseCount(String(decoding: data, as: UTF8.self))
    }
}
