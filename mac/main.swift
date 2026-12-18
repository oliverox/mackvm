// MacKVM — menu-bar app that forwards this Mac's keyboard and trackpad to
// Omarchy (mackvmd) when toggled with Ctrl+Option+Cmd+Space.
// Wire protocol: see linux/src/proto.rs. Build: ./build.sh

import Carbon.HIToolbox
import Cocoa
import CryptoKit
import Network
import os

/// Logs publicly, so messages are readable in `log show` instead of `<private>`.
let logger = Logger(subsystem: "com.local.mackvm", category: "mackvm")
func logMsg(_ s: String) { logger.notice("mackvm: \(s, privacy: .public)") }

// MARK: - Config

struct Config {
    var host = "omarchy.local"
    var port: UInt16 = 4799
    var psk = Data()
    var ddcToRemote = ""
    var ddcToLocal = ""
    var forwardMediaKeys = true
    var switchOnConnect = true

    static var path: String { NSHomeDirectory() + "/.config/mackvm/config" }

    static func load() throws -> Config {
        let text = try String(contentsOfFile: path, encoding: .utf8)
        var c = Config()
        for raw in text.components(separatedBy: .newlines) {
            let line = (raw.components(separatedBy: "#").first ?? "").trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq].trimmingCharacters(in: .whitespaces)
            let v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            switch k {
            case "host": c.host = v
            case "port": c.port = UInt16(v) ?? 4799
            case "psk": c.psk = Data(hexString: v) ?? Data()
            case "ddc_to_remote": c.ddcToRemote = v
            case "ddc_to_local": c.ddcToLocal = v
            case "forward_media_keys": c.forwardMediaKeys = (v == "true")
            case "switch_on_connect": c.switchOnConnect = (v == "true")
            default: break
            }
        }
        guard c.psk.count == 32 else {
            throw NSError(domain: "mackvm", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "psk missing or not 64 hex chars in \(path)"])
        }
        return c
    }
}

extension Data {
    init?(hexString s: String) {
        let chars = Array(s.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let b = UInt8(String(bytes: chars[i..<i + 2], encoding: .ascii)!, radix: 16) else { return nil }
            out.append(b)
            i += 2
        }
        self = out
    }
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

// MARK: - Crypto (must match linux/src/proto.rs)

struct Sealer {
    let key: SymmetricKey
    var ctr: UInt64 = 0

    private mutating func nextNonce() -> AES.GCM.Nonce {
        var n = Data(count: 4)
        withUnsafeBytes(of: ctr.bigEndian) { n.append(contentsOf: $0) }
        ctr += 1
        return try! AES.GCM.Nonce(data: n)
    }

    mutating func seal(_ pt: Data) -> Data {
        let box = try! AES.GCM.seal(pt, using: key, nonce: nextNonce())
        return box.ciphertext + box.tag
    }

    mutating func open(_ ct: Data) -> Data? {
        guard ct.count >= 16 else { return nil }
        let n = nextNonce()
        guard let box = try? AES.GCM.SealedBox(nonce: n, ciphertext: Data(ct.prefix(ct.count - 16)),
                                               tag: Data(ct.suffix(16))) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }
}

func deriveKeys(psk: Data, ns: Data, nc: Data) -> (c2s: SymmetricKey, s2c: SymmetricKey) {
    let ikm = SymmetricKey(data: psk)
    let salt = ns + nc
    let c2s = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data("mackvm c2s".utf8), outputByteCount: 32)
    let s2c = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data("mackvm s2c".utf8), outputByteCount: 32)
    return (c2s, s2c)
}

/// Must print exactly what `mackvmd vector` prints on Omarchy.
func selftest() {
    let psk = Data((0..<32).map { UInt8($0) })
    let ns = Data((0..<32).map { UInt8(0x40 + $0) })
    let nc = Data((0..<32).map { UInt8(0x80 + $0) })
    let (c2s, s2c) = deriveKeys(psk: psk, ns: ns, nc: nc)
    var s = Sealer(key: c2s)
    let f0 = s.seal(Data([0]) + Data("hello".utf8))
    let f1 = s.seal(Data([0x01, 0x00, 0x31, 0x01]))
    print("c2s \(c2s.withUnsafeBytes { Data($0) }.hex)")
    print("s2c \(s2c.withUnsafeBytes { Data($0) }.hex)")
    print("f0 \(f0.hex)")
    print("f1 \(f1.hex)")
}

enum Msg {
    static let hello = Data([0x00]) + Data("hello".utf8)
    static let release = Data([0x05])
    static let ping = Data([0x06])
    static func key(_ c: UInt16, _ down: Bool) -> Data { Data([0x01, UInt8(c >> 8), UInt8(c & 0xff), down ? 1 : 0]) }
    static func motion(_ dx: Int32, _ dy: Int32) -> Data { Data([0x02]) + be(dx) + be(dy) }
    static func button(_ b: UInt8, _ down: Bool) -> Data { Data([0x03, b, down ? 1 : 0]) }
    static func scroll(_ v: Int32, _ h: Int32, _ continuous: Bool) -> Data {
        Data([0x04]) + be(v) + be(h) + Data([continuous ? 1 : 0])
    }
    private static func be(_ x: Int32) -> Data {
        let u = UInt32(bitPattern: x)
        return Data([UInt8(u >> 24), UInt8((u >> 16) & 0xff), UInt8((u >> 8) & 0xff), UInt8(u & 0xff)])
    }
}

// MARK: - Network link to mackvmd

final class Link {
    private let cfg: Config
    private let q = DispatchQueue(label: "mackvm.link")
    private var conn: NWConnection?
    private var tx: Sealer?
    private var rx: Sealer?
    private var ready = false
    private var lastPong = Date()
    private var pingTimer: DispatchSourceTimer?
    private var epoch = 0

    /// Main-thread view of the link state.
    private(set) var isReady = false
    var lastError = ""
    var onState: ((Bool) -> Void)?

    init(_ cfg: Config) { self.cfg = cfg }

    func start() { q.async { self.connect() } }

    func reconnect() { q.async { self.fail("reconnect requested", self.epoch, retryAfter: 0.1) } }

    /// Thread-safe; drops the message if not connected.
    func send(_ msg: Data) {
        q.async {
            guard self.ready else { return }
            self.sendFrame(msg, self.epoch)
        }
    }

    private func connect() {
        epoch += 1
        let my = epoch
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        tcp.connectionTimeout = 5
        let c = NWConnection(host: NWEndpoint.Host(cfg.host), port: NWEndpoint.Port(rawValue: cfg.port)!,
                             using: NWParameters(tls: nil, tcp: tcp))
        conn = c
        c.stateUpdateHandler = { [weak self] st in
            guard let self, my == self.epoch else { return }
            switch st {
            case .ready: self.handshake(c, my)
            case .failed(let e): self.fail("connect failed: \(e)", my)
            case .waiting(let e): self.fail("cannot reach \(self.cfg.host): \(e)", my)
            default: break
            }
        }
        c.start(queue: q)
    }

    private func fail(_ why: String, _ my: Int, retryAfter: Double = 2) {
        guard my == epoch else { return }
        logMsg(why)
        epoch += 1
        conn?.cancel()
        conn = nil
        tx = nil
        rx = nil
        ready = false
        pingTimer?.cancel()
        pingTimer = nil
        DispatchQueue.main.async {
            self.lastError = why
            self.isReady = false
            self.onState?(false)
        }
        q.asyncAfter(deadline: .now() + retryAfter) { self.connect() }
    }

    private func recv(_ c: NWConnection, _ n: Int, _ my: Int, _ done: @escaping (Data) -> Void) {
        c.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] data, _, isComplete, err in
            guard let self, my == self.epoch else { return }
            if let err { self.fail("receive: \(err)", my); return }
            guard let data, data.count == n else {
                self.fail(isComplete ? "server closed the connection" : "short read", my)
                return
            }
            done(data)
        }
    }

    private func readFrame(_ c: NWConnection, _ my: Int, _ done: @escaping (Data) -> Void) {
        recv(c, 2, my) { lb in
            let b = [UInt8](lb)
            let len = Int(b[0]) << 8 | Int(b[1])
            self.recv(c, len, my) { ct in
                guard let pt = self.rx?.open(ct) else { self.fail("decrypt failed (psk mismatch?)", my); return }
                done(pt)
            }
        }
    }

    private func sendRaw(_ d: Data, _ my: Int) {
        conn?.send(content: d, completion: .contentProcessed { [weak self] e in
            if let e { self?.fail("send: \(e)", my) }
        })
    }

    private func sendFrame(_ msg: Data, _ my: Int) {
        guard tx != nil else { return }
        let ct = tx!.seal(msg)
        var frame = Data([UInt8(ct.count >> 8), UInt8(ct.count & 0xff)])
        frame.append(ct)
        sendRaw(frame, my)
    }

    private func handshake(_ c: NWConnection, _ my: Int) {
        recv(c, 37, my) { hdr in
            guard hdr.prefix(5) == Data("MKVM1".utf8) else { self.fail("not a mackvmd server", my); return }
            let ns = Data(hdr.suffix(32))
            var ncb = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, 32, &ncb) == errSecSuccess else {
                self.fail("no randomness", my)
                return
            }
            let nc = Data(ncb)
            let keys = deriveKeys(psk: self.cfg.psk, ns: ns, nc: nc)
            self.tx = Sealer(key: keys.c2s)
            self.rx = Sealer(key: keys.s2c)
            self.sendRaw(nc, my)
            self.sendFrame(Msg.hello, my)
            self.readFrame(c, my) { m in
                guard m == Msg.hello else { self.fail("bad hello (psk mismatch?)", my); return }
                self.ready = true
                self.lastPong = Date()
                self.startPings(my)
                DispatchQueue.main.async {
                    self.isReady = true
                    self.lastError = ""
                    self.onState?(true)
                }
                self.readLoop(c, my)
            }
        }
    }

    private func readLoop(_ c: NWConnection, _ my: Int) {
        readFrame(c, my) { m in
            if m == Msg.ping { self.lastPong = Date() }
            self.readLoop(c, my)
        }
    }

    private func startPings(_ my: Int) {
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self, my == self.epoch else { return }
            if Date().timeIntervalSince(self.lastPong) > 3.5 {
                self.fail("ping timeout", my)
            } else {
                self.sendFrame(Msg.ping, my)
            }
        }
        pingTimer = t
        t.resume()
    }
}

// MARK: - Input capture

let ddcQueue = DispatchQueue(label: "mackvm.ddc")

/// Runs `cmd` off the main thread; `done` gets nil on success or a short error, on the main thread.
func runShell(_ cmd: String, _ done: @escaping (String?) -> Void) {
    guard !cmd.isEmpty else { return }
    ddcQueue.async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", cmd]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        var err: String?
        do {
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                let text = String(decoding: data, as: UTF8.self)
                let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
                let line = first.trimmingCharacters(in: .whitespaces)
                err = line.isEmpty ? "exited \(p.terminationStatus)" : String(line.prefix(120))
            }
        } catch {
            err = "cannot run: \(error.localizedDescription)"
        }
        if let err { logMsg("`\(cmd)` failed: \(err)") }
        DispatchQueue.main.async { done(err) }
    }
}

final class Controller {
    let cfg: Config
    let link: Link
    private var tap: CFMachPort?
    private(set) var remote = false
    private var remoteKeys = Set<UInt16>()      // keys Omarchy currently sees as held
    private var remoteButtons = Set<UInt8>()
    private var swallowKeyUps = Set<UInt16>()   // key-ups whose key-down the Mac never saw
    private var swallowButtonUps = Set<UInt8>()
    private var park = CGPoint.zero
    /// Last monitor-switch failure, cleared by the next successful switch.
    private(set) var monitorError = ""
    var onModeChange: (() -> Void)?

    private static let kSpace: UInt16 = 0x31
    private static let kCapsLock: UInt16 = 0x39
    // keycode -> NX_DEVICE*KEYMASK bit, for telling left/right modifier press vs release
    private static let modifierBits: [UInt16: UInt64] = [
        0x3B: 0x01, 0x38: 0x02, 0x3C: 0x04, 0x37: 0x08, 0x36: 0x10, 0x3A: 0x20, 0x3D: 0x40, 0x3E: 0x2000,
    ]

    init(_ cfg: Config, _ link: Link) {
        self.cfg = cfg
        self.link = link
    }

    var tapInstalled: Bool { tap != nil }

    func installTap() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .mouseMoved,
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
        ]
        var mask: CGEventMask = 1 << 14 // NX_SYSDEFINED (media keys)
        for t in types { mask |= CGEventMask(1) << CGEventMask(t.rawValue) }
        guard let t = CGEvent.tapCreate(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                Unmanaged<Controller>.fromOpaque(refcon!).takeUnretainedValue().handle(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        tap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    private func isHotkey(_ f: CGEventFlags) -> Bool {
        f.contains(.maskControl) && f.contains(.maskAlternate) && f.contains(.maskCommand)
    }

    private func buttonIndex(_ type: CGEventType, _ e: CGEvent) -> UInt8 {
        switch type {
        case .leftMouseDown, .leftMouseUp: return 0
        case .rightMouseDown, .rightMouseUp: return 1
        default: return UInt8(clamping: e.getIntegerValueField(.mouseEventButtonNumber))
        }
    }

    // Runs on the main run loop for every input event; must stay fast.
    private func handle(_ type: CGEventType, _ e: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(e)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass

        case .keyDown:
            let code = UInt16(e.getIntegerValueField(.keyboardEventKeycode))
            let rep = e.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if code == Self.kSpace && isHotkey(e.flags) {
                if !rep { toggle() }
                swallowKeyUps.insert(code)
                return nil
            }
            if remote {
                // Omarchy does its own key repeat.
                if !rep, remoteKeys.insert(code).inserted { link.send(Msg.key(code, true)) }
                return nil
            }
            swallowKeyUps.remove(code) // a fresh press means any pending up was lost
            return pass

        case .keyUp:
            let code = UInt16(e.getIntegerValueField(.keyboardEventKeycode))
            if swallowKeyUps.remove(code) != nil { return nil }
            if remote, remoteKeys.remove(code) != nil {
                link.send(Msg.key(code, false))
                return nil
            }
            return pass // released a key that was pressed while local

        case .flagsChanged:
            guard remote else { return pass }
            let code = UInt16(e.getIntegerValueField(.keyboardEventKeycode))
            if code == Self.kCapsLock {
                link.send(Msg.key(code, true)) // mackvmd turns this into a full tap
                return nil
            }
            guard let bit = Self.modifierBits[code] else { return pass } // fn/globe stays on the Mac
            if e.flags.rawValue & bit != 0 {
                if remoteKeys.insert(code).inserted { link.send(Msg.key(code, true)) }
                return nil
            }
            if remoteKeys.remove(code) != nil {
                link.send(Msg.key(code, false))
                return nil
            }
            return pass

        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            guard remote else { return pass }
            let dx = Int32(clamping: e.getIntegerValueField(.mouseEventDeltaX))
            let dy = Int32(clamping: e.getIntegerValueField(.mouseEventDeltaY))
            if dx != 0 || dy != 0 { link.send(Msg.motion(dx, dy)) }
            if e.location != park { CGWarpMouseCursorPosition(park) }
            return nil

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let b = buttonIndex(type, e)
            guard remote else {
                swallowButtonUps.remove(b)
                return pass
            }
            if remoteButtons.insert(b).inserted { link.send(Msg.button(b, true)) }
            return nil

        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let b = buttonIndex(type, e)
            if swallowButtonUps.remove(b) != nil { return nil }
            if remote, remoteButtons.remove(b) != nil {
                link.send(Msg.button(b, false))
                return nil
            }
            return pass

        case .scrollWheel:
            guard remote else { return pass }
            let continuous = e.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            let v, h: Int32
            if continuous {
                v = Int32(clamping: e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
                h = Int32(clamping: e.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
            } else {
                v = Int32(clamping: e.getIntegerValueField(.scrollWheelEventDeltaAxis1))
                h = Int32(clamping: e.getIntegerValueField(.scrollWheelEventDeltaAxis2))
            }
            if v != 0 || h != 0 { link.send(Msg.scroll(v, h, continuous)) }
            return nil

        default:
            if type.rawValue == 14 { return handleSystemDefined(e, pass) }
            return pass
        }
    }

    /// Media/volume/brightness keys arrive as NX_SYSDEFINED subtype 8.
    private func handleSystemDefined(_ e: CGEvent, _ pass: Unmanaged<CGEvent>) -> Unmanaged<CGEvent>? {
        guard remote, cfg.forwardMediaKeys, let ns = NSEvent(cgEvent: e), ns.subtype.rawValue == 8 else { return pass }
        let d1 = ns.data1
        let key = UInt16((d1 & 0xFFFF_0000) >> 16)
        let state = (d1 & 0xFF00) >> 8 // 0xA = down, 0xB = up
        let isRepeat = (d1 & 0x1) != 0
        if !isRepeat { link.send(Msg.key(0x100 + key, state == 0xA)) }
        return nil
    }

    func toggle() {
        if remote { goLocal(switchMonitor: true) } else { goRemote() }
    }

    func goRemote() {
        guard !remote else { return }
        // Without the event tap nothing is captured: going remote would just hide the cursor.
        guard tap != nil, link.isReady else {
            NSSound.beep()
            return
        }
        remote = true
        remoteKeys.removeAll()
        remoteButtons.removeAll()
        park = CGEvent(source: nil)?.location ?? .zero
        CGAssociateMouseAndMouseCursorPosition(0)
        CGDisplayHideCursor(CGMainDisplayID())
        switchMonitor(cfg.ddcToRemote)
        onModeChange?()
    }

    func goLocal(switchMonitor: Bool) {
        guard remote else { return }
        remote = false
        link.send(Msg.release)
        // Keys still physically held go up later; the Mac never saw them go down.
        swallowKeyUps.formUnion(remoteKeys.filter { Self.modifierBits[$0] == nil })
        swallowButtonUps.formUnion(remoteButtons)
        remoteKeys.removeAll()
        remoteButtons.removeAll()
        CGAssociateMouseAndMouseCursorPosition(1)
        CGDisplayShowCursor(CGMainDisplayID())
        if switchMonitor { self.switchMonitor(cfg.ddcToLocal) }
        onModeChange?()
    }

    /// An external display just appeared (e.g. the USB-C cable was plugged in). If the Mac has
    /// the input, bring the monitor to the Mac too, so the screen follows the keyboard.
    func externalDisplayConnected() {
        guard cfg.switchOnConnect, !remote else { return }
        logMsg("external display connected: switching the monitor to the Mac")
        switchMonitor(cfg.ddcToLocal, retries: 1)
    }

    private func switchMonitor(_ cmd: String, retries: Int = 0) {
        runShell(cmd) { [weak self] err in
            guard let self else { return }
            if err != nil, retries > 0 {
                // A display that has only just appeared may not answer DDC yet.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self, !self.remote else { return }
                    self.switchMonitor(cmd, retries: retries - 1)
                }
                return
            }
            self.monitorError = err ?? ""
            self.onModeChange?()
        }
    }
}

// MARK: - Menu bar app

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var ctl: Controller?
    private var link: Link?
    private var cfg: Config?
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let monitorLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let switchItem = NSMenuItem(title: "", action: #selector(toggle), keyEquivalent: "")
    private var configError = ""
    private var promptedForAccess = false

    func applicationDidFinishLaunching(_ n: Notification) {
        // Two copies would both catch the hotkey, so each press would switch twice.
        let me = getpid()
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me }
        if let other = others.first {
            logMsg("MacKVM is already running (pid \(other.processIdentifier)); exiting")
            exit(0) // a clean exit, so launchd doesn't start us again
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusLine.isEnabled = false
        switchItem.target = self
        monitorLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(monitorLine)
        menu.addItem(.separator())
        menu.addItem(switchItem)
        menu.addItem(withTitle: "Reconnect", action: #selector(reconnect), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Edit Config…", action: #selector(editConfig), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Restart MacKVM", action: #selector(restart), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit MacKVM", action: #selector(quit), keyEquivalent: "q").target = self
        item.menu = menu

        do {
            let cfg = try Config.load()
            self.cfg = cfg
            let link = Link(cfg)
            let ctl = Controller(cfg, link)
            link.onState = { [weak self] up in
                if !up { self?.ctl?.goLocal(switchMonitor: true) } // never leave the Mac input-less
                self?.refresh()
            }
            ctl.onModeChange = { [weak self] in self?.refresh() }
            self.link = link
            self.ctl = ctl
            ensureTap()
            watchDisplays()
            link.start()
        } catch {
            configError = error.localizedDescription
        }
        refresh()
    }

    private var displayWork: DispatchWorkItem?

    private func watchDisplays() {
        let me = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback({ display, flags, info in
            guard let info, flags.contains(.addFlag), !flags.contains(.beginConfigurationFlag),
                  CGDisplayIsBuiltin(display) == 0 else { return }
            let app = Unmanaged<App>.fromOpaque(info).takeUnretainedValue()
            DispatchQueue.main.async { app.externalDisplayAdded() }
        }, me)
    }

    /// Debounced: one plug-in can report several displays/changes; give DDC a moment to come up.
    private func externalDisplayAdded() {
        displayWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.ctl?.externalDisplayConnected() }
        displayWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
    }

    private func ensureTap() {
        guard let ctl else { return }
        if ctl.installTap() {
            refresh()
            return
        }
        if !promptedForAccess {
            promptedForAccess = true
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            _ = CGRequestListenEventAccess()
        }
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.ensureTap() }
    }

    private func refresh() {
        let remote = ctl?.remote ?? false
        let up = link?.isReady ?? false
        let img = NSImage(systemSymbolName: remote ? "keyboard.badge.ellipsis" : "keyboard",
                          accessibilityDescription: "MacKVM")
        item.button?.image = img
        let monitorErr = ctl?.monitorError ?? ""
        let warn = !up || !monitorErr.isEmpty
        item.button?.title = (remote ? " Omarchy" : "") + (warn ? " ⚠︎" : "")
        monitorLine.title = "Monitor switch failed: \(monitorErr)"
        monitorLine.isHidden = monitorErr.isEmpty
        if !configError.isEmpty {
            statusLine.title = "Config error: \(configError)"
        } else if !(ctl?.tapInstalled ?? false) {
            statusLine.title = "Needs Accessibility + Input Monitoring permission"
        } else if up {
            let secure = IsSecureEventInputEnabled() ? "  (Secure Input is on: typing stays on the Mac)" : ""
            statusLine.title = "Connected to \(cfg!.host):\(cfg!.port)\(secure)"
        } else {
            let why = link?.lastError ?? ""
            statusLine.title = "Not connected to \(cfg?.host ?? "?")\(why.isEmpty ? "" : ": \(why)")"
        }
        switchItem.title = remote ? "Switch to Mac  (⌃⌥⌘Space)" : "Switch to Omarchy  (⌃⌥⌘Space)"
        switchItem.isEnabled = remote || (up && (ctl?.tapInstalled ?? false))
    }

    func menuWillOpen(_ menu: NSMenu) { refresh() }

    @objc private func toggle() { ctl?.toggle() }
    @objc private func reconnect() { link?.reconnect() }

    @objc private func editConfig() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-t", Config.path]
        try? p.run()
    }

    @objc private func restart() {
        ctl?.goLocal(switchMonitor: false)
        let p = Process()
        if let job = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"], job == "com.local.mackvm" {
            // Started by the login agent: let launchd restart us, so it keeps managing the new copy.
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = ["kickstart", "-k", "gui/\(getuid())/\(job)"]
            try? p.run()
            return
        }
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; open \"\(Bundle.main.bundlePath)\""]
        try? p.run()
        NSApp.terminate(nil)
    }

    @objc private func quit() {
        ctl?.goLocal(switchMonitor: false)
        NSApp.terminate(nil)
    }
}

if CommandLine.arguments.contains("--selftest") {
    selftest()
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
