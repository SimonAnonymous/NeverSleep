import Foundation

/// Only keep recognized power events. Never retain or forward raw system log lines.
public struct LidEvidence: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case cleared = "powerd 撤销合盖保护"
        case applied = "powerd 设置合盖保护"
        case closedAllow = "合盖时系统允许继续运行"
        case closedSleep = "合盖时系统判定应休眠"
        case opened = "开盖"
        case willSleep = "系统准备睡眠"
        case slept = "系统因合盖进入睡眠"
        case darkWake = "系统进入后台唤醒（DarkWake）"
        case updateRestart = "系统更新请求重启"
    }

    public let timestamp: String
    public let kind: Kind

    public init?(_ line: String) {
        let prefix = String(line.prefix(23))
        guard prefix.count == 23,
              zip(prefix, "0000-00-00 00:00:00.000").allSatisfy({ value, pattern in
                  pattern == "0" ? value.isASCII && value.isNumber : value == pattern
              }) else { return nil }
        timestamp = prefix
        if line.contains(" powerd[") {
            if line.contains("EvaluateClamshell. Disable"), let marker = line.range(of: "Disable") {
                let raw = line[marker.upperBound...].drop(while: { $0 == ":" || $0.isWhitespace })
                guard let key = raw.split(whereSeparator: { $0.isWhitespace }).first else { return nil }
                switch key {
                case "0": kind = .cleared
                case "1": kind = .applied
                default: return nil
                }
            } else if line.contains("Received kIOMessageSystemWillSleep") { kind = .willSleep }
            else if line.contains("Entering Sleep state due to 'Clamshell Sleep'") { kind = .slept }
            else if line.contains("Entering DarkWake state due to 'Clamshell Sleep'") { kind = .darkWake }
            else { return nil }
        } else if line.contains(" kernel[") && line.contains("PMRD: dark wake entry") {
            kind = .darkWake
        } else if line.contains(" loginwindow[") && line.contains("logoutType:2 - Restart, subLogoutType:1 - SoftwareUpdate") {
            kind = .updateRestart
        } else if line.contains(" loginwindow[") && line.contains("shouldSleepWhenClosed=") {
            if line.contains("closed=1, shouldSleepWhenClosed=0") { kind = .closedAllow }
            else if line.contains("closed=1, shouldSleepWhenClosed=1") { kind = .closedSleep }
            else if line.contains("closed=0,") { kind = .opened }
            else { return nil }
        } else { return nil }
    }
}

extension LidHistory {
    /// Query only a bounded interval of this session, centered on a detected
    /// failure if present, even after the user has moved on to other work.
    public func evidenceWindow(at now: Date) -> DateInterval? {
        guard let started else { return nil }
        let limit = min(now, ended ?? now)
        let end = min(limit, sleepTime?.addingTimeInterval(10) ?? openAt?.addingTimeInterval(2) ?? limit)
        let start = max(started, end.addingTimeInterval(-300))
        guard end > start else { return nil }
        return DateInterval(start: start, end: end)
    }
}
