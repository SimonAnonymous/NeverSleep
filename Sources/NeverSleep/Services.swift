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
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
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

    @MainActor func request() async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return try await center.requestAuthorization(options: [.alert, .sound])
    }

    @MainActor func post(_ title: String) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let content = UNMutableNotificationContent()
        content.title = "NeverSleep"
        content.body = title
        content.sound = .default
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
            if let error { NSLog("Notification: %@", error.localizedDescription) }
        }
    }
}

/// Async, ordered one-byte protocol. Only the helper can open the root domain.
@MainActor
final class LidClient {
    private var child: Process?
    private var input: FileHandle?
    private var initiated = false
    private var inFlight = 0
    private var timeout: Task<Void, Never>?
    var onReply: ((LidStatus) -> Void)?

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
            while let byte = try? reader.read(upToCount: 1)?.first {
                await self?.receive(byte)
            }
            await self?.receive(LidStatus.disconnected.rawValue)
        }
    }

    func send(_ command: LidCommand) {
        do {
            if child == nil { try launch() }
            guard let input else { throw CocoaError(.fileWriteUnknown) }
            try input.write(contentsOf: Data([command.rawValue]))
            inFlight += 1
            timeout?.cancel()
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                self?.finish()
                self?.onReply?(.disconnected)
            }
        } catch {
            finish()
            onReply?(.disconnected)
        }
    }

    private func receive(_ reply: UInt8) {
        guard input != nil else { return }
        if reply == LidStatus.disconnected.rawValue {
            finish()
            onReply?(.disconnected)
            return
        }
        inFlight -= 1
        if inFlight == 0 {
            timeout?.cancel()
            onReply?(LidStatus(rawValue: reply) ?? .disconnected)
        }
    }

    func finish() {
        timeout?.cancel()
        try? input?.close()
        input = nil
    }
}
