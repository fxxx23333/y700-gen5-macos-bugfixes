import Foundation
import CoreGraphics
import ApplicationServices

// Ultra-low-latency UDP gesture receiver using native CoreDockSendNotification + CGEventPost.

@_silgen_name("CoreDockSendNotification")
func CoreDockSendNotification(_ notification: CFString, _ unknown: UnsafeMutableRawPointer?) -> Int32

enum Action {
    case dock(CFString)
    case keyCombo(keyCode: CGKeyCode, flags: CGEventFlags)
    case openApp(String)
}

let actions: [String: Action] = [
    "mission_control": .dock("com.apple.expose.awake" as CFString),
    "app_expose":      .dock("com.apple.expose.front.awake" as CFString),
    "show_desktop":    .dock("com.apple.showdesktop.awake" as CFString),
    "launchpad":       .dock("com.apple.launchpad.toggle" as CFString),
    "space_left":      .keyCombo(keyCode: 123, flags: [.maskControl, .maskSecondaryFn]), // Ctrl + Left
    "space_right":     .keyCombo(keyCode: 124, flags: [.maskControl, .maskSecondaryFn]), // Ctrl + Right
    "zoom_in":         .keyCombo(keyCode: 24,  flags: .maskCommand),                      // Cmd + =
    "zoom_out":        .keyCombo(keyCode: 27,  flags: .maskCommand)                       // Cmd + -
]

let eventSource = CGEventSource(stateID: .hidSystemState)

func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
    guard let keyDown = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: true),
          let keyUp = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: false) else {
        fputs("[ERR] failed to create CGEvent for keyCode \(keyCode)\n", stderr)
        return
    }
    if !flags.isEmpty {
        keyDown.flags = flags
        keyUp.flags = flags
    }
    keyDown.post(tap: .cghidEventTap)
    keyUp.post(tap: .cghidEventTap)
}

func nowSeconds() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000.0
}

var port: UInt16 = 24801
var args = CommandLine.arguments.dropFirst()
while let arg = args.popFirst() {
    if arg == "--port", let v = args.popFirst(), let p = UInt16(v) {
        port = p
    }
}

let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
guard sock >= 0 else {
    fputs("Error: socket failed\n", stderr)
    exit(1)
}
var reuse: Int32 = 1
setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

var addr = sockaddr_in()
addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
addr.sin_family = sa_family_t(AF_INET)
addr.sin_port = port.bigEndian
addr.sin_addr.s_addr = INADDR_ANY.bigEndian

let bindResult = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
}
guard bindResult == 0 else {
    fputs("Error: bind failed on port \(port)\n", stderr)
    exit(1)
}

print("Native gesture_receiver listening on 0.0.0.0:\(port) (CoreDock + CGEvent, AXTrusted=\(AXIsProcessTrusted()))")
fflush(stdout)

var buf = [UInt8](repeating: 0, count: 256)
var lastTs: [String: Double] = [:]

while true {
    var srcAddr = sockaddr_storage()
    var srcLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let n = withUnsafeMutablePointer(to: &srcAddr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            recvfrom(sock, &buf, buf.count, 0, $0, &srcLen)
        }
    }
    guard n > 0 else { continue }
    guard let msg = String(bytes: buf[0..<n], encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !msg.isEmpty else { continue }

    if msg == "ping" {
        let pong = Array("pong".utf8)
        withUnsafePointer(to: &srcAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = sendto(sock, pong, pong.count, 0, $0, srcLen)
            }
        }
        continue
    }

    let ts = nowSeconds()
    if let prev = lastTs[msg], ts - prev < 0.20 { continue }
    lastTs[msg] = ts

    let t0 = nowSeconds()
    if let action = actions[msg] {
        switch action {
        case let .dock(notif):
            _ = CoreDockSendNotification(notif, nil)
        case let .keyCombo(keyCode, flags):
            postKeyCombo(keyCode: keyCode, flags: flags)
        case let .openApp(path):
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-a", path]
            try? proc.run()
        }
        let us = Int((nowSeconds() - t0) * 1_000_000)
        print("[EXEC] \(msg) (\(us) µs)")
        fflush(stdout)
    } else {
        print("[WARN] unknown: \(msg)")
        fflush(stdout)
    }
}
