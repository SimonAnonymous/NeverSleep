import Darwin
import Foundation
import WakeCore

struct Report: Codable {
    let running: Bool
    var pid: Int32?
    var startedAt: Date?
    var endsAt: Date?
    var display = false
    var disk = false
    var lid = false
    var renewals = 0
    var minimumBattery: Int?
    var batteryPercent: Int?
    var pluggedIn: Bool?
    var error: String?

    func encode() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }

    func show(json: Bool = false) throws {
        if json { print(String(decoding: try encode(), as: UTF8.self)) }
        if let error { throw CLIError(error) }
        guard !json else { return }
        guard running else { print("命令行版未运行。"); return }
        let end = endsAt.map { "结束于 " + $0.formatted(date: .numeric, time: .standard) } ?? "直到手动停止"
        print("命令行版运行中 · " + end)
        print("电脑保持运行 · \(display ? "屏幕常亮" : "允许自动熄屏")\(disk ? " · 防止硬盘休眠" : "")")
        if lid { print("合盖运行已开启（实验性）· 请锁屏并保持通风，切勿装包。") }
        if let batteryPercent, let minimumBattery {
            print("剩余电量 \(batteryPercent)% · 使用电池且低于 \(minimumBattery)% 时停止")
        }
    }
}

/// Only a lid session starts a second copy. Its stdin pipe closes even if
/// the worker crashes, so the helper can withdraw its own power request.
private final class LidPipe {
    private let task = Process()
    private let commands = Pipe()
    private let results = Pipe()

    init() throws {
        task.executableURL = Bundle.main.executableURL
        task.arguments = ["--pipe"]
        #if DEBUG
        if ProcessInfo.processInfo.environment["NEVERSLEEP_TEST_LID"] == "simulated" {
            task.arguments = ["--simulated-lid"]
        }
        #endif
        task.standardInput = commands
        task.standardOutput = results
        task.standardError = FileHandle.nullDevice
        try task.run()
    }

    func send(_ command: LidCommand) throws {
        try commands.fileHandleForWriting.write(contentsOf: Data([command.rawValue]))
        let data = try Channel.read(results.fileHandleForReading.fileDescriptor, timeout: 4, count: LidReceipt.length)
        guard let reply = LidReceipt(bytes: Array(data)) else { throw CLIError("合盖助手返回无效数据。") }
        if command == .stop {
            guard reply.status == .off else { throw CLIError("撤销合盖请求失败，请保持开盖。") }
        } else if !reply.status.enabled || reply.code != 0 {
            throw CLIError("无法启用或维持合盖运行，请保持开盖并检查电源管理状态。")
        }
    }

    func close() {
        try? commands.fileHandleForWriting.close()
        try? results.fileHandleForReading.close()
    }
    deinit { close() }
}

final class Worker {
    private var assertions = Assertions(SystemDriver(reason: "NeverSleep CLI"))
    private var helper: LidPipe?
    private let config: Options
    private var report: Report
    private var cutoff = Preferences()
    private let interrupt = Pipe()
    private var signals: [DispatchSourceSignal] = []
    private var lock: Int32 = -1
    private var listener: Int32 = -1
    private var path = ""

    init(_ config: Options) {
        self.config = config
        cutoff.threshold = config.threshold
        report = Report(running: true, pid: getpid(), startedAt: Date(), endsAt: config.deadline,
                        display: config.protections.contains(.display), disk: config.protections.contains(.disk),
                        lid: config.lid, minimumBattery: config.threshold)
    }

    private func checkPower() throws {
        switch PowerSource.read() {
        case .battery(let battery):
            report.batteryPercent = battery.percent
            report.pluggedIn = battery.pluggedIn
            if battery.shouldStop(cutoff) { throw CLIError("电量低于 \(config.threshold)%，已停止。") }
        case .unknown: throw CLIError("暂时无法读取电量，已停止以保护电池。")
        case .noBattery: break
        }
    }

    func run(background: Bool) throws {
        guard let file = Storage.lock(Channel.name + ".lock") else {
            throw CLIError("已有命令行任务或无法加锁。请用 neversleep status 查看。")
        }
        lock = file
        defer { try? finish() }
        path = try Channel.path()
        unlink(path)
        try checkPower()
        if config.lid {
            do {
                helper = try LidPipe()
                try helper?.send(.takeOver)
            } catch {
                throw CLIError("未能开启合盖运行，命令行任务未启动。请先退出菜单栏版，并检查设备是否支持合盖。")
            }
        }
        try assertions.apply(config.protections)
        if let end = config.deadline, end <= Date() { throw CLIError("任务已到期。") }
        guard let fd = try Channel.open(path, server: true) else { throw CLIError("服务启动失败。") }
        listener = fd
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            let writer = interrupt.fileHandleForWriting
            source.setEventHandler { try? writer.write(contentsOf: Data([1])) }
            signals.append(source)
            source.resume()
        }
        if background {
            try FileHandle.standardOutput.write(contentsOf: report.encode())
            try FileHandle.standardOutput.close()
        } else {
            try report.show()
            print("按 Ctrl+C 停止。")
        }
        try listenForCommands()
    }

    private func listenForCommands() throws {
        var nextPower = ProcessInfo.processInfo.systemUptime + 15
        var nextLid = ProcessInfo.processInfo.systemUptime + LidMaintenance.interval
        while true {
            let now = ProcessInfo.processInfo.systemUptime
            let remaining = config.deadline?.timeIntervalSinceNow ?? .infinity
            if remaining <= 0 { break }
            if now >= nextPower {
                try checkPower()
                nextPower = now + 15
            }
            if let helper, now >= nextLid {
                try helper.send(.renew)
                report.renewals += 1
                nextLid = now + LidMaintenance.interval
            }
            let delay = min(remaining, nextPower - now, helper == nil ? .infinity : nextLid - now)
            var items = [pollfd(fd: listener, events: Int16(POLLIN), revents: 0),
                         pollfd(fd: interrupt.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)]
            let result = poll(&items, 2, Int32(ceil(max(0, delay) * 1000)))
            if result < 0 && errno == EINTR { continue }
            guard result >= 0 else { throw CLIError("本机服务中断。") }
            if items[1].revents != 0 { break }
            if result == 0 { continue }
            let peer = accept(listener, nil, nil)
            guard peer >= 0 else { continue }
            defer { close(peer) }
            guard Channel.isOwner(peer),
                  let byte = try? Channel.read(peer, timeout: 0.25, count: 1).first else { continue }
            let client = FileHandle(fileDescriptor: peer, closeOnDealloc: false)
            if byte == 1 {
                do {
                    try finish()
                    try client.write(contentsOf: Report(running: false).encode())
                } catch {
                    try? client.write(contentsOf: Report(running: false, error: error.localizedDescription).encode())
                }
                return
            }
            if byte == 0 { try? client.write(contentsOf: report.encode()) }
        }
        try finish()
    }

    private func finish() throws {
        guard lock >= 0 else { return }
        defer {
            if listener >= 0 { close(listener); unlink(path); listener = -1 }
            for source in signals { source.cancel() }
            close(lock)
            lock = -1
        }
        var failure: Error?
        if let helper {
            do { try helper.send(.stop) } catch { failure = error }
            helper.close()
            self.helper = nil
        }
        try assertions.apply([])
        if let failure { throw failure }
    }
}
