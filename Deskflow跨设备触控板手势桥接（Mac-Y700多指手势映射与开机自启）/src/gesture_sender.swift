import Foundation
import CoreGraphics

// MARK: - Private MultitouchSupport.framework bindings

struct MTPoint {
    var x: Float
    var y: Float
}

struct MTVector {
    var position: MTPoint
    var velocity: MTPoint
}

struct MTTouch {
    var frame: Int32
    var timestamp: Double
    var pathIndex: Int32
    var state: Int32
    var fingerID: Int32
    var handID: Int32
    var normalizedVector: MTVector
    var zTotal: Float
    var field9: Int32
    var angle: Float
    var majorAxis: Float
    var minorAxis: Float
    var absoluteVector: MTVector
    var field14: Int32
    var field15: Int32
    var zDensity: Float
}

typealias MTDeviceRef = UnsafeMutableRawPointer
typealias MTFrameCallbackFunction = @convention(c) (
    MTDeviceRef?,
    UnsafeMutableRawPointer?,
    Int32,
    Double,
    Int32
) -> Int32

@_silgen_name("MTDeviceCreateList")
func MTDeviceCreateList() -> Unmanaged<CFArray>?

@_silgen_name("MTRegisterContactFrameCallback")
func MTRegisterContactFrameCallback(_ device: MTDeviceRef?, _ callback: MTFrameCallbackFunction)

@_silgen_name("MTDeviceStart")
func MTDeviceStart(_ device: MTDeviceRef?, _ mode: Int32)

@_silgen_name("MTDeviceStop")
func MTDeviceStop(_ device: MTDeviceRef?)

@_silgen_name("CGCursorIsVisible")
func CGCursorIsVisible() -> Int32

// MARK: - UDP Sender

final class UDPSender {
    private let sock: Int32
    private var addr: sockaddr_in

    init?(host: String, port: UInt16) {
        sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else {
            fputs("Error: failed to create UDP socket\n", stderr)
            return nil
        }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard host.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else {
            fputs("Error: invalid IPv4 address \(host)\n", stderr)
            close(sock)
            return nil
        }
        self.addr = addr
    }

    deinit {
        close(sock)
    }

    func send(_ message: String) {
        guard let data = message.data(using: .utf8) else { return }
        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress else { return }
            withUnsafePointer(to: &addr) { addrPtr in
                addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    _ = sendto(sock, ptr, rawBuf.count, 0, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}

// MARK: - Gesture Detector State

struct Config {
    var targetHost = "192.168.0.102"
    var targetPort: UInt16 = 24801
    var swipeThreshold: Float = 0.09
    var pinchThreshold: Float = 0.08
    var cooldown: Double = 0.32
    var minFingers: Int = 3
    var onlyWhenRemote: Bool = true
    var edgeOnly: Bool = false
    var verbose: Bool = false
}

final class GestureState {
    var active = false
    var maxFingers = 0
    var startCentroid = MTPoint(x: 0, y: 0)
    var lastCentroid = MTPoint(x: 0, y: 0)
    var startSpread: Float = 0
    var lastSpread: Float = 0
    var firedInCurrentGesture = false
    var lastFireTime: Double = 0
}

var gConfig = Config()
var gState = GestureState()
var gSender: UDPSender?

func nowSeconds() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000.0
}

func isPointerOnTablet() -> (ok: Bool, reason: String) {
    let cursorVisible = CGCursorIsVisible() != 0
    let loc = CGEvent(source: nil)?.location ?? .zero

    if gConfig.edgeOnly {
        let onEdge = loc.x <= 4
        return (onEdge, "edge cursor.x=\(Int(loc.x)) visible=\(cursorVisible)")
    }

    if gConfig.onlyWhenRemote {
        // When Deskflow controls the tablet (client), it warps/pins the macOS server cursor
        // to either the screen edge or the exact center of the main display.
        // Note: CGCursorIsVisible() can stay true across processes on modern macOS.
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        let nearLeftEdge = loc.x <= 4
        let nearCenter = abs(loc.x - mainBounds.midX) <= 3 && abs(loc.y - mainBounds.midY) <= 3
        if !cursorVisible || nearLeftEdge || nearCenter {
            return (true, "remote visible=\(cursorVisible) x=\(Int(loc.x)) y=\(Int(loc.y)) center=\(nearCenter)")
        }
        return (false, "local visible=\(cursorVisible) x=\(Int(loc.x)) y=\(Int(loc.y)) mid=(\(Int(mainBounds.midX)),\(Int(mainBounds.midY)))")
    }

    return (true, "always")
}

func emit(_ gesture: String, detail: String) {
    let ts = nowSeconds()
    guard ts - gState.lastFireTime >= gConfig.cooldown else { return }
    gState.lastFireTime = ts
    gState.firedInCurrentGesture = true

    let check = isPointerOnTablet()
    if !check.ok {
        if gConfig.verbose {
            print("[SKIP] \(gesture) (\(detail)) [\(check.reason)]")
            fflush(stdout)
        }
        return
    }

    print("[SEND] \(gesture)  (\(detail)) [\(check.reason)]")
    fflush(stdout)
    gSender?.send(gesture)
}

func computeStats(_ touches: UnsafeMutablePointer<MTTouch>, count: Int) -> (centroid: MTPoint, spread: Float) {
    var sx: Float = 0
    var sy: Float = 0
    for i in 0..<count {
        sx += touches[i].normalizedVector.position.x
        sy += touches[i].normalizedVector.position.y
    }
    let cx = sx / Float(count)
    let cy = sy / Float(count)
    var distSum: Float = 0
    for i in 0..<count {
        let dx = touches[i].normalizedVector.position.x - cx
        let dy = touches[i].normalizedVector.position.y - cy
        distSum += sqrtf(dx * dx + dy * dy)
    }
    return (MTPoint(x: cx, y: cy), distSum / Float(count))
}

let frameCallback: MTFrameCallbackFunction = { _, rawData, numFingers, _, _ in
    let n = Int(numFingers)
    guard let rawData = rawData else { return 0 }
    let data = rawData.assumingMemoryBound(to: MTTouch.self)

    // Filter to fingers actually touching (states 3=starting, 4=active, 5=lifting)
    // For simplicity, use numFingers directly when >= 1 and valid position.
    if n >= gConfig.minFingers {
        let (centroid, spread) = computeStats(data, count: n)
        if !gState.active {
            gState.active = true
            gState.maxFingers = n
            gState.startCentroid = centroid
            gState.lastCentroid = centroid
            gState.startSpread = spread
            gState.lastSpread = spread
            gState.firedInCurrentGesture = false
        } else {
            if n > gState.maxFingers {
                // Re-anchor when additional finger lands (e.g. 3rd/4th finger arrives a frame later)
                gState.maxFingers = n
                gState.startCentroid = centroid
                gState.startSpread = spread
            }
            gState.lastCentroid = centroid
            gState.lastSpread = spread

            if !gState.firedInCurrentGesture && gState.maxFingers >= gConfig.minFingers {
                let dx = centroid.x - gState.startCentroid.x
                let dy = centroid.y - gState.startCentroid.y
                let dSpread = spread - gState.startSpread

                if gState.maxFingers >= 4 && fabsf(dSpread) >= gConfig.pinchThreshold && fabsf(dx) < gConfig.swipeThreshold && fabsf(dy) < gConfig.swipeThreshold {
                    if dSpread < 0 {
                        emit("launchpad", detail: "\(gState.maxFingers)f pinch-in dSpread=\(String(format: "%.3f", dSpread))")
                    } else {
                        emit("show_desktop", detail: "\(gState.maxFingers)f pinch-out dSpread=\(String(format: "%.3f", dSpread))")
                    }
                } else if fabsf(dx) >= gConfig.swipeThreshold && fabsf(dx) > fabsf(dy) * 1.25 {
                    if dx < 0 {
                        emit("space_right", detail: "\(gState.maxFingers)f swipe-left dx=\(String(format: "%.3f", dx))")
                    } else {
                        emit("space_left", detail: "\(gState.maxFingers)f swipe-right dx=\(String(format: "%.3f", dx))")
                    }
                } else if fabsf(dy) >= gConfig.swipeThreshold && fabsf(dy) > fabsf(dx) * 1.25 {
                    if dy > 0 {
                        emit("mission_control", detail: "\(gState.maxFingers)f swipe-up dy=\(String(format: "%.3f", dy))")
                    } else {
                        emit("app_expose", detail: "\(gState.maxFingers)f swipe-down dy=\(String(format: "%.3f", dy))")
                    }
                }
            }
        }
    } else if n == 0 && gState.active {
        if gConfig.verbose && !gState.firedInCurrentGesture && gState.maxFingers >= gConfig.minFingers {
            let dx = gState.lastCentroid.x - gState.startCentroid.x
            let dy = gState.lastCentroid.y - gState.startCentroid.y
            let ds = gState.lastSpread - gState.startSpread
            print("[DEBUG] ignored \(gState.maxFingers)f dx=\(String(format: "%.3f", dx)) dy=\(String(format: "%.3f", dy)) dSpread=\(String(format: "%.3f", ds))")
            fflush(stdout)
        }
        gState.active = false
        gState.maxFingers = 0
        gState.firedInCurrentGesture = false
    }

    return 0
}

// MARK: - CLI Args

var args = CommandLine.arguments.dropFirst()
while let arg = args.popFirst() {
    switch arg {
    case "--target":
        if let v = args.popFirst() { gConfig.targetHost = v }
    case "--port":
        if let v = args.popFirst(), let p = UInt16(v) { gConfig.targetPort = p }
    case "--threshold":
        if let v = args.popFirst(), let f = Float(v) { gConfig.swipeThreshold = f }
    case "--min-fingers":
        if let v = args.popFirst(), let n = Int(v) { gConfig.minFingers = n }
    case "--edge-only":
        gConfig.edgeOnly = true
        gConfig.onlyWhenRemote = false
    case "--always":
        gConfig.onlyWhenRemote = false
        gConfig.edgeOnly = false
    case "--verbose", "-v":
        gConfig.verbose = true
    case "--test":
        if let gesture = args.popFirst() {
            guard let sender = UDPSender(host: gConfig.targetHost, port: gConfig.targetPort) else { exit(1) }
            sender.send(gesture)
            print("[TEST SENT] \(gesture) -> \(gConfig.targetHost):\(gConfig.targetPort)")
            exit(0)
        }
    default:
        break
    }
}

guard let sender = UDPSender(host: gConfig.targetHost, port: gConfig.targetPort) else { exit(1) }
gSender = sender

guard let deviceListUnmanaged = MTDeviceCreateList() else {
    fputs("Error: MTDeviceCreateList returned nil (no multitouch devices found)\n", stderr)
    exit(1)
}
let deviceList = deviceListUnmanaged.takeRetainedValue()
let deviceCount = CFArrayGetCount(deviceList)
guard deviceCount > 0 else {
    fputs("Error: no multitouch devices available\n", stderr)
    exit(1)
}

for i in 0..<deviceCount {
    let raw = CFArrayGetValueAtIndex(deviceList, i)
    let dev = UnsafeMutableRawPointer(mutating: raw)
    MTRegisterContactFrameCallback(dev, frameCallback)
    MTDeviceStart(dev, 0)
}

print("Gesture sender started -> \(gConfig.targetHost):\(gConfig.targetPort) (devices: \(deviceCount), minFingers: \(gConfig.minFingers), onlyWhenRemote: \(gConfig.onlyWhenRemote), edgeOnly: \(gConfig.edgeOnly))")
print("Gestures: 3/4f swipe left->space_right, right->space_left, up->mission_control, down->app_expose | 4f pinch->launchpad, spread->show_desktop")
print("Press Ctrl+C to stop.")
fflush(stdout)

RunLoop.current.run()
