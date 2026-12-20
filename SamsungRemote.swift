// Telecomando da barra dei menu per TV Samsung 2010-2013 (protocollo legacy,
// porta 55000: serie C, D, E e F con Smart Hub "Orsay").
//
// La prima volta la TV chiede di autorizzare il telecomando con un popup.
// Senza telecomando fisico si può riusare un'identità già autorizzata, per
// esempio quella di Home Assistant (ID "ha.component.samsung", nome
// "HomeAssistant"): si imposta nelle impostazioni (icona ingranaggio).
//
// Tastiera con il pannello aperto:
//   frecce = direzioni, Invio = OK, Esc o Backspace = Indietro (RETURN),
//   H = Smart Hub, T = Tools, I = Info, X = Exit, M = Muto,
//   + / - = volume, PagSu / PagGiù = canale, 0-9 = cifre.

import AppKit
import Darwin
import SwiftUI

// MARK: - Protocollo

final class SamsungLegacy: @unchecked Sendable {
    private let queue = DispatchQueue(label: "samsung.legacy")
    private var fd: Int32 = -1
    private let app = Data("iphone.iapp.samsung".utf8)

    private var host: String { Settings.host }

    /// Chiude la connessione: la prossima riparte con le impostazioni nuove.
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
            if r <= 0 { throw RemoteError.message("connessione chiusa dalla TV") }
            got += r
        }
        return Data(buf)
    }

    private func connect() throws {
        close()
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard !host.isEmpty else { throw RemoteError.message("imposta l'IP della TV") }
        guard getaddrinfo(host, "55000", &hints, &res) == 0, let ai = res else {
            throw RemoteError.message("indirizzo non valido: \(host)")
        }
        defer { freeaddrinfo(res) }
        let s = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, 0)
        guard s >= 0 else { throw RemoteError.message("socket non creato") }

        // connect non bloccante con timeout di 3 s
        let flags = fcntl(s, F_GETFL, 0)
        _ = fcntl(s, F_SETFL, flags | O_NONBLOCK)
        if Darwin.connect(s, ai.pointee.ai_addr, ai.pointee.ai_addrlen) != 0 && errno != EINPROGRESS {
            Darwin.close(s)
            throw RemoteError.message("TV non raggiungibile (spenta?)")
        }
        var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
        var soErr: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        if poll(&pfd, 1, 3000) != 1 || getsockopt(s, SOL_SOCKET, SO_ERROR, &soErr, &len) != 0 || soErr != 0 {
            Darwin.close(s)
            throw RemoteError.message("TV non raggiungibile (spenta?)")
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
        case [0x64, 0x00, 0x00, 0x00]: close(); throw RemoteError.message("accesso negato dalla TV")
        case let r where r.starts(with: [0x0a, 0x00]): close(); throw RemoteError.message("conferma il popup sulla TV")
        default: close(); throw RemoteError.message("risposta inattesa dalla TV")
        }
    }

    private func write(_ d: Data) throws {
        let r = d.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!, d.count, 0) }
        if r != d.count { throw RemoteError.message("invio fallito") }
    }

    /// Svuota le risposte della TV senza bloccare.
    private func drain() {
        var buf = [UInt8](repeating: 0, count: 512)
        while buf.withUnsafeMutableBytes({ recv(fd, $0.baseAddress!, 512, MSG_DONTWAIT) }) > 0 {}
    }

    /// Una connessione resta aperta; se cade si riapre e si ritenta una volta.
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

// MARK: - Impostazioni

enum Settings {
    static let d = UserDefaults.standard
    static var host: String { d.string(forKey: "host") ?? "" }
    static var tvName: String { d.string(forKey: "tvName") ?? "TV Samsung" }
    static var remoteName: String { d.string(forKey: "remoteName") ?? "TV Remote" }
    static var remoteId: String { d.string(forKey: "remoteId") ?? "tvremote.mac" }
}

// MARK: - Stato

@MainActor
final class Remote: ObservableObject {
    static let shared = Remote()
    let tv = SamsungLegacy()
    // Niente @State nella vista: con i soli Command Line Tools mancano le
    // macro di SwiftUI, quindi tutto lo stato sta qui.
    @Published var text = ""
    @Published var showDigits = false
    @Published var status = "Pronto"
    @Published var error = false
    @Published var showSettings = Settings.host.isEmpty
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
        status = "→ testo"
        error = false
        tv.text(text) { err in
            Task { @MainActor in
                if let err { self.status = err; self.error = true }
            }
        }
    }
}

// MARK: - Interfaccia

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
                }.buttonStyle(.plain).foregroundStyle(.secondary).help("Impostazioni")
                KeyButton(title: "", key: "KEY_POWEROFF", symbol: "power", width: 30, height: 26,
                          tint: Color.red.opacity(0.35))
            }

            if remote.showSettings {
                VStack(alignment: .leading, spacing: 5) {
                    field("IP della TV", $remote.host)
                    field("Nome della TV", $remote.tvName)
                    field("Nome del telecomando", $remote.remoteName)
                    field("ID del telecomando", $remote.remoteId)
                    Text("Nome e ID sono quelli che la TV autorizza. Per riusare Home Assistant: HomeAssistant / ha.component.samsung.")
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
                KeyButton(title: "Indietro", key: "KEY_RETURN", symbol: "arrow.uturn.backward", width: 58)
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
                TextField("Testo da inviare", text: $remote.text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { remote.send(text: remote.text); remote.text = "" }
                Button("Invia") { remote.send(text: remote.text); remote.text = "" }
            }

            HStack(spacing: 4) {
                Circle().fill(remote.error ? Color.red : Color.green).frame(width: 7, height: 7)
                Text(remote.status).font(.system(size: 11)).lineLimit(1)
                Spacer()
                Text(remote.host).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                Button { NSApp.terminate(nil) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Esci")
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

// MARK: - Tastiera

@MainActor
func keyFromEvent(_ e: NSEvent) -> String? {
    // Se si sta scrivendo in un campo di testo, la tastiera resta al campo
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
        item.button?.image = NSImage(systemSymbolName: "tv", accessibilityDescription: "Telecomando TV")
        item.button?.action = #selector(toggle)
        item.button?.target = self
        popover.behavior = .transient
        // Il popover prende l'altezza dal contenuto (anche quando si apre il
        // tastierino): senza, restava più basso e la parte alta finiva tagliata.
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
            // focus a nessun campo: le frecce vanno alla TV
            popover.contentViewController?.view.window?.makeFirstResponder(nil)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
