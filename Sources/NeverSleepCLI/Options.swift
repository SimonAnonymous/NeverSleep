import Foundation
import WakeCore

struct CLIError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Options {
    static let version = "1.0.0"
    static let help = """
    NeverSleep CLI · 别大睡了！
    让 Mac 在无人操作时继续运行。默认允许屏幕熄灭，关闭终端后仍有效。

    neversleep start                     后台运行，直到手动停止
    neversleep start 30m                 运行 30 分钟（也可用 2h 或 90s）
    neversleep start --until 22:30       运行到下一个本地时间 22:30
    neversleep status [--json]           查看命令行版的状态
    neversleep stop                      只停止命令行版

    start 可选项
      --display          保持屏幕常亮，适合演示
      --disk             防止支持的硬盘休眠，适合录音和剪辑
      --lid              合盖后继续运行（实验性）
      --min-battery N    电池供电低于 N% 时停止，默认 20，范围 5–95
      --foreground       在当前终端运行，可按 Ctrl+C 停止

    例如  neversleep start 2h --display
    同时只运行一个 CLI 任务。更换设置前请先停止。不会登录自启。
    合盖前请先退出其他防休眠工具，锁屏并保持通风，切勿装包运行。
    """

    enum Action { case help, version, status, stop, start }
    let action: Action
    var protections: Set<Kind> = [.system]
    var deadline: Date?
    var lid = false
    var threshold = 20
    var foreground = false
    var json = false

    init(_ arguments: [String], now: Date = Date(), calendar: Calendar = .current) throws {
        var args = arguments.makeIterator()
        switch args.next() {
        case nil, "help", "-h", "--help": action = .help
        case "--version", "-V", "version": action = .version
        case "start": action = .start
        case "status": action = .status
        case "stop": action = .stop
        default: throw CLIError("命令无效。用 neversleep --help 查看用法。")
        }
        var seen = Set<String>()
        while let arg = args.next() {
            guard seen.insert(arg).inserted else { throw CLIError("请勿重复指定参数。") }
            if action == .status && arg == "--json" { json = true; continue }
            guard action == .start else { throw CLIError("此命令不接受该参数。") }
            switch arg {
            case "--foreground": foreground = true
            case "--lid": lid = true
            case "--display": protections.insert(.display)
            case "--disk": protections.insert(.disk)
            case "--min-battery":
                guard let raw = args.next(), let value = Int(raw), (5...95).contains(value) else {
                    throw CLIError("--min-battery 需要 5 到 95 的整数。")
                }
                threshold = value
            case "--until":
                guard deadline == nil, let raw = args.next(), raw.count == 5,
                      raw[raw.index(raw.startIndex, offsetBy: 2)] == ":",
                      let hour = Int(raw.prefix(2)), let minute = Int(raw.suffix(2)),
                      (0..<24).contains(hour), (0..<60).contains(minute),
                      raw.allSatisfy({ $0 == ":" || ($0.isASCII && $0.isNumber) }),
                      let target = calendar.nextDate(after: now,
                        matching: DateComponents(hour: hour, minute: minute, second: 0),
                        matchingPolicy: .strict) else {
                    throw CLIError("请用 --until HH:mm 指定结束时间，不能同时指定时长。")
                }
                deadline = target
            default:
                guard deadline == nil, let unit = arg.last,
                      let factor = ["s": 1, "m": 60, "h": 3600][String(unit)],
                      arg.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }),
                      let value = Int(arg.dropLast()), (1...(604800 / factor)).contains(value) else {
                    throw CLIError("参数无效。请指定一个时长，如 30m、2h，最长 7 天。")
                }
                deadline = now.addingTimeInterval(TimeInterval(value * factor))
            }
        }
    }
}
