import AppKit
import IOKit.ps
import ServiceManagement
import UserNotifications
import WakeCore

@MainActor
final class BatteryMonitor: NSObject {
    private var source: CFRunLoopSource?
    private var fallback: Timer?
    private var pending: Task<Void, Never>?
    private var changed: ((PowerSource) -> Void)?
    private var last: PowerSource?

    func start(_ changed: @escaping (PowerSource) -> Void) {
        stop()
        self.changed = changed
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.schedule() }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        let timer = Timer(timeInterval: 60, target: self, selector: #selector(sample), userInfo: nil, repeats: true)
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        fallback = timer
        sample()
    }

    private func schedule() {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            // Coalesce IOPS bursts while reacting promptly to an unplug.
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            self?.pending = nil
            self?.sample()
        }
    }

    @objc func sample() {
        guard let changed else { return }
        let value = PowerSource.read()
        if value != last {
            last = value
            changed(value)
        }
    }

    func stop() {
        pending?.cancel()
        pending = nil
        if let source { CFRunLoopSourceInvalidate(source) }
        source = nil
        fallback?.invalidate()
        fallback = nil
        changed = nil
        last = nil
    }
}

final class Notices: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    @MainActor static func permission() async -> NoticePermission {
        let state = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        switch state {
        case .authorized, .provisional: return .allowed
        case .denied: return .blocked
        case .notDetermined: return .unknown
        @unknown default: return .unavailable
        }
    }

    // Called from the foreground settings window following a user action.
    @MainActor static func request() async -> NoticePermission {
        let prior = await permission()
        guard prior == .unknown else { return prior }
        guard NSApp.isActive else { return .unavailable }
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            let error = error as NSError
            NSLog("通知授权未完成，域 %@，代码 %ld", error.domain, error.code)
        }
        let actual = await permission()
        return actual == .unknown ? .unavailable : actual
    }

    @MainActor func post(_ title: String) async -> NoticePermission {
        let state = await Self.permission()
        guard state == .allowed else { return state }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let content = UNMutableNotificationContent()
        content.title = "NeverSleep"
        content.body = title
        content.sound = .default
        do {
            try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            return .allowed
        } catch {
            let error = error as NSError
            NSLog("通知投递未完成，域 %@，代码 %ld", error.domain, error.code)
            return .unavailable
        }
    }
}

/// Async, ordered command and receipt protocol. Only the helper can open the root domain.
@MainActor
final class LidClient {
    private var child: Process?
    private var input: FileHandle?
    private var initiated = false
    private var retryUsed = false
    var retryAvailable: Bool { initiated && !retryUsed && input == nil }

    // One user-initiated retry after the previous process has actually gone.
    // A periodic renewal must never launch a helper or reopen a connection.
    func prepareManualRetry() -> Bool {
        guard retryAvailable, child?.isRunning != true else { return false }
        retryUsed = true
        child = nil
        initiated = false
        return true
    }
    private var replies = LidReplies()
    var waiting: Bool { replies.waiting }
    private var timeout: Task<Void, Never>?
    var onReply: ((LidCommand?, LidReceipt) -> Void)?

    private func launch() throws {
        guard !initiated, let executable = Bundle.main.executableURL else { throw CocoaError(.executableNotLoadable) }
        initiated = true
        let task = Process()
        let commands = Pipe()
        let results = Pipe()
        task.executableURL = executable.deletingLastPathComponent().appendingPathComponent("LidGuard")
        task.arguments = ["--pipe"]
        #if DEBUG
        if CommandLine.arguments.contains("--check-ui") { task.arguments = ["--simulated-lid"] }
        #endif
        task.standardInput = commands
        task.standardOutput = results
        try task.run()
        child = task
        input = commands.fileHandleForWriting
        let reader = results.fileHandleForReading
        Task.detached { [weak self] in
            var bytes: [UInt8] = []
            while let data = try? reader.read(upToCount: LidReceipt.length - bytes.count), !data.isEmpty {
                bytes.append(contentsOf: data)
                guard bytes.count == LidReceipt.length else { continue }
                guard let reply = LidReceipt(bytes: bytes) else { break }
                await self?.receive(reply, from: task)
                bytes.removeAll(keepingCapacity: true)
            }
            await self?.receive(LidReceipt(.disconnected), from: task)
        }
    }

    func send(_ command: LidCommand) {
        do {
            if child == nil {
                guard command != .renew else { throw CocoaError(.executableNotLoadable) }
                try launch()
            }
            guard let input else { throw CocoaError(.fileWriteUnknown) }
            try input.write(contentsOf: Data([command.rawValue]))
            replies.sent(command)
            timeout?.cancel()
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                self?.finish()
                self?.onReply?(nil, LidReceipt(.disconnected))
            }
        } catch {
            finish()
            onReply?(nil, LidReceipt(.disconnected))
        }
    }

    private func receive(_ reply: LidReceipt, from sender: Process) {
        guard sender === child, input != nil else { return }
        if reply.status == .disconnected {
            finish()
            onReply?(nil, LidReceipt(.disconnected))
            return
        }
        guard let command = replies.acknowledged() else { return }
        timeout?.cancel()
        onReply?(command, reply)
    }

    func finish() {
        replies = LidReplies()
        timeout?.cancel()
        try? input?.close()
        input = nil
    }
}
