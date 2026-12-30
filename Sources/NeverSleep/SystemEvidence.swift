import Foundation
import WakeCore

enum SystemEvidence {
    static func summary(_ interval: DateInterval) -> String {
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let start = time.string(from: interval.start)
        let end = time.string(from: interval.end)
        let title = "系统记录  \(start.suffix(8)) – \(end.suffix(8))"
        guard start != end else { return "时间窗口过短，请稍后再核对。" }
        let log = Process()
        let output = Pipe()
        log.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        log.arguments = ["show", "--style", "compact", "--start", start, "--end", end,
                         "--predicate", """
            (process == "powerd" AND (eventMessage CONTAINS "EvaluateClamshell. Disable" OR
             eventMessage CONTAINS "Received kIOMessageSystemWillSleep" OR
             eventMessage CONTAINS "Entering Sleep state due to 'Clamshell Sleep'" OR
             eventMessage CONTAINS "Entering DarkWake state due to 'Clamshell Sleep'")) OR
            (process == "kernel" AND eventMessage CONTAINS "PMRD: dark wake entry") OR
            (process == "loginwindow" AND (eventMessage CONTAINS "shouldSleepWhenClosed=" OR
             eventMessage CONTAINS "logoutType:2 - Restart, subLogoutType:1 - SoftwareUpdate"))
            """]
        log.standardInput = FileHandle.nullDevice
        log.standardOutput = output
        log.standardError = FileHandle.nullDevice
        let error = title + "\n系统记录不可用，无法判断保护是否被覆盖。"
        do { try log.run() } catch { return title + "\n系统记录读取失败，请稍后重试。" }
        let timeout = DispatchWorkItem { if log.isRunning { log.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        defer { timeout.cancel() }
        var data = Data()
        let reader = output.fileHandleForReading
        while let part = try? reader.read(upToCount: 32768), !part.isEmpty {
            if data.count + part.count > 2_000_000 {
                try? reader.close()
                if log.isRunning { log.terminate() }
                return title + "\n事件过多，未完成核对。"
            }
            data.append(part)
        }
        log.waitUntilExit()
        guard log.terminationStatus == 0 else { return error }
        let items = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { LidEvidence(String($0)) }
        guard !items.isEmpty else { return title + "\n未读到匹配的系统事件，不能据此判断合盖成功。" }
        // Collapse repetitive alternations, retaining the last policy change
        // before each lid or sleep event. A clear does not prove causation.
        var highlights: [LidEvidence] = []
        var lastPolicy: LidEvidence?
        for item in items {
            if item.kind == .cleared || item.kind == .applied { lastPolicy = item; continue }
            if let lastPolicy { highlights.append(lastPolicy) }
            lastPolicy = nil
            if highlights.last?.kind != item.kind { highlights.append(item) }
        }
        if let lastPolicy { highlights.append(lastPolicy) }
        let lines = highlights.suffix(12).reversed().map { "\($0.timestamp.suffix(12))  \($0.kind.rawValue)" }
        return ([title + " · 同类策略变更只列最后一条"] + lines).joined(separator: "\n")
    }
}
