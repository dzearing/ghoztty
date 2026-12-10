import Darwin
import Foundation

/// A blocking client for the IPC socket, for tests that run a real
/// `IPCServer` on a socket of their own.
enum IPCTestClient {
    /// A unix socket path short enough for `sockaddr_un` (104 bytes), which
    /// `NSTemporaryDirectory()` is not.
    static func socketPath() -> String {
        "/tmp/gz-ipc-test-\(getpid())-\(UInt32.random(in: 0..<UInt32.max)).sock"
    }

    static func connect(_ path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        withUnsafeMutablePointer(to: &addr.sun_path) { sunPath in
            sunPath.withMemoryRebound(to: CChar.self, capacity: bytes.count) { dest in
                for i in 0..<bytes.count { dest[i] = bytes[i] }
            }
        }
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    static func waitUntilListening(_ path: String) async -> Bool {
        for _ in 0..<100 {
            if let fd = connect(path) {
                Darwin.close(fd)
                return true
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    /// Send one request and read its response, giving up after `timeout`.
    /// Blocking, so call it off the main thread: handlers answer from main.
    static func request(_ path: String, _ json: String, timeout: Int) -> [String: Any]? {
        guard let fd = connect(path) else { return nil }
        defer { Darwin.close(fd) }
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let payload = Array(json.utf8)
        var length = UInt32(payload.count).bigEndian
        guard withUnsafeBytes(of: &length, { send(fd, $0.baseAddress!, 4, 0) }) == 4,
              send(fd, payload, payload.count, 0) == payload.count else { return nil }

        var header = [UInt8](repeating: 0, count: 4)
        guard recv(fd, &header, 4, MSG_WAITALL) == 4 else { return nil }
        let size = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
        var body = [UInt8](repeating: 0, count: size)
        guard recv(fd, &body, size, MSG_WAITALL) == size else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any]
    }

    static func requestOffMain(_ path: String, _ json: String, timeout: Int) async -> [String: Any]? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: request(path, json, timeout: timeout))
            }
        }
    }

    /// Send one request and read its response. `IPCRequest` JSON from an
    /// action and its arguments.
    static func command(_ path: String, _ action: String, _ arguments: [String], timeout: Int = 10) async -> [String: Any]? {
        let body = (try? JSONSerialization.data(withJSONObject: ["action": action, "arguments": arguments]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return await requestOffMain(path, body, timeout: timeout)
    }
}
