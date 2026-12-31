import Darwin
import Foundation

/// The kernel supplies the user's private temporary directory. A stale socket
/// is harmless: only a worker holding the CLI lock can replace it. No PID kills.
enum Channel {
    static var name: String {
        #if DEBUG
        if ProcessInfo.processInfo.environment["NEVERSLEEP_TEST_LID"] == "simulated" { return "neversleep-test" }
        #endif
        return "neversleep-cli"
    }

    static func path() throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let size = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard size > 1, size <= buffer.count else { throw CLIError("无法读取用户临时目录。") }
        let folder = String(decoding: buffer.prefix(size - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return URL(fileURLWithPath: folder).appendingPathComponent(name + ".sock").path
    }

    static func open(_ path: String, server: Bool) throws -> Int32? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { throw CLIError("通信路径过长。") }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CLIError("无法建立本机通信。") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let result = withUnsafePointer(to: &addr) { address in
            address.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                let length = socklen_t(MemoryLayout<sockaddr_un>.size)
                return server ? Darwin.bind(fd, pointer, length) : Darwin.connect(fd, pointer, length)
            }
        }
        guard result == 0 else {
            let reason = errno
            close(fd)
            if !server && (reason == ENOENT || reason == ECONNREFUSED) { return nil }
            throw CLIError("无法连接本机服务（错误码 \(reason)）。")
        }
        if server {
            guard chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
                close(fd); unlink(path)
                throw CLIError("无法启动本机服务。")
            }
        } else if !isOwner(fd) {
            close(fd)
            throw CLIError("服务所属用户不匹配。")
        }
        return fd
    }

    static func isOwner(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }

    static func readable(_ fd: Int32, timeout: Int32) throws -> Bool {
        var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&item, 1, timeout)
        if ready < 0 && errno == EINTR { return false }
        guard ready >= 0 else { throw CLIError("通信中断。") }
        return ready > 0
    }

    /// Each reply is bounded and terminated by closing its private writer.
    static func read(_ fd: Int32, timeout: TimeInterval, count: Int? = nil) throws -> Data {
        guard (1...2048).contains(count ?? 1) else { throw CLIError("无效的消息长度。") }
        let end = ProcessInfo.processInfo.systemUptime + timeout
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 2048)
        while data.count < 8192 {
            let left = end - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { throw CLIError("等待服务响应超时。") }
            guard try readable(fd, timeout: Int32(ceil(left * 1000))) else { continue }
            let n = Darwin.read(fd, &bytes, count.map { $0 - data.count } ?? bytes.count)
            if n < 0 && errno == EINTR { continue }
            if n == 0 && count == nil { return data }
            guard n > 0 else { throw CLIError("服务已断开。") }
            data.append(contentsOf: bytes.prefix(n))
            if count == data.count { return data }
        }
        throw CLIError("无效的服务响应。")
    }
}
