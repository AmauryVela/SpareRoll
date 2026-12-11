#if !APP_STORE
import AppKit

/// Local control channel for the MCP server: a Unix socket next to the DB, 0600, same-user peers only.
/// One JSON line per connection: {"cmd":"pause"|"resume"|"status"}. Nothing else is accepted, and unlike a URL scheme
/// no web page or other app can reach it.
enum ControlCommand: String { case pause, resume, status }

/// Pure request parsing (tested): a line of JSON in, a command or a message for the client out.
func parseControlCommand(_ line: Data) -> Result<ControlCommand, ControlError> {
    guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return .failure(ControlError("bad JSON")) }
    guard let cmd = obj["cmd"] as? String, let c = ControlCommand(rawValue: cmd) else { return .failure(ControlError("unknown cmd")) }
    return .success(c)
}

struct ControlError: Error { let message: String; init(_ m: String) { message = m } }

let controlSocketURL = dbURL.deletingLastPathComponent().appendingPathComponent("control.sock")

let mcpEnabledKey = "mcpEnabled"

/// Listens only while Settings → Advanced → "Allow MCP server" is on (off by default).
final class ControlSocket {
    typealias Handler = @Sendable (ControlCommand) async -> (paused: Bool, queueLength: Int)
    private let path: String
    private let handler: Handler
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "control-socket", qos: .utility)

    init(path: String = controlSocketURL.path, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [self] _ in setEnabled(false) }
    }

    /// Idempotent: starts or stops listening. Main thread only. Failures are logged and the app carries on without the socket.
    func setEnabled(_ on: Bool) {
        if !on {
            if source != nil { source?.cancel(); source = nil; unlink(path) }  // the cancel handler closes the fd
            return
        }
        guard source == nil else { return }
        var addr = sockaddr_un()
        let bytes = Array(path.utf8)
        // sun_path is 104 bytes on macOS
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { NSLog("ControlSocket: path too long (\(bytes.count) bytes), not listening"); return }
        unlink(path)  // stale file from a previous run
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard fd >= 0, bound == 0, chmod(path, 0o600) == 0, listen(fd, 4) == 0 else {
            NSLog("ControlSocket: cannot listen at \(path): \(String(cString: strerror(errno)))")
            if fd >= 0 { close(fd); unlink(path) }
            return
        }
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [handler] in
            let client = accept(fd, nil, nil)
            if client >= 0 { Self.serve(client, handler) }
        }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }

    /// Handled one at a time: the commands are instant, and a stuck client only holds the queue for the 2 s read timeout.
    private static func serve(_ client: Int32, _ handler: @escaping Handler) {
        defer { close(client) }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { return }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var line = Data(), buf = [UInt8](repeating: 0, count: 1024)
        while line.count < 4096, !line.contains(10) {
            let n = read(client, &buf, buf.count)
            if n <= 0 { break }
            line.append(buf, count: n)
        }
        var reply: [String: Any]
        switch parseControlCommand(line.prefix(while: { $0 != 10 })) {
        case .failure(let e): reply = ["ok": false, "error": e.message]
        case .success(let cmd):
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var state: (paused: Bool, queueLength: Int) = (false, 0)
            Task { state = await handler(cmd); done.signal() }
            reply = done.wait(timeout: .now() + 5) == .success ? ["ok": true, "paused": state.paused, "queue_length": state.queueLength] : ["ok": false, "error": "app busy"]
        }
        let out = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
        _ = (out + [10]).withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
    }
}
#endif
