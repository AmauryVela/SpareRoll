import AppKit
import Foundation
import Network
import SwiftUI
import SystemConfiguration

// A network share keeps the connection it was mounted over (Wi-Fi) even after a faster one (Ethernet) can reach the same server.
// This notices that and offers to mount the share again. Nothing here names an interface: the kinds come from the system.

let offerFasterLinkKey = "offerFasterLink"

enum LinkKind: Equatable, Sendable { case wired, wifi, other }

/// Offer only when the route to the server now leaves from another address than the open connection's, and that route is wired
/// while the connection is not. Unknown addresses (no connection found, no route) never offer.
func shouldOfferFasterLink(connectionIP: String?, routeIP: String?, connectionKind: LinkKind, routeKind: LinkKind) -> Bool {
    guard let connectionIP, let routeIP, connectionIP != routeIP else { return false }
    return routeKind == .wired && connectionKind != .wired
}

/// The ESTABLISHED TCP connection from `netstat -an -p tcp` to one of `remoteIPs` on `port`: (local IP, remote IP).
/// Limit: IPv4 only (netstat prints addresses as "a.b.c.d.port"); IPv6-only servers get no offer, upgrade if one shows up.
func establishedConnection(netstat: String, remoteIPs: Set<String>, port: Int) -> (local: String, remote: String)? {
    func split(_ s: String) -> (ip: String, port: Int)? {
        guard let dot = s.lastIndex(of: "."), let p = Int(s[s.index(after: dot)...]) else { return nil }
        return (String(s[..<dot]), p)
    }
    for line in netstat.split(separator: "\n") {
        let c = line.split(separator: " ", omittingEmptySubsequences: true)
        guard c.count >= 6, c[0].hasPrefix("tcp4"), c[5] == "ESTABLISHED",
              let l = split(String(c[3])), let r = split(String(c[4])), r.port == port, remoteIPs.contains(r.ip) else { continue }
        return (l.ip, r.ip)
    }
    return nil
}

struct LinkProbe: Sendable {
    var host: String
    var volume: URL
    var offer: Bool
}

private func resolveIPv4(_ host: String) -> [String] {
    var hints = addrinfo(); hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM
    var res: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return [] }
    defer { freeaddrinfo(first) }
    var out: [String] = []
    for p in sequence(first: first, next: { $0.pointee.ai_next }) {
        p.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { out.append(ipString($0.pointee.sin_addr)) }
    }
    return out
}

private func ipString(_ a: in_addr) -> String {
    var a = a
    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
    inet_ntop(AF_INET, &a, &buf, socklen_t(buf.count))
    return String(cString: buf)
}

/// The local address the kernel would use to reach `ip` now. A connected UDP socket sends nothing.
private func routeLocalIP(to ip: String, port: Int) -> String? {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); addr.sin_family = sa_family_t(AF_INET); addr.sin_port = in_port_t(port).bigEndian
    guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return nil }
    let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    guard ok == 0 else { return nil }
    var local = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let got = withUnsafeMutablePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
    return got == 0 ? ipString(local.sin_addr) : nil
}

private func interfaceKind(ofIP ip: String?) -> LinkKind {
    guard let ip else { return .other }
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return .other }
    defer { freeifaddrs(first) }
    var bsd: String?
    for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
        guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
        let mine = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { ipString($0.pointee.sin_addr) }
        if mine == ip { bsd = String(cString: p.pointee.ifa_name) }
    }
    guard let bsd, let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
          let nic = all.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == bsd }),
          let type = SCNetworkInterfaceGetInterfaceType(nic) else { return .other }
    if type == kSCNetworkInterfaceTypeEthernet { return .wired }
    return type == kSCNetworkInterfaceTypeIEEE80211 ? .wifi : .other
}

private func netstatTCP() -> String? {
    #if APP_STORE
    return nil  // no process calls in the sandbox; the route lookup in currentLinkKind still answers
    #else
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
    p.arguments = ["-an", "-p", "tcp"]
    let pipe = Pipe()
    p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
    #endif
}

/// The mounted SMB/AFP share at `root` and its open connection, if one is found. Nil when the destination isn't such a share.
private func shareConnection(root: String) -> (volume: URL, host: String, port: Int, conn: (local: String, remote: String)?)? {
    let v = try? URL(fileURLWithPath: root).resourceValues(forKeys: [.volumeURLKey, .volumeURLForRemountingKey])
    guard let volume = v?.volume, let share = v?.volumeURLForRemounting, !share.isFileURL, let host = share.host,
          let port = ["smb": 445, "afp": 548][share.scheme ?? ""] else { return nil }
    let ips = Set(resolveIPv4(host))
    let conn = ips.isEmpty ? nil : netstatTCP().flatMap { establishedConnection(netstat: $0, remoteIPs: ips, port: port) }
    return (volume, host, port, conn)
}

/// Blocking (name lookup, netstat): call off the main thread. Nil when the destination isn't a mounted SMB/AFP share or nothing
/// could be read.
func probeFasterLink(root: String) -> LinkProbe? {
    guard let s = shareConnection(root: root), let conn = s.conn else { return nil }
    let route = routeLocalIP(to: conn.remote, port: s.port)
    return LinkProbe(host: s.host, volume: s.volume, offer: shouldOfferFasterLink(
        connectionIP: conn.local, routeIP: route, connectionKind: interfaceKind(ofIP: conn.local), routeKind: interfaceKind(ofIP: route)))
}

/// How the destination is connected. Nil: not a network share (a local disk). `.other`: a share whose link couldn't be told.
/// Blocking, like `probeFasterLink`.
func currentLinkKind(root: String) -> LinkKind? {
    // netstat run from the app lists no TCP sockets (the system hides them from non-system processes), so without a connection
    // fall back to the route the kernel would use to the server now.
    shareConnection(root: root).map { s in
        interfaceKind(ofIP: s.conn?.local ?? resolveIPv4(s.host).first.flatMap { routeLocalIP(to: $0, port: s.port) })
    }
}

enum DestinationIcon: Equatable { case disk, wifi, ethernet, network }

/// Which icon the status bar shows for a connected destination (nil link = local disk).
func destinationIcon(link: LinkKind?) -> DestinationIcon {
    switch link {
    case nil: .disk
    case .wifi?: .wifi
    case .wired?: .ethernet
    case .other?: .network
    }
}

/// The drive with a small badge below it for how a network share is connected.
struct DestinationIconView: View {
    let icon: DestinationIcon
    var body: some View {
        switch icon {
        case .disk: Image(systemName: "externaldrive.fill")
        case .network: Image(systemName: "externaldrive.connected.to.line.below.fill")
        case .wifi: Image(systemName: "externaldrive.fill").overlay(alignment: .bottom) {
            Image(systemName: "wifi").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.accentColor).offset(y: 6)
        }
        case .ethernet: Image(systemName: "externaldrive.fill").overlay(alignment: .bottom) {
            // The macOS Ethernet glyph <···>
            HStack(spacing: 0) { Image(systemName: "chevron.left"); Image(systemName: "ellipsis"); Image(systemName: "chevron.right") }
                .font(.system(size: 6, weight: .bold)).foregroundStyle(Color.accentColor).offset(y: 6)
        }
        }
    }
}

private func unmountShare(_ volume: URL) async -> Bool {
    await withCheckedContinuation { c in
        // No force: a share still in use refuses, and then nothing has changed.
        FileManager.default.unmountVolume(at: volume, options: [.withoutUI]) { c.resume(returning: $0 == nil) }
    }
}

#if !APP_STORE
extension Store {
    var offersFasterLink: Bool { UserDefaults.standard.object(forKey: offerFasterLinkKey) as? Bool ?? true }

    /// Checks every 60 s and on every network change; a change also lifts a "Not Now".
    func startFasterLinkWatch() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                self?.fasterLinkAsked = false
                try? await Task.sleep(for: .seconds(3))  // routes settle a moment after the interface comes up
                await self?.checkFasterLink()
            }
        }
        monitor.start(queue: .global())
        Task { while true { try? await Task.sleep(for: .seconds(60)); await checkFasterLink() } }
    }

    private var shareInUseElsewhere: Bool { syncing || verifying || comparing || copying || trashing }

    func checkFasterLink() async {
        guard offersFasterLink, !fasterLinkAsked, !fasterLinkChecking, !linkSwitching, switchResume == nil, ssdConnected, !shareInUseElsewhere else { return }
        fasterLinkChecking = true
        defer { fasterLinkChecking = false }
        let root = exportRoot.path
        guard let probe = await offMain(timeout: 15, fallback: nil as LinkProbe?, { probeFasterLink(root: root) }), probe.offer else { return }
        fasterLinkAsked = true
        let share = probe.volume.lastPathComponent
        let alert = NSAlert()
        alert.messageText = String(localized: "A wired connection to \(probe.host) is available. Switch to it?")
        alert.informativeText = String(localized: "The queue pauses, \(share) is mounted again over the faster connection, then it continues.")
        alert.addButton(withTitle: String(localized: "Switch"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        await switchToFasterLink(probe)
    }

    private func wait(timeout: TimeInterval, until done: () -> Bool) async -> Bool {
        let end = Date.now.addingTimeInterval(timeout)
        while !done() {
            if Date.now > end { return false }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return true
    }

    func finishLinkSwitch(_ s: (export: Bool, replace: Bool)) {
        switchResume = nil
        pauseReason = nil
        if s.export { resume() }
        if s.replace { resumeReplace() }
    }

    /// Pause, wait for quiet, unmount, mount again, check, resume. A failure before the unmount puts everything back; a failure after
    /// it leaves the work paused and `switchResume` set, so the share is mounted again by the 10-second check (the same path as a
    /// dropped share) and the work resumes by itself.
    func switchToFasterLink(_ probe: LinkProbe) async {
        guard !shareInUseElsewhere else {
            status = String(localized: "Wait until the current task finishes, then switch to the faster connection.")
            fasterLinkAsked = false
            return
        }
        let was = (export: exporting && !paused, replace: replacing && !replacePaused)
        linkSwitching = true
        defer { linkSwitching = false }
        if was.export { pause() }
        if was.replace { pauseReplace() }
        status = String(localized: "Switching to the faster connection…")
        // Quiet means no export writing and Replace held (or finished): nothing is in flight on the share.
        guard await wait(timeout: 180, until: { !exporting && (!replacing || replaceHeld) }) else {
            finishLinkSwitch(was)
            status = String(localized: "Couldn't switch to the faster connection: the work in progress didn't pause in time. Nothing changed.")
            return
        }
        switchResume = was
        guard await unmountShare(probe.volume) else {
            finishLinkSwitch(was)
            status = String(localized: "Couldn't switch to the faster connection: \(probe.volume.lastPathComponent) is still in use. Nothing changed.")
            return
        }
        let key = "shareURL." + destinationName(exportRoot.path)
        let mounted = await mountShare(UserDefaults.standard.string(forKey: key) ?? "")
        await refreshSSD()
        guard mounted, ssdConnected else {
            let name = probe.volume.lastPathComponent
            pauseReason = .backupLocationLost(name)
            status = String(localized: "\(name) couldn't be mounted again. Paused: it keeps trying and continues when the share is back.")
            return
        }
        let root = exportRoot.path
        let now = await offMain(timeout: 15, fallback: nil as LinkProbe?, { probeFasterLink(root: root) })
        finishLinkSwitch(was)
        status = now?.offer == false ? String(localized: "Switched to the faster connection.")
                                     : String(localized: "Mounted again, but the connection didn't change. It won't ask again until the network changes.")
    }
}
#endif
