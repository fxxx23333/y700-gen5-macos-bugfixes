import AppKit
import CoreGraphics
import Foundation

// MARK: - MultitouchSupport.framework bindings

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
    let host: String
    let port: UInt16

    init?(host: String, port: UInt16) {
        self.host = host
        self.port = port
        sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return nil }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard host.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else {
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

// MARK: - Shared Gesture Engine State

final class GestureEngine {
    static let shared = GestureEngine()

    var enabled = true
    var onlyWhenRemote = true
    var minFingers = 3
    var swipeThreshold: Float = 0.09
    var pinchThreshold: Float = 0.08
    var cooldown: Double = 0.32
    var targetHost = "192.168.0.102"
    var targetPort: UInt16 = 24801

    var sender: UDPSender?
    var devices: [MTDeviceRef] = []
    var onGesture: ((String) -> Void)?

    // Touch state
    var active = false
    var maxFingers = 0
    var startCentroid = MTPoint(x: 0, y: 0)
    var startSpread: Float = 0
    var firedInCurrentGesture = false
    var lastFireTime: Double = 0

    func start() {
        sender = UDPSender(host: targetHost, port: targetPort)
        guard let deviceListUnmanaged = MTDeviceCreateList() else { return }
        let deviceList = deviceListUnmanaged.takeRetainedValue()
        let count = CFArrayGetCount(deviceList)
        for i in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(deviceList, i) else { continue }
            let dev = UnsafeMutableRawPointer(mutating: raw)
            MTRegisterContactFrameCallback(dev, gestureFrameCallback)
            MTDeviceStart(dev, 0)
            devices.append(dev)
        }
    }

    func stop() {
        for dev in devices {
            MTDeviceStop(dev)
        }
        devices.removeAll()
    }

    func nowSeconds() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000.0
    }

    func isDeskflowRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "org.deskflow.deskflow").isEmpty
    }

    func isPointerOnTablet() -> Bool {
        if !onlyWhenRemote { return true }
        let cursorVisible = CGCursorIsVisible() != 0
        let loc = CGEvent(source: nil)?.location ?? .zero
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        let nearLeftEdge = loc.x <= 4
        let nearCenter = abs(loc.x - mainBounds.midX) <= 3 && abs(loc.y - mainBounds.midY) <= 3
        return !cursorVisible || nearLeftEdge || nearCenter
    }

    func emit(_ gesture: String) {
        guard enabled else { return }
        let ts = nowSeconds()
        guard ts - lastFireTime >= cooldown else { return }
        lastFireTime = ts
        firedInCurrentGesture = true

        guard isPointerOnTablet() else { return }
        sender?.send(gesture)
        if let cb = onGesture {
            DispatchQueue.main.async { cb(gesture) }
        }
    }
}

func computeTouchStats(_ touches: UnsafeMutablePointer<MTTouch>, count: Int) -> (MTPoint, Float) {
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

let gestureFrameCallback: MTFrameCallbackFunction = { _, rawData, numFingers, _, _ in
    let engine = GestureEngine.shared
    let n = Int(numFingers)
    guard let rawData = rawData else { return 0 }
    let data = rawData.assumingMemoryBound(to: MTTouch.self)

    if n >= engine.minFingers {
        let (centroid, spread) = computeTouchStats(data, count: n)
        if !engine.active {
            engine.active = true
            engine.maxFingers = n
            engine.startCentroid = centroid
            engine.startSpread = spread
            engine.firedInCurrentGesture = false
        } else {
            if n > engine.maxFingers {
                engine.maxFingers = n
                engine.startCentroid = centroid
                engine.startSpread = spread
            }
            if !engine.firedInCurrentGesture && engine.maxFingers >= engine.minFingers {
                let dx = centroid.x - engine.startCentroid.x
                let dy = centroid.y - engine.startCentroid.y
                let dSpread = spread - engine.startSpread

                if engine.maxFingers >= 4 && fabsf(dSpread) >= engine.pinchThreshold && fabsf(dx) < engine.swipeThreshold && fabsf(dy) < engine.swipeThreshold {
                    engine.emit(dSpread < 0 ? "launchpad" : "show_desktop")
                } else if fabsf(dx) >= engine.swipeThreshold && fabsf(dx) > fabsf(dy) * 1.25 {
                    engine.emit(dx < 0 ? "space_right" : "space_left")
                } else if fabsf(dy) >= engine.swipeThreshold && fabsf(dy) > fabsf(dx) * 1.25 {
                    engine.emit(dy > 0 ? "mission_control" : "app_expose")
                }
            }
        }
    } else if n == 0 && engine.active {
        engine.active = false
        engine.maxFingers = 0
        engine.firedInCurrentGesture = false
    }

    return 0
}

// MARK: - Menu Bar App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!
    private var statusLine: NSMenuItem!
    private var lastGestureItem: NSMenuItem!
    private var remoteOnlyItem: NSMenuItem!
    private var fingersItem: NSMenuItem!

    private let engine = GestureEngine.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon()

        let menu = NSMenu()

        statusLine = NSMenuItem(title: "目标平板: \(engine.targetHost):\(engine.targetPort)", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)

        lastGestureItem = NSMenuItem(title: "最近手势: 无", action: nil, keyEquivalent: "")
        lastGestureItem.isEnabled = false
        menu.addItem(lastGestureItem)

        menu.addItem(NSMenuItem.separator())

        toggleItem = NSMenuItem(title: "手势转发: 已启用", action: #selector(toggleEnabled), keyEquivalent: "e")
        toggleItem.target = self
        menu.addItem(toggleItem)

        remoteOnlyItem = NSMenuItem(title: "仅指针在平板时触发", action: #selector(toggleRemoteOnly), keyEquivalent: "")
        remoteOnlyItem.target = self
        remoteOnlyItem.state = engine.onlyWhenRemote ? .on : .off
        menu.addItem(remoteOnlyItem)

        fingersItem = NSMenuItem(title: "仅 4 指触发（避免本机 3 指冲突）", action: #selector(toggleMinFingers), keyEquivalent: "")
        fingersItem.target = self
        fingersItem.state = engine.minFingers == 4 ? .on : .off
        menu.addItem(fingersItem)

        menu.addItem(NSMenuItem.separator())

        let openDeskflowItem = NSMenuItem(title: "打开 Deskflow 主界面", action: #selector(openDeskflow), keyEquivalent: "d")
        openDeskflowItem.target = self
        menu.addItem(openDeskflowItem)

        let testItem = NSMenuItem(title: "测试平板调度中心", action: #selector(sendTest), keyEquivalent: "")
        testItem.target = self
        menu.addItem(testItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 Deskflow+", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu

        engine.onGesture = { [weak self] gesture in
            self?.lastGestureItem.title = "最近手势: \(gesture)"
        }
        engine.start()

        if !engine.isDeskflowRunning() {
            openDeskflow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.stop()
    }

    private func updateStatusIcon() {
        if let button = statusItem.button {
            let symbol = engine.enabled ? "hand.draw.fill" : "hand.raised.slash"
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Deskflow+") {
                img.isTemplate = true
                button.image = img
                button.title = ""
            } else {
                button.title = engine.enabled ? "D+" : "D-"
            }
            button.toolTip = engine.enabled ? "Deskflow+ 手势桥接已启用" : "Deskflow+ 手势桥接已暂停"
        }
    }

    @objc private func toggleEnabled() {
        engine.enabled.toggle()
        toggleItem.title = engine.enabled ? "手势转发: 已启用" : "手势转发: 已暂停"
        updateStatusIcon()
    }

    @objc private func toggleRemoteOnly() {
        engine.onlyWhenRemote.toggle()
        remoteOnlyItem.state = engine.onlyWhenRemote ? .on : .off
    }

    @objc private func toggleMinFingers() {
        engine.minFingers = (engine.minFingers == 4) ? 3 : 4
        fingersItem.state = engine.minFingers == 4 ? .on : .off
    }

    @objc private func openDeskflow() {
        let url = URL(fileURLWithPath: "/Applications/Deskflow.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    @objc private func sendTest() {
        engine.sender?.send("mission_control")
        lastGestureItem.title = "最近手势: mission_control (测试)"
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
