// Menu bar remote for 2010-2013 Samsung TVs (legacy protocol, TCP port 55000:
// C, D, E and F series with the "Orsay" Smart Hub).
//
// The first time, the TV asks to authorize the remote with a popup. Without
// the physical remote you can reuse an identity the TV already trusts, e.g.
// Home Assistant's (ID "ha.component.samsung", name "HomeAssistant"): set it
// in the settings (gear icon).
//
// Keyboard while the panel is open:
//   arrows = directions, Return = OK, Esc or Backspace = Back (RETURN),
//   H = Smart Hub, T = Tools, I = Info, X = Exit, M = Mute,
//   + / - = volume, PgUp / PgDn = channel, 0-9 = digits.
//
// The UI follows the system language: Italian or English.

import AppKit
import Darwin
import SwiftUI

/// English or Italian text, from the system language.
let italian = Locale.preferredLanguages.first?.hasPrefix("it") ?? false
func tr(_ en: String, _ it: String) -> String { italian ? it : en }

// MARK: - Protocol

final class SamsungLegacy: @unchecked Sendable {
    private let queue = DispatchQueue(label: "samsung.legacy")
    private var fd: Int32 = -1
    private let app = Data("iphone.iapp.samsung".utf8)

    private var host: String { Settings.host }

    /// Drops the connection: the next key reconnects with the new settings.
    func reset() { queue.async { self.close() } }

    private func ser(_ d: Data) -> Data {
        var out = Data([UInt8(d.count & 0xff), UInt8(d.count >> 8)])
        out.append(d)
        return out
    }

    private func b64(_ s: String) -> Data { Data(Data(s.utf8).base64EncodedString().utf8) }

    private func packet(_ type: UInt8, _ payload: Data) -> Data {
        var p = Data([type])
        p.append(ser(app))
        p.append(ser(payload))
        return p
    }

    private func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
    }

    private func readExact(_ n: Int) throws -> Data {
        var buf = [UInt8](repeating: 0, count: n)
        var got = 0
        while got < n {
            let r = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + got, n - got, 0) }
            if r <= 0 { throw RemoteError.message(tr("connection closed by the TV", "connessione chiusa dalla TV")) }
            got += r
        }
        return Data(buf)
    }

    private func connect() throws {
        close()
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard !host.isEmpty else { throw RemoteError.message(tr("set the TV IP address", "imposta l'IP della TV")) }
        guard getaddrinfo(host, "55000", &hints, &res) == 0, let ai = res else {
            throw RemoteError.message(tr("invalid address: ", "indirizzo non valido: ") + host)
        }
        defer { freeaddrinfo(res) }
        let s = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, 0)
        guard s >= 0 else { throw RemoteError.message("socket()") }

        // non-blocking connect with a 3 s timeout
        let flags = fcntl(s, F_GETFL, 0)
        _ = fcntl(s, F_SETFL, flags | O_NONBLOCK)
        if Darwin.connect(s, ai.pointee.ai_addr, ai.pointee.ai_addrlen) != 0 && errno != EINPROGRESS {
            Darwin.close(s)
            throw RemoteError.message(tr("TV not reachable (off?)", "TV non raggiungibile (spenta?)"))
        }
        var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
        var soErr: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        if poll(&pfd, 1, 3000) != 1 || getsockopt(s, SOL_SOCKET, SO_ERROR, &soErr, &len) != 0 || soErr != 0 {
            Darwin.close(s)
            throw RemoteError.message(tr("TV not reachable (off?)", "TV non raggiungibile (spenta?)"))
        }
        _ = fcntl(s, F_SETFL, flags)
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        fd = s

        var auth = Data([0x64, 0x00])
        auth.append(ser(b64(Settings.remoteName)))
        auth.append(ser(b64(Settings.remoteId)))
        auth.append(ser(b64(Settings.remoteName)))
        try write(packet(0x00, auth))

        let hdr = try readExact(3)
        _ = try readExact(Int(hdr[1]) | Int(hdr[2]) << 8)
        let ln = try readExact(2)
        let resp = try readExact(Int(ln[0]) | Int(ln[1]) << 8)
        switch [UInt8](resp) {
        case [0x64, 0x00, 0x01, 0x00]: return
        case [0x64, 0x00, 0x00, 0x00]: close(); throw RemoteError.message(tr("access denied by the TV", "accesso negato dalla TV"))
        case let r where r.starts(with: [0x0a, 0x00]): close(); throw RemoteError.message(tr("confirm the popup on the TV", "conferma il popup sulla TV"))
        default: close(); throw RemoteError.message(tr("unexpected reply from the TV", "risposta inattesa dalla TV"))
        }
    }

    private func write(_ d: Data) throws {
        let r = d.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!, d.count, 0) }
        if r != d.count { throw RemoteError.message(tr("send failed", "invio fallito")) }
    }

    /// Drains the TV replies without blocking.
    private func drain() {
        var buf = [UInt8](repeating: 0, count: 512)
        while buf.withUnsafeMutableBytes({ recv(fd, $0.baseAddress!, 512, MSG_DONTWAIT) }) > 0 {}
    }

    /// One connection stays open; if it drops, reconnect and retry once.
    private func send(_ d: Data) throws {
        for attempt in 0..<2 {
            do {
                if fd < 0 { try connect() }
                drain()
                try write(d)
                return
            } catch {
                close()
                if attempt == 1 { throw error }
            }
        }
    }

    func key(_ k: String, done: @escaping @Sendable (String?) -> Void) {
        queue.async {
            var payload = Data([0x00, 0x00, 0x00])
            payload.append(self.ser(self.b64(k)))
            do { try self.send(self.packet(0x00, payload)); done(nil) } catch { done("\(error)") }
        }
    }

    func text(_ t: String, done: @escaping @Sendable (String?) -> Void) {
        queue.async {
            var payload = Data([0x01, 0x00])
            payload.append(self.ser(self.b64(t)))
            do { try self.send(self.packet(0x01, payload)); done(nil) } catch { done("\(error)") }
        }
    }
}

enum RemoteError: Error, CustomStringConvertible {
    case message(String)
    var description: String { if case .message(let m) = self { return m }; return "" }
}

// MARK: - Settings

enum Settings {
    static let d = UserDefaults.standard
    static var host: String { d.string(forKey: "host") ?? "" }
    static var tvName: String { d.string(forKey: "tvName") ?? tr("Samsung TV", "TV Samsung") }
    static var remoteName: String { d.string(forKey: "remoteName") ?? "TV Remote" }
    static var remoteId: String { d.string(forKey: "remoteId") ?? "tvremote.mac" }
}

// MARK: - TV discovery

struct FoundTV: Identifiable, Hashable, Sendable {
    var ip: String
    var name: String
    var model: String
    var id: String { ip }
}

/// Finds TVs two ways: SSDP (legacy Samsungs announce
/// `RemoteControlReceiver`) and, for networks multicast does not reach
/// (VLANs, repeaters), a probe of port 55000 on every /24 address.
enum Scanner {
    static let st = "urn:samsung.com:device:RemoteControlReceiver:1"

    /// /24 prefixes of the active interfaces, e.g. "192.168.1".
    static func localPrefixes() -> [String] {
        var out: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0 else { return out }
        defer { freeifaddrs(ifap) }
        var p = ifap
        while let i = p {
            defer { p = i.pointee.ifa_next }
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET),
                  (Int32(i.pointee.ifa_flags) & IFF_LOOPBACK) == 0,
                  (Int32(i.pointee.ifa_flags) & IFF_UP) != 0 else { continue }
            let name = String(cString: i.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            if ip.hasPrefix("169.254.") { continue }   // link-local
            let prefix = ip.split(separator: ".").prefix(3).joined(separator: ".")
            if !out.contains(prefix) { out.append(prefix) }
        }
        return out
    }

    /// TCP connect with a short timeout: true if the port answers.
    static func portOpen(_ ip: String, _ port: UInt16, timeoutMs: Int32 = 500) -> Bool {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return false }
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL, 0) | O_NONBLOCK)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if r == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        return poll(&pfd, 1, timeoutMs) == 1
            && getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &len) == 0 && err == 0
    }

    /// M-SEARCH to `target` (multicast or one TV); returns IP -> LOCATION.
    static func ssdp(to target: String, waitMs: Int32) -> [String: String] {
        var found: [String: String] = [:]
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        guard s >= 0 else { return found }
        defer { close(s) }
        var dst = sockaddr_in()
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = UInt16(1900).bigEndian
        inet_pton(AF_INET, target, &dst.sin_addr)
        let msg = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: \(st)\r\n\r\n"
        for _ in 0..<2 {
            _ = msg.withCString { m in
                withUnsafePointer(to: &dst) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(s, m, strlen(m), 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
        let end = Date().addingTimeInterval(Double(waitMs) / 1000)
        var buf = [UInt8](repeating: 0, count: 2048)
        while Date() < end {
            var pfd = pollfd(fd: s, events: Int16(POLLIN), revents: 0)
            let left = Int32(max(1, end.timeIntervalSinceNow * 1000))
            guard poll(&pfd, 1, left) == 1 else { break }
            var from = sockaddr_in()
            var flen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, &buf, buf.count, 0, $0, &flen) }
            }
            guard n > 0 else { continue }
            let text = String(decoding: buf[0..<n], as: UTF8.self)
            guard text.contains(st) else { continue }
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &from.sin_addr, &ipBuf, socklen_t(INET_ADDRSTRLEN))
            let ip = String(cString: ipBuf)
            let location = text.split(separator: "\r\n")
                .first { $0.lowercased().hasPrefix("location:") }
                .map { $0.dropFirst(9).trimmingCharacters(in: .whitespaces) } ?? ""
            found[ip] = location
        }
        return found
    }

    /// Name and model from the TV UPnP description.
    static func describe(_ location: String) -> (String, String) {
        guard let url = URL(string: location),
              let data = try? Data(contentsOf: url, options: .uncached) else { return ("", "") }
        let xml = String(decoding: data, as: UTF8.self)
        func tag(_ t: String) -> String {
            guard let a = xml.range(of: "<\(t)>"), let b = xml.range(of: "</\(t)>", range: a.upperBound..<xml.endIndex)
            else { return "" }
            return String(xml[a.upperBound..<b.lowerBound]).replacingOccurrences(of: "&amp;", with: "&")
        }
        return (tag("friendlyName"), tag("modelName"))
    }

    /// Full search; `extra` = more /24 prefixes typed by the user.
    static func run(extra: [String]) -> [FoundTV] {
        var locations = ssdp(to: "239.255.255.250", waitMs: 2000)
        let prefixes = localPrefixes() + extra.filter { !localPrefixes().contains($0) }
        let lock = NSLock()
        var open: [String] = []
        let ips = prefixes.flatMap { p in (1...254).map { "\(p).\($0)" } }
        let ops = OperationQueue()
        ops.maxConcurrentOperationCount = 64   // blocking probes: more threads than cores
        for ip in ips {
            ops.addOperation { if portOpen(ip, 55000, timeoutMs: 300) { lock.lock(); open.append(ip); lock.unlock() } }
        }
        ops.waitUntilAllOperationsAreFinished()
        // TVs found only via TCP: direct M-SEARCH for name and model
        for ip in open where locations[ip] == nil {
            if let loc = ssdp(to: ip, waitMs: 500)[ip] { locations[ip] = loc } else { locations[ip] = "" }
        }
        return locations.map { ip, loc in
            let (name, model) = loc.isEmpty ? ("", "") : describe(loc)
            return FoundTV(ip: ip, name: name.isEmpty ? tr("Samsung TV", "TV Samsung") : name, model: model)
        }.sorted { $0.ip.compare($1.ip, options: .numeric) == .orderedAscending }
    }
}

// MARK: - State

@MainActor
final class Remote: ObservableObject {
    static let shared = Remote()
    let tv = SamsungLegacy()
    // No @State in the views: the Command Line Tools lack the SwiftUI
    // macros, so all state lives here.
    @Published var text = ""
    @Published var showDigits = false
    @Published var status = tr("Ready", "Pronto")
    @Published var error = false
    @Published var showSettings = Settings.host.isEmpty
    @Published var scanning = false
    @Published var found: [FoundTV] = []
    @Published var scanNote = ""
    @Published var extraNets = Settings.d.string(forKey: "extraNets") ?? "" {
        didSet { Settings.d.set(extraNets, forKey: "extraNets") }
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        found = []
        scanNote = tr("Searching…", "Ricerca in corso…")
        let extra = extraNets.split(whereSeparator: { $0 == "," || $0 == " " })
            .map { $0.split(separator: ".").prefix(3).joined(separator: ".") }
            .filter { $0.split(separator: ".").count == 3 }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Scanner.run(extra: extra)
            Task { @MainActor in
                self.found = result
                self.scanning = false
                self.scanNote = result.isEmpty ? tr("No TV found. If it is on another network, type it above (e.g. 192.168.2).", "Nessuna TV trovata. Se è su un'altra rete, scrivila sopra (es. 192.168.2).") : ""
            }
        }
    }

    func choose(_ tv: FoundTV) {
        host = tv.ip
        tvName = tv.name
        found = []
        scanNote = tr("Selected ", "Scelta ") + tv.ip
    }
    @Published var host = Settings.host { didSet { save("host", host) } }
    @Published var tvName = Settings.tvName { didSet { save("tvName", tvName) } }
    @Published var remoteName = Settings.remoteName { didSet { save("remoteName", remoteName) } }
    @Published var remoteId = Settings.remoteId { didSet { save("remoteId", remoteId) } }

    private func save(_ key: String, _ value: String) {
        Settings.d.set(value.trimmingCharacters(in: .whitespaces), forKey: key)
        tv.reset()
    }

    func press(_ k: String, label: String? = nil) {
        status = "→ " + (label ?? k.replacingOccurrences(of: "KEY_", with: ""))
        error = false
        tv.key(k) { err in
            Task { @MainActor in
                if let err { self.status = err; self.error = true }
            }
        }
    }

    func send(text: String) {
        guard !text.isEmpty else { return }
        status = tr("→ text", "→ testo")
        error = false
        tv.text(text) { err in
            Task { @MainActor in
                if let err { self.status = err; self.error = true }
            }
        }
    }
}

// MARK: - UI

struct KeyButton: View {
    let title: String
    let key: String
    var symbol: String? = nil
    var width: CGFloat = 52
    var height: CGFloat = 34
    var tint: Color = Color.primary.opacity(0.12)

    var body: some View {
        Button { Remote.shared.press(key) } label: {
            Group {
                if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .semibold)) }
                else { Text(title).font(.system(size: 12, weight: .medium)) }
            }
            .frame(width: width, height: height)
            .background(RoundedRectangle(cornerRadius: 8).fill(tint))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(key)
    }
}

struct DPad: View {
    var body: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.10)).frame(width: 136, height: 136)
            VStack(spacing: 0) {
                arrow("chevron.up", "KEY_UP")
                HStack(spacing: 0) {
                    arrow("chevron.left", "KEY_LEFT")
                    Button { Remote.shared.press("KEY_ENTER", label: "OK") } label: {
                        Text("OK").font(.system(size: 14, weight: .bold))
                            .frame(width: 56, height: 56)
                            .background(Circle().fill(Color.primary.opacity(0.22)))
                    }.buttonStyle(.plain)
                    arrow("chevron.right", "KEY_RIGHT")
                }
                arrow("chevron.down", "KEY_DOWN")
            }
        }
    }

    func arrow(_ s: String, _ k: String) -> some View {
        Button { Remote.shared.press(k) } label: {
            Image(systemName: s).font(.system(size: 16, weight: .bold))
                .frame(width: 40, height: 40).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct RemoteView: View {
    @ObservedObject var remote = Remote.shared

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(remote.tvName).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { remote.showSettings.toggle() } label: {
                    Image(systemName: "gearshape").frame(width: 26, height: 26)
                }.buttonStyle(.plain).foregroundStyle(.secondary).help(tr("Settings", "Impostazioni"))
                KeyButton(title: "", key: "KEY_POWEROFF", symbol: "power", width: 30, height: 26,
                          tint: Color.red.opacity(0.35))
            }

            if remote.showSettings {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Button(remote.scanning ? tr("Searching…", "Ricerca…") : tr("Find TVs", "Cerca TV")) { remote.scan() }
                            .disabled(remote.scanning)
                        TextField(tr("other networks, e.g. 192.168.2", "altre reti, es. 192.168.2"), text: $remote.extraNets)
                            .textFieldStyle(.roundedBorder).font(.system(size: 10))
                    }
                    ForEach(remote.found) { tv in
                        Button { remote.choose(tv) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(tv.name).font(.system(size: 11, weight: .medium))
                                    Text(tv.model.isEmpty ? tv.ip : "\(tv.model) · \(tv.ip)")
                                        .font(.system(size: 9)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if tv.ip == remote.host { Image(systemName: "checkmark") }
                            }
                            .padding(5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if !remote.scanNote.isEmpty {
                        Text(remote.scanNote).font(.system(size: 10)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    field(tr("TV IP address", "IP della TV"), $remote.host)
                    field(tr("TV name", "Nome della TV"), $remote.tvName)
                    field(tr("Remote name", "Nome del telecomando"), $remote.remoteName)
                    field(tr("Remote ID", "ID del telecomando"), $remote.remoteId)
                    Text(tr("Name and ID are what the TV authorizes. To reuse Home Assistant: HomeAssistant / ha.component.samsung.", "Nome e ID sono quelli che la TV autorizza. Per riusare Home Assistant: HomeAssistant / ha.component.samsung."))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
            }

            HStack(spacing: 6) {
                KeyButton(title: "Smart Hub", key: "KEY_CONTENTS", width: 74)
                KeyButton(title: "Tools", key: "KEY_TOOLS", width: 52)
                KeyButton(title: "Source", key: "KEY_SOURCE", width: 52)
            }

            DPad()

            HStack(spacing: 6) {
                KeyButton(title: tr("Back", "Indietro"), key: "KEY_RETURN", symbol: "arrow.uturn.backward", width: 58)
                KeyButton(title: "Exit", key: "KEY_EXIT", width: 58)
                KeyButton(title: "Info", key: "KEY_INFO", symbol: "info.circle", width: 58)
            }

            HStack(spacing: 6) {
                KeyButton(title: "A", key: "KEY_RED", width: 40, height: 22, tint: .red.opacity(0.55))
                KeyButton(title: "B", key: "KEY_GREEN", width: 40, height: 22, tint: .green.opacity(0.55))
                KeyButton(title: "C", key: "KEY_YELLOW", width: 40, height: 22, tint: .yellow.opacity(0.55))
                KeyButton(title: "D", key: "KEY_CYAN", width: 40, height: 22, tint: .blue.opacity(0.55))
            }

            HStack(spacing: 14) {
                VStack(spacing: 4) {
                    KeyButton(title: "", key: "KEY_VOLUP", symbol: "plus", width: 44, height: 28)
                    Text("VOL").font(.system(size: 9)).foregroundStyle(.secondary)
                    KeyButton(title: "", key: "KEY_VOLDOWN", symbol: "minus", width: 44, height: 28)
                }
                VStack(spacing: 4) {
                    KeyButton(title: "", key: "KEY_MUTE", symbol: "speaker.slash", width: 44, height: 28)
                    Button { remote.showDigits.toggle() } label: {
                        Text("123").font(.system(size: 11, weight: .medium))
                            .frame(width: 44, height: 28)
                            .background(RoundedRectangle(cornerRadius: 8)
                                .fill(Color.primary.opacity(remote.showDigits ? 0.3 : 0.12)))
                    }.buttonStyle(.plain)
                }
                VStack(spacing: 4) {
                    KeyButton(title: "", key: "KEY_CHUP", symbol: "chevron.up", width: 44, height: 28)
                    Text("CH").font(.system(size: 9)).foregroundStyle(.secondary)
                    KeyButton(title: "", key: "KEY_CHDOWN", symbol: "chevron.down", width: 44, height: 28)
                }
            }

            if remote.showDigits {
                VStack(spacing: 5) {
                    ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["-", "0", "⏎"]], id: \.self) { row in
                        HStack(spacing: 5) {
                            ForEach(row, id: \.self) { d in
                                switch d {
                                case "-": KeyButton(title: "-/--", key: "KEY_PLUS100", width: 52, height: 28)
                                case "⏎": KeyButton(title: "Prev", key: "KEY_PRECH", width: 52, height: 28)
                                default: KeyButton(title: d, key: "KEY_" + d, width: 52, height: 28)
                                }
                            }
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                TextField(tr("Text to send", "Testo da inviare"), text: $remote.text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { remote.send(text: remote.text); remote.text = "" }
                Button(tr("Send", "Invia")) { remote.send(text: remote.text); remote.text = "" }
            }

            HStack(spacing: 4) {
                Circle().fill(remote.error ? Color.red : Color.green).frame(width: 7, height: 7)
                Text(remote.status).font(.system(size: 11)).lineLimit(1)
                Spacer()
                Text(remote.host).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                Button { NSApp.terminate(nil) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(tr("Quit", "Esci"))
            }
        }
        .padding(14)
        .frame(width: 240)
    }

    func field(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
            TextField(title, text: value).textFieldStyle(.roundedBorder).font(.system(size: 11))
        }
    }
}

// MARK: - Keyboard

@MainActor
func keyFromEvent(_ e: NSEvent) -> String? {
    // While typing in a text field, the keyboard stays with the field
    if let r = e.window?.firstResponder, r is NSTextView { return nil }
    switch Int(e.keyCode) {
    case 126: return "KEY_UP"
    case 125: return "KEY_DOWN"
    case 123: return "KEY_LEFT"
    case 124: return "KEY_RIGHT"
    case 36, 76: return "KEY_ENTER"
    case 53, 51: return "KEY_RETURN"
    case 116: return "KEY_CHUP"
    case 121: return "KEY_CHDOWN"
    default: break
    }
    guard let c = e.charactersIgnoringModifiers?.lowercased(), c.count == 1 else { return nil }
    switch c {
    case "h": return "KEY_CONTENTS"
    case "t": return "KEY_TOOLS"
    case "i": return "KEY_INFO"
    case "x": return "KEY_EXIT"
    case "m": return "KEY_MUTE"
    case "+", "=": return "KEY_VOLUP"
    case "-": return "KEY_VOLDOWN"
    case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9": return "KEY_" + c
    default: return nil
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    let popover = NSPopover()

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "tv", accessibilityDescription: tr("TV remote", "Telecomando TV"))
        item.button?.action = #selector(toggle)
        item.button?.target = self
        popover.behavior = .transient
        // The popover takes its height from the content (also when the keypad
        // opens): without this it was shorter and the top got cut off.
        let host = NSHostingController(rootView: RemoteView())
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.contentSize = host.view.fittingSize

        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.popover.isShown, e.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  let k = MainActor.assumeIsolated({ keyFromEvent(e) }) else { return e }
            MainActor.assumeIsolated { Remote.shared.press(k) }
            return nil
        }
    }

    @objc func toggle() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let b = item.button {
            popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            NSApp.activate()
            // focus on no field: the arrows go to the TV
            popover.contentViewController?.view.window?.makeFirstResponder(nil)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
