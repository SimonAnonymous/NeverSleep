import Darwin
import Foundation
import LidService

func command(stop: Bool) throws -> Report {
    guard let fd = try Channel.open(Channel.path(), server: false) else { return Report(running: false) }
    defer { close(fd) }
    try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: Data([stop ? 1 : 0]))
    return try Report.decode(Channel.read(fd, timeout: 6))
}

func start(_ args: [String]) throws {
    let task = Process()
    let reply = Pipe()
    task.executableURL = Bundle.main.executableURL
    task.currentDirectoryURL = URL(fileURLWithPath: "/")
    task.arguments = ["--worker"] + args
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = reply
    task.standardError = FileHandle.nullDevice
    try task.run()
    let result = try Report.decode(Channel.read(reply.fileHandleForReading.fileDescriptor, timeout: 10))
    try result.show()
    print("停止命令  neversleep stop")
}

signal(SIGPIPE, SIG_IGN)
let args = Array(CommandLine.arguments.dropFirst())
if args.first == "--pipe" { exit(runLidHelper()) }
#if DEBUG
if args.first == "--simulated-lid" { exit(runLidHelper()) }
#endif
let background = args.first == "--worker"
do {
    let options = try Options(background ? Array(args.dropFirst()) : args)
    if background {
        guard options.action == .start && !options.foreground && isatty(STDOUT_FILENO) == 0 else { exit(2) }
        signal(SIGHUP, SIG_IGN)
        _ = setsid()
        try Worker(options).run(background: true)
    } else {
        switch options.action {
        case .help: print(Options.help)
        case .version: print("NeverSleep CLI \(Options.version)")
        case .status: try command(stop: false).show(json: options.json)
        case .stop:
            let reply = try command(stop: true)
            if let message = reply.error { throw CLIError(message) }
            print("命令行版已停止。")
        case .start:
            if options.foreground { try Worker(options).run(background: false) }
            else { try start(args) }
        }
    }
} catch {
    if background {
        if let reply = try? Report(running: false, error: error.localizedDescription).encode() {
            try? FileHandle.standardOutput.write(contentsOf: reply)
        }
    } else {
        let text = "NeverSleep：\(error.localizedDescription)\n"
        try? FileHandle.standardError.write(contentsOf: Data(text.utf8))
    }
    exit(1)
}
